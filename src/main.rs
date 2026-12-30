#![deny(clippy::unwrap_used, clippy::expect_used)]

mod accepted_unit_order;
mod admin;
mod ai;
mod analytics;
mod app_version;
mod backdrop_calibration;
mod chat;
mod combat;
mod deployment;
mod deployment_id;
mod deployment_routing;
mod environment;
mod factory;
mod feedback;
mod game;
mod game_activity;
mod game_archive;
mod game_log;
mod graphql;
mod lobby;
mod lobby_id;
mod lobby_name;
mod lobby_snapshot;
mod map;
mod map_definition;
mod map_editor;
mod map_id;
mod map_thumbnail;
mod match_making;
mod matchmaking_data;
mod matchmaking_sms;
mod money;
mod movement;
mod movement_resolution;
mod planning_error;
mod player;
mod player_name;
mod player_number;
mod scenario;
mod seed;
mod server_limits;
mod server_log;
mod session_token;
mod storage_budget;
mod store;
mod supplies;
mod turns;
mod unit_loss;
mod unit_order;
mod visibility;

use actix_files::Files;
use actix_web::{
    App, Error, HttpResponse, HttpServer,
    dev::{self, ServiceRequest},
    http::header::{Accept, Header, Quality},
    middleware::{self, DefaultHeaders},
    web,
};
use deployment::CurrentReleaseLock;
use environment::Environment;

use std::{
    env,
    ffi::OsString,
    io,
    net::TcpListener,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

fn main() -> io::Result<()> {
    if env::args().nth(1).as_deref() == Some("--hash-admin-password") {
        return admin::password_command();
    }
    if env::args().nth(1).as_deref() == Some("--export-schema") {
        return graphql::export_schema();
    }
    if env::args().nth(1).as_deref() == Some("--replay-game-log") {
        let directory = env::args_os().nth(2).ok_or_else(|| {
            io::Error::new(
                io::ErrorKind::InvalidInput,
                "usage: --replay-game-log <game-directory>",
            )
        })?;
        println!("{}", game_log::replay(std::path::Path::new(&directory))?);
        return Ok(());
    }
    let environment = dotenvy::from_path(".env");
    let frontend = env::var_os("FIGHTLINES_FRONTEND_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("public"));
    let log_directory = server_log::directory();
    let _log_guard = server_log::init(&log_directory, &frontend)?;
    match environment {
        Ok(_) => {}
        Err(dotenvy::Error::Io(error)) if error.kind() == io::ErrorKind::NotFound => {}
        Err(_) => {
            // dotenv parse errors may contain entire lines, including secrets.
            tracing::error!(
                event = "environment_invalid",
                "could not load .env; check syntax and file permissions"
            );
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "could not load .env",
            ));
        }
    }
    let result = actix_web::rt::System::new().block_on(run(frontend, log_directory));
    if let Err(error) = &result {
        tracing::error!(event = "server_failed", error = %error, "server stopped with an error");
    }
    result
}

fn matchmaking_data_directory(setting: impl Fn(&'static str) -> Option<OsString>) -> PathBuf {
    setting("FIGHTLINES_MATCHMAKING_DATA_DIR")
        .map(PathBuf::from)
        .or_else(|| {
            setting("FIGHTLINES_DEPLOYMENTS_DIR")
                .map(|directory| PathBuf::from(directory).join(".matchmaking"))
        })
        .or_else(|| {
            let directories = setting("STATE_DIRECTORY")?;
            env::split_paths(&directories)
                .next()
                .filter(|directory| directory.is_absolute())
                .map(|directory| directory.join("matchmaking-data"))
        })
        .unwrap_or_else(|| PathBuf::from("matchmaking-data"))
}

async fn run(frontend: PathBuf, log_directory: PathBuf) -> io::Result<()> {
    let environment = Environment::load()?;
    environment.validate_arguments(env::args().skip(1))?;
    let playwright = env::args().any(|argument| argument == "--playwright-server");
    let admin_auth = admin::Auth::load()?;
    let sms = matchmaking_sms::Alerts::load()?.map(web::Data::new);
    let player_alerts = matchmaking_sms::PlayerAlerts::load()?;
    let matchmaking_path = matchmaking_data_directory(env::var_os);
    let matchmaking_data = matchmaking_data::Data::open(matchmaking_path, &frontend)?;
    let address = env::var("FIGHTLINES_ADDR").unwrap_or_else(|_| "127.0.0.1:8080".into());

    let seed_override = match env::var("FIGHTLINES_SEED") {
        Ok(value) => Some(value),
        Err(env::VarError::NotPresent) => None,
        Err(env::VarError::NotUnicode(_)) => {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "FIGHTLINES_SEED must contain UTF-8 hexadecimal characters",
            ));
        }
    };
    let seed = seed::Seed::startup(seed_override.as_deref())?;
    let log_path = env::var_os("FIGHTLINES_GAME_LOG_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("game-logs"));
    let logs = game_log::Directory::open(log_path.clone())?;
    if log_path
        .canonicalize()?
        .starts_with(frontend.canonicalize()?)
    {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "FIGHTLINES_GAME_LOG_DIR must be outside FIGHTLINES_FRONTEND_DIR",
        ));
    }
    tracing::info!(directory = %log_path.canonicalize()?.display(), "game archives enabled");
    let feedback_path = env::var_os("FIGHTLINES_FEEDBACK_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| PathBuf::from("feedback"));
    let feedback = web::Data::new(feedback::Directory::open(feedback_path, &frontend)?);
    let planning_errors =
        web::Data::new(planning_error::Directory::open(&log_directory, &frontend)?);
    let analytics = web::Data::new(analytics::Recorder::open(&log_directory)?);
    let listener = TcpListener::bind(&address)?;
    let local_address = listener.local_addr()?;
    let mutation_limits = if playwright {
        if !local_address.ip().is_loopback() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "--playwright-server requires a loopback address",
            ));
        }
        server_limits::Limits::for_playwright()
    } else {
        server_limits::Limits::default()
    };
    let server_start = logs.record_server_start(seed)?;
    tracing::info!(record = %server_start.display(), "private server-start record saved");
    tracing::info!(address = %local_address, version = app_version::current(), "FightLines listening");

    let store = if env::args().any(|argument| argument == "--dev-game") {
        tracing::info!("development game enabled at /game/00000000000000000000000000000000");
        store::Store::development(seed)
            .map_err(|error| io::Error::other(format!("Development game failed: {error:?}")))?
    } else {
        store::Store::new(seed)
    };
    let store = store
        .with_environment(environment)
        .with_game_logs(logs)
        .with_matchmaking(matchmaking_data, player_alerts)
        .with_deployment(deployment::Deployment::load(&frontend)?);
    let editor_enabled = env::args().any(|argument| argument == "--map-editor");
    let editor = web::Data::new(map_editor::Editor {
        directory: map_id::directory(),
        frontend: frontend.clone(),
        writes: std::sync::Mutex::new(()),
    });
    let archives_enabled = env::args().any(|argument| argument == "--game-logs");
    let archives = web::Data::new(game_archive::Browser {
        directory: log_path,
    });
    if frontend.join("dev-tools.html").is_file() {
        tracing::info!("development tools available at /dev");
    }
    let store = web::Data::new(store);
    let endpoint = web::Data::new(graphql::endpoint_with_admin(
        environment,
        admin_auth,
        game_archive::Browser {
            directory: archives.directory.clone(),
        },
        mutation_limits,
    ));
    let cleanup_store = store.clone();
    let alerts_store = store.clone();
    let server = HttpServer::new(move || {
        let mut app = App::new()
            .wrap(DefaultHeaders::new().add(("Cache-Control", "no-cache")))
            .wrap(middleware::from_fn(server_log::request))
            .app_data(web::Data::new(frontend.clone()))
            .app_data(store.clone())
            .app_data(endpoint.clone())
            .app_data(feedback.clone())
            .app_data(planning_errors.clone())
            .app_data(analytics.clone())
            .route("/", web::get().to(player_index))
            .route("/graphql", web::post().to(graphql::handle))
            .route("/_routing", web::get().to(deployment_routing::route))
            .service(dev_tools(&frontend))
            .service(admin_frontend(&frontend));
        if archives_enabled {
            app = app.app_data(archives.clone());
        }
        if editor_enabled {
            app = app.app_data(editor.clone());
        }
        if let Some(sms) = &sms {
            app = app.app_data(sms.clone());
        }
        app.service(player_frontend(&frontend))
    })
    .listen(listener)?
    .run();
    let cleanup = actix_web::rt::spawn(cleanup_expired_entries(cleanup_store));
    let alerts = actix_web::rt::spawn(deliver_matchmaking_alerts(alerts_store));
    let result = server.await;
    cleanup.abort();
    alerts.abort();
    result
}

async fn deliver_matchmaking_alerts(store: web::Data<store::Store>) {
    let dispatch = tracing::dispatcher::get_default(Clone::clone);
    let interval = if store.matchmaking_alerts.is_some() {
        Duration::from_secs(1)
    } else {
        Duration::from_secs(60)
    };
    loop {
        actix_web::rt::time::sleep(interval).await;
        let store = store.clone();
        let dispatch = dispatch.clone();
        let result = web::block(move || {
            tracing::dispatcher::with_default(&dispatch, || {
                if let Some(alerts) = &store.matchmaking_alerts {
                    deliver_pending_matchmaking_alert(&store, |phone| alerts.deliver(phone))?;
                } else {
                    store.matchmaking_data.expire_alerts()?;
                }
                Ok::<_, juniper::FieldError>(())
            })
        })
        .await;
        if !matches!(result, Ok(Ok(()))) {
            tracing::warn!(
                event = "matchmaking_alert_worker_failed",
                "could not process player text alerts"
            );
        }
    }
}

fn deliver_pending_matchmaking_alert(
    store: &store::Store,
    deliver: impl FnOnce(&matchmaking_sms::PhoneNumber),
) -> juniper::FieldResult<()> {
    let _current_release = match &store.deployment {
        Some(deployment) => match deployment.try_lock_current()? {
            CurrentReleaseLock::Held(lock) => Some(lock),
            CurrentReleaseLock::Busy | CurrentReleaseLock::OtherRelease => return Ok(()),
        },
        None => None,
    };
    // Keep ownership through submission so cutover waits for a send in progress.
    // The matchmaking storage lock is released before the provider call.
    if let Some(phone) = store.matchmaking_data.claim_delivery()? {
        deliver(&phone);
    }
    Ok(())
}

async fn cleanup_expired_entries(store: web::Data<store::Store>) {
    let dispatch = tracing::dispatcher::get_default(Clone::clone);
    loop {
        actix_web::rt::time::sleep(Duration::from_secs(1)).await;
        let store = store.clone();
        let dispatch = dispatch.clone();
        let result = web::block(move || {
            tracing::dispatcher::with_default(&dispatch, || {
                let removed = store.remove_expired_entries(Instant::now())?;
                if let Some(deployment) = &store.deployment {
                    if let Some(notice) = deployment.shutdown_notice(
                        deployment::unix_ms().map_err(server_log::internal_error)?,
                    )? {
                        store.announce_shutdown(notice)?;
                    }
                    deployment.publish(&store)?;
                }
                if removed > 0 {
                    tracing::info!(
                        event = "expired_entries_removed",
                        removed,
                        "inactive lobbies and expired finished games removed from memory"
                    );
                }
                Ok::<_, juniper::FieldError>(())
            })
        })
        .await;
        match result {
            Ok(Ok(())) => {}
            Ok(Err(error)) => {
                tracing::error!(event = "game_cleanup_failed", error = ?error, "lobby, game, or deployment cleanup failed");
            }
            Err(error) => {
                tracing::error!(event = "game_cleanup_worker_failed", error = %error, "lobby and game cleanup worker failed");
            }
        }
    }
}

#[cfg(test)]
mod test_support;

async fn player_index(
    request: actix_web::HttpRequest,
    frontend: web::Data<PathBuf>,
) -> HttpResponse {
    frontend_document(&frontend.join("index.html"), &request)
}

fn frontend_document(index: &Path, request: &actix_web::HttpRequest) -> HttpResponse {
    let base = request
        .app_data::<web::Data<store::Store>>()
        .and_then(|store| store.deployment.as_ref())
        .map(|deployment| deployment.base_path())
        .unwrap_or_else(|| "/".into());
    match std::fs::read_to_string(index) {
        Ok(html) => HttpResponse::Ok()
            .insert_header(("Cache-Control", "no-store"))
            .content_type("text/html; charset=utf-8")
            .body(html.replace(
                "<!-- deployment-base: replaced by the server with a <base> tag -->",
                &format!("<base href=\"{base}\">"),
            )),
        Err(error) => Error::from(error).error_response(),
    }
}

fn accepts_html(request: &actix_web::HttpRequest) -> bool {
    Accept::parse(request).is_ok_and(|accept| {
        accept
            .iter()
            .any(|item| item.item.essence_str() == "text/html" && item.quality > Quality::ZERO)
    })
}

// Existing files take priority. Elm owns all remaining player-page routes.
fn player_frontend(frontend: &Path) -> Files {
    let index = frontend.join("index.html");
    Files::new("/", frontend)
        .index_file("index.html")
        .default_handler(dev::fn_service(move |request: ServiceRequest| {
            let index = index.clone();
            async move {
                let path = Path::new(request.path());
                let asset_path = path.extension().is_some()
                    || ["/assets", "/audio", "/map-thumbnails"]
                        .iter()
                        .any(|prefix| path.starts_with(prefix));
                let api_path = path.starts_with("/graphql");
                let response = if accepts_html(request.request()) && !asset_path && !api_path {
                    frontend_document(&index, request.request())
                } else {
                    HttpResponse::NotFound().finish()
                };
                Ok::<_, Error>(request.into_response(response))
            }
        }))
}

fn admin_frontend(frontend: &Path) -> actix_web::Scope {
    let index = frontend.join("admin.html");
    web::scope("/admin").default_service(web::get().to(move |request: actix_web::HttpRequest| {
        let index = index.clone();
        async move { Ok::<_, io::Error>(frontend_document(&index, &request)) }
    }))
}

// Elm owns every route within the tools app, including unknown-page handling.
fn dev_tools(frontend: &Path) -> actix_web::Scope {
    let index = frontend.join("dev-tools.html");
    web::scope("/dev").default_service(web::get().to(move |request: actix_web::HttpRequest| {
        let index = index.clone();
        async move { Ok::<_, io::Error>(frontend_document(&index, &request)) }
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::test_support::TestResult;
    use actix_web::{http::StatusCode, test};
    use std::{collections::HashMap, fs};

    #[actix_web::test]
    async fn matchmaking_data_directory_prefers_hosted_state_to_the_working_directory() {
        let directory = |settings: &HashMap<_, _>| {
            matchmaking_data_directory(|name| settings.get(name).copied().map(OsString::from))
        };
        let mut settings = HashMap::new();
        assert_eq!(directory(&settings), Path::new("matchmaking-data"));

        settings.insert("STATE_DIRECTORY", "/var/lib/fightlines:/var/lib/other");
        assert_eq!(
            directory(&settings),
            Path::new("/var/lib/fightlines/matchmaking-data")
        );

        settings.insert(
            "FIGHTLINES_DEPLOYMENTS_DIR",
            "/var/lib/fightlines/deployments",
        );
        assert_eq!(
            directory(&settings),
            Path::new("/var/lib/fightlines/deployments/.matchmaking")
        );

        settings.insert(
            "FIGHTLINES_MATCHMAKING_DATA_DIR",
            "/var/lib/custom-matchmaking",
        );
        assert_eq!(
            directory(&settings),
            Path::new("/var/lib/custom-matchmaking")
        );
    }

    #[actix_web::test]
    async fn admin_routes_keep_replay_navigation_in_the_admin_app() -> TestResult<()> {
        let directory =
            env::temp_dir().join(format!("fightlines-admin-routes-{}", std::process::id()));
        fs::create_dir_all(&directory)?;
        fs::write(directory.join("index.html"), "player app")?;
        fs::write(directory.join("admin.html"), "admin app")?;
        let app = test::init_service(
            App::new()
                .service(admin_frontend(&directory))
                .service(player_frontend(&directory)),
        )
        .await;
        for uri in ["/admin", "/admin/recordings/example", "/admin/unknown"] {
            let response =
                test::call_service(&app, test::TestRequest::get().uri(uri).to_request()).await;
            assert_eq!(response.status(), StatusCode::OK);
            assert_eq!(
                response
                    .headers()
                    .get("Cache-Control")
                    .ok_or("missing cache control")?,
                "no-store"
            );
            assert_eq!(test::read_body(response).await, "admin app");
        }
        let response = test::call_service(
            &app,
            test::TestRequest::get()
                .uri("/administrator")
                .insert_header(("accept", "text/html"))
                .to_request(),
        )
        .await;
        assert_eq!(test::read_body(response).await, "player app");
        fs::remove_dir_all(directory)?;
        Ok(())
    }

    #[actix_web::test]
    async fn player_navigation_falls_back_without_masking_assets_or_other_services()
    -> TestResult<()> {
        let directory =
            env::temp_dir().join(format!("fightlines-player-routes-{}", std::process::id()));
        fs::create_dir_all(directory.join("assets"))?;
        fs::write(directory.join("index.html"), "player app")?;
        fs::write(directory.join("dev-tools.html"), "development tools")?;
        fs::write(directory.join("elm.js"), "player script")?;
        fs::write(directory.join("assets/unit.svg"), "unit image")?;
        let app = test::init_service(
            App::new()
                .route(
                    "/graphql",
                    web::post().to(|| async { HttpResponse::Ok().body("api response") }),
                )
                .service(dev_tools(&directory))
                .service(player_frontend(&directory)),
        )
        .await;
        for uri in [
            "/",
            "/new",
            "/lobby/example",
            "/lobby/example/maps",
            "/game/example",
            "/future/player/page",
            "/developer",
        ] {
            let request = test::TestRequest::get()
                .uri(uri)
                .insert_header(("accept", "text/html,application/xhtml+xml,*/*;q=0.8"))
                .to_request();
            let response = test::call_service(&app, request).await;
            assert_eq!(response.status(), StatusCode::OK, "{uri}");
            assert_eq!(test::read_body(response).await, "player app");
        }
        for (uri, body) in [
            ("/elm.js", "player script"),
            ("/assets/unit.svg", "unit image"),
            ("/dev", "development tools"),
            ("/dev/future/tool", "development tools"),
        ] {
            let request = test::TestRequest::get()
                .uri(uri)
                .insert_header(("accept", "text/html"))
                .to_request();
            let response = test::call_service(&app, request).await;
            assert_eq!(response.status(), StatusCode::OK, "{uri}");
            assert_eq!(test::read_body(response).await, body);
        }
        for uri in [
            "/missing.js",
            "/missing.json",
            "/assets/missing.svg",
            "/assets/missing",
            "/audio/missing",
            "/map-thumbnails/missing",
            "/graphql",
            "/graphql/missing",
        ] {
            let request = test::TestRequest::get()
                .uri(uri)
                .insert_header(("accept", "text/html"))
                .to_request();
            let response = test::call_service(&app, request).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND, "{uri}");
        }
        for accept in [
            None,
            Some("*/*"),
            Some("application/json"),
            Some("text/html;q=0"),
        ] {
            let mut request = test::TestRequest::get().uri("/future/player/page");
            if let Some(accept) = accept {
                request = request.insert_header(("accept", accept));
            }
            let response = test::call_service(&app, request.to_request()).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND, "{accept:?}");
        }
        let response =
            test::call_service(&app, test::TestRequest::post().uri("/graphql").to_request()).await;
        assert_eq!(response.status(), StatusCode::OK);
        assert_eq!(test::read_body(response).await, "api response");
        let request = test::TestRequest::post()
            .uri("/new")
            .insert_header(("accept", "text/html"))
            .to_request();
        let response = test::call_service(&app, request).await;
        assert_eq!(response.status(), StatusCode::METHOD_NOT_ALLOWED);
        fs::remove_file(directory.join("dev-tools.html"))?;
        let request = test::TestRequest::get()
            .uri("/dev/map-editor")
            .insert_header(("accept", "text/html"))
            .to_request();
        let response = test::call_service(&app, request).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        fs::remove_file(directory.join("index.html"))?;
        let request = test::TestRequest::get()
            .uri("/new")
            .insert_header(("accept", "text/html"))
            .to_request();
        let response = test::call_service(&app, request).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        fs::remove_dir_all(directory)?;
        Ok(())
    }

    #[actix_web::test]
    async fn dev_prefix_serves_elm_routes_and_stays_within_its_boundary() -> TestResult<()> {
        let directory =
            env::temp_dir().join(format!("fightlines-dev-routes-{}", std::process::id()));
        fs::create_dir_all(&directory)?;
        fs::write(directory.join("dev-tools.html"), "development tools")?;
        let app = test::init_service(App::new().service(dev_tools(&directory))).await;
        for uri in [
            "/dev",
            "/dev/",
            "/dev/map-editor",
            "/dev/logged-games/example-archive",
            "/dev/backdrop-review",
            "/dev/future-tool/nested-page",
        ] {
            let response =
                test::call_service(&app, test::TestRequest::get().uri(uri).to_request()).await;
            assert_eq!(response.status(), StatusCode::OK, "{uri}");
            assert_eq!(test::read_body(response).await, "development tools");
        }
        for uri in [
            "/developer",
            "/map-editor",
            "/logged-games",
            "/backdrop-review",
        ] {
            let response =
                test::call_service(&app, test::TestRequest::get().uri(uri).to_request()).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND, "{uri}");
        }
        fs::remove_file(directory.join("dev-tools.html"))?;
        let response =
            test::call_service(&app, test::TestRequest::get().uri("/dev").to_request()).await;
        assert_eq!(response.status(), StatusCode::NOT_FOUND);
        fs::remove_dir_all(directory)?;
        Ok(())
    }
}
