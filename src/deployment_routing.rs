//! Resolve stable session pages for Caddy. Game requests retain the release's
//! document base; no deployment selection belongs in public page URLs.
use crate::{
    accepts_html, deployment_id::DeploymentId, frontend_document, lobby_id::LobbyId, store::Store,
};
use actix_web::{
    HttpRequest, HttpResponse,
    http::{
        Method, StatusCode,
        header::{CACHE_CONTROL, HeaderValue},
    },
    web,
};
use serde::Deserialize;
use std::{
    collections::BTreeMap,
    fs, io,
    path::{Path, PathBuf},
};

#[derive(Deserialize)]
struct Registry {
    releases: BTreeMap<DeploymentId, Release>,
}

#[derive(Deserialize)]
struct Release {
    port: u16,
    running: bool,
}

#[derive(Deserialize)]
struct CurrentRelease {
    #[serde(deserialize_with = "Deserialize::deserialize")]
    current: Option<DeploymentId>,
    #[serde(flatten)]
    registry: Registry,
}

#[derive(Debug, PartialEq, Eq)]
enum Destination {
    Running(u16),
    Retired,
    Unknown,
}

fn session_id(uri: &str) -> Option<LobbyId> {
    let path = uri.split('?').next()?;
    let parts: Vec<_> = path.split('/').collect();
    let id = match parts.as_slice() {
        ["", "lobby" | "game", id] | ["", "lobby", id, "maps"] => *id,
        _ => return None,
    };
    if id.len() != 32
        || !id
            .bytes()
            .all(|byte| byte.is_ascii_hexdigit() && !byte.is_ascii_uppercase())
    {
        return None;
    }
    Some(LobbyId::from_token(id.into()))
}

pub(crate) fn is_current(root: &Path, id: &DeploymentId) -> io::Result<bool> {
    let CurrentRelease { current, registry } =
        serde_json::from_slice(&fs::read(root.join("registry.json"))?)?;
    let Some(current) = current else {
        return Ok(false);
    };
    match registry.releases.get(&current) {
        Some(release) if release.running && release.port >= 1024 => Ok(&current == id),
        _ => Err(io::Error::other(
            "current deployment has no valid registered upstream",
        )),
    }
}

fn resolve(root: &Path, id: &LobbyId) -> io::Result<Destination> {
    let owner = match fs::read(root.join(".session-owners").join(id.to_string())) {
        Ok(bytes) => serde_json::from_slice::<DeploymentId>(&bytes)?,
        Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Destination::Unknown),
        Err(error) => return Err(error),
    };
    let registry: Registry = serde_json::from_slice(&fs::read(root.join("registry.json"))?)?;
    match registry.releases.get(&owner) {
        Some(release) if release.running && release.port >= 1024 => {
            Ok(Destination::Running(release.port))
        }
        Some(release) if !release.running => Ok(Destination::Retired),
        _ => Err(io::Error::other(
            "session owner has no valid registered upstream",
        )),
    }
}

pub async fn route(
    request: HttpRequest,
    store: web::Data<Store>,
    frontend: web::Data<PathBuf>,
) -> HttpResponse {
    // Caddy blocks this endpoint publicly, including beneath private release
    // bases. Also refuse direct non-loopback connections to the process.
    if !request
        .peer_addr()
        .is_some_and(|peer| peer.ip().is_loopback())
    {
        return HttpResponse::NotFound().finish();
    }
    let Some(deployment) = &store.deployment else {
        return HttpResponse::NotFound().finish();
    };
    let id = request
        .headers()
        .get("X-Forwarded-Uri")
        .and_then(|value| value.to_str().ok())
        .and_then(session_id);
    let Some(id) = id else {
        return HttpResponse::NotFound().finish();
    };
    let forwarded_method = request
        .headers()
        .get("X-Forwarded-Method")
        .and_then(|value| value.to_str().ok());
    let document_navigation =
        forwarded_method == Some(Method::GET.as_str()) && accepts_html(&request);
    let root = deployment.routing_root().to_owned();
    let destination = match web::block(move || resolve(&root, &id)).await {
        Ok(destination) => destination,
        Err(error) => Err(io::Error::other(error)),
    };
    let mut response = match destination {
        Ok(Destination::Running(port)) => HttpResponse::Ok()
            .insert_header(("X-Fightlines-Upstream", format!("127.0.0.1:{port}")))
            .finish(),
        Ok(Destination::Retired) => HttpResponse::Gone().body("this session has ended."),
        Ok(Destination::Unknown) if document_navigation => {
            // Caddy returns the app shell so Elm can show the missing session.
            let mut document = frontend_document(&frontend.join("index.html"), &request);
            if document.status().is_success() {
                *document.status_mut() = StatusCode::NOT_FOUND;
            }
            document
        }
        Ok(Destination::Unknown) => HttpResponse::NotFound().body("this session does not exist."),
        Err(error) => {
            tracing::error!(event = "session_routing_failed", error = %error, "session ownership could not be resolved");
            HttpResponse::ServiceUnavailable().body("session routing is temporarily unavailable.")
        }
    };
    response
        .headers_mut()
        .insert(CACHE_CONTROL, HeaderValue::from_static("no-store"));
    response
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        deployment::Deployment,
        seed::Seed,
        test_support::{FixtureValue, TestResult},
    };
    use actix_web::{App, test as web_test};
    use std::time::{SystemTime, UNIX_EPOCH};

    const ID: &str = "0123456789abcdef0123456789abcdef";

    #[test]
    fn stable_paths_validate_ids_without_accepting_filesystem_paths() -> TestResult {
        for path in [
            format!("/lobby/{ID}"),
            format!("/game/{ID}?view=1"),
            format!("/lobby/{ID}/maps"),
        ] {
            assert_eq!(session_id(&path).fixture()?.to_string(), ID);
        }
        for path in [
            "/lobby/../secret",
            "/game/%2e%2e",
            "/lobby/short",
            "/game/0123456789ABCDEF0123456789ABCDEF",
            "/admin",
            "/game/0123456789abcdef0123456789abcdef/other",
        ] {
            assert!(session_id(path).is_none(), "{path}");
        }
        Ok(())
    }

    #[test]
    fn lookup_never_falls_through_to_current_or_reused_ports() -> TestResult {
        let root = std::env::temp_dir().join(format!(
            "fightlines-session-routing-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        fs::create_dir_all(root.join(".session-owners"))?;
        let id = session_id(&format!("/game/{ID}")).fixture()?;
        assert_eq!(resolve(&root, &id)?, Destination::Unknown);
        let owner = root.join(".session-owners").join(ID);
        fs::write(&owner, "\"a\"")?;
        let registry = root.join("registry.json");
        fs::write(
            &registry,
            r#"{"current":"b","releases":{"a":{"port":8101,"running":true},"b":{"port":8102,"running":true}}}"#,
        )?;
        assert_eq!(resolve(&root, &id)?, Destination::Running(8101));
        fs::write(
            &registry,
            r#"{"current":"b","releases":{"a":{"port":8101,"running":false},"b":{"port":8101,"running":true}}}"#,
        )?;
        assert_eq!(resolve(&root, &id)?, Destination::Retired);
        fs::write(
            &registry,
            r#"{"releases":{"b":{"port":8101,"running":true}}}"#,
        )?;
        assert!(resolve(&root, &id).is_err());
        fs::write(&registry, "invalid")?;
        assert!(resolve(&root, &id).is_err());
        fs::write(&owner, "\"../secret\"")?;
        assert!(resolve(&root, &id).is_err());
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn unknown_session_navigation_gets_the_current_document_without_an_upstream() -> TestResult
    {
        let root = std::env::temp_dir().join(format!(
            "fightlines-session-routing-http-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let frontend = root.join("public");
        let releases = root.join("deployments");
        fs::create_dir_all(&frontend)?;
        fs::write(
            frontend.join("index.html"),
            "<!-- deployment-base: replaced by the server with a <base> tag -->",
        )?;
        let deployment = Deployment::open(
            DeploymentId::try_from("b".to_owned())?,
            releases.clone(),
            &frontend,
        )?;
        let app = web_test::init_service(
            App::new()
                .app_data(web::Data::new(
                    Store::new(Seed::new([7; 32])).with_deployment(Some(deployment)),
                ))
                .app_data(web::Data::new(frontend))
                .route("/_routing", web::get().to(route)),
        )
        .await;
        let peer = "127.0.0.1:8100".parse()?;
        let game_path = format!("/game/{ID}?from=match-making");
        let request = |path: &str, method: &str, accept: &str| {
            web_test::TestRequest::get()
                .uri("/_routing")
                .peer_addr(peer)
                .insert_header(("X-Forwarded-Uri", path))
                .insert_header(("X-Forwarded-Method", method))
                .insert_header(("Accept", accept))
                .to_request()
        };
        for path in [
            &game_path,
            &format!("/lobby/{ID}"),
            &format!("/lobby/{ID}/maps"),
        ] {
            let response = web_test::call_service(&app, request(path, "GET", "text/html")).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND);
            assert_eq!(response.headers().get(CACHE_CONTROL).fixture()?, "no-store");
            assert_eq!(
                response.headers().get("Content-Type").fixture()?,
                "text/html; charset=utf-8"
            );
            assert!(!response.headers().contains_key("X-Fightlines-Upstream"));
            assert_eq!(
                web_test::read_body(response).await,
                "<base href=\"/_releases/b/\">"
            );
        }
        for (method, accept) in [("GET", "application/json"), ("POST", "text/html")] {
            let response = web_test::call_service(&app, request(&game_path, method, accept)).await;
            assert_eq!(response.status(), StatusCode::NOT_FOUND);
            assert!(!response.headers().contains_key("X-Fightlines-Upstream"));
            assert_eq!(
                web_test::read_body(response).await,
                "this session does not exist."
            );
        }
        fs::create_dir_all(releases.join(".session-owners"))?;
        fs::write(releases.join(".session-owners").join(ID), "\"a\"")?;
        fs::write(
            releases.join("registry.json"),
            r#"{"current":"b","releases":{"a":{"port":8101,"running":false},"b":{"port":8101,"running":true}}}"#,
        )?;
        let response = web_test::call_service(&app, request(&game_path, "GET", "text/html")).await;
        assert_eq!(response.status(), StatusCode::GONE);
        assert!(!response.headers().contains_key("X-Fightlines-Upstream"));
        assert_eq!(
            web_test::read_body(response).await,
            "this session has ended."
        );
        fs::remove_dir_all(root)?;
        Ok(())
    }
}
