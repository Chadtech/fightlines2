use crate::{
    admin,
    analytics::{self, AnalyticsEventInput, AnalyticsPage},
    backdrop_calibration,
    chat::{self, ChatMessage, SendChatInput},
    combat::chart,
    environment::Environment,
    feedback,
    game::{self, GameEntry, GameSnapshot},
    game_activity::InactivityRenewalReason,
    game_archive, lobby,
    lobby_id::LobbyId,
    lobby_snapshot::Snapshot,
    map_definition::NamedMap,
    map_editor,
    map_id::MapId,
    match_making,
    matchmaking_data::{
        MatchmakingChatInput, MatchmakingModerationAction, MatchmakingModerationHistory,
        MatchmakingRoom, MatchmakingTextAlert,
    },
    matchmaking_sms,
    planning_error::{self, PlanningErrorBatchInput, PlanningErrorPage},
    player::Controller,
    player_number::PlayerNumber,
    scenario::UnitKind,
    server_limits::{self, ClientAddress, Operation},
    server_log::{self, RequestId},
    session_token::{self, SessionToken},
    store::Store,
};
use actix_web::{HttpRequest, HttpResponse, error::BlockingError, web};
use juniper::{
    EmptySubscription, FieldResult, RootNode, graphql_object,
    http::{GraphQLRequest, GraphQLResponse},
};
use std::sync::{Arc, OnceLock};
use tracing::{Dispatch, Span};

mod limits;

/// Shared by every HTTP worker; schema export remains independent of admission.
pub struct Endpoint {
    environment: Environment,
    admin: Arc<admin::Auth>,
    admin_archives: Option<Arc<game_archive::Browser>>,
    schema: Schema,
    requests: Arc<limits::Requests>,
    mutation_limits: Arc<server_limits::Limits>,
}

pub fn endpoint(environment: Environment) -> Endpoint {
    Endpoint {
        environment,
        admin: Arc::new(admin::Auth::default()),
        admin_archives: None,
        schema: schema(),
        requests: Arc::new(limits::Requests::default()),
        mutation_limits: Arc::new(server_limits::Limits::default()),
    }
}

pub fn endpoint_with_admin(
    environment: Environment,
    auth: admin::Auth,
    archives: game_archive::Browser,
) -> Endpoint {
    Endpoint {
        admin: Arc::new(auth),
        admin_archives: Some(Arc::new(archives)),
        ..endpoint(environment)
    }
}

//----------------------------------------------------------------
// CONTEXT
//----------------------------------------------------------------

pub struct Context {
    pub admin: admin::Access,
    pub store: Arc<Store>,
    pub mutation_limits: Arc<server_limits::Limits>,
    client_address: ClientAddress,
    pub feedback: Option<Arc<feedback::Directory>>,
    pub planning_errors: Option<Arc<planning_error::Directory>>,
    pub analytics: Option<Arc<analytics::Recorder>>,
    pub matchmaking_sms: Option<Arc<matchmaking_sms::Alerts>>,
    pub editor: map_editor::Access,
    pub archives: game_archive::Access,
    request_identity: Option<SessionToken>,
    new_visitor: OnceLock<SessionToken>,
    player_session: OnceLock<SessionToken>,
}

impl juniper::Context for Context {}

impl Context {
    pub fn require_admin(&self) -> FieldResult<()> {
        self.admin.require()
    }

    fn admit(&self, operation: Operation) -> FieldResult<()> {
        self.mutation_limits
            .admit(operation, self.client_address, self.identity())
            .map_err(server_limits::Rejection::into_field_error)
    }

    pub fn identity(&self) -> Option<SessionToken> {
        self.request_identity
            .as_ref()
            .or(self.player_session.get())
            .or(self.new_visitor.get())
            .cloned()
    }

    /// A join must be recoverable even if the entire response is lost.
    /// A cookie issued by an earlier field in this document is still in transit.
    pub fn join_identity(&self) -> FieldResult<SessionToken> {
        self.request_identity
            .clone()
            .ok_or_else(|| "please enable cookies and reload the page before joining.".into())
    }

    pub fn ensure_identity(&self) -> FieldResult<SessionToken> {
        if let Some(identity) = self.identity() {
            return Ok(identity);
        }
        let identity = SessionToken::from_token(self.store.next_token()?);
        Ok(self.new_visitor.get_or_init(|| identity).clone())
    }

    pub fn confirm_player(&self, identity: SessionToken) {
        self.player_session.get_or_init(|| identity);
    }

    fn cookie_change(self) -> Option<session_token::CookieChange> {
        // A document may send visitor chat and then create a lobby with the same token.
        self.player_session
            .into_inner()
            .map(session_token::CookieChange::Player)
            .or_else(|| {
                self.new_visitor
                    .into_inner()
                    .map(session_token::CookieChange::Visitor)
            })
    }
}

//----------------------------------------------------------------
// QUERIES
//----------------------------------------------------------------

pub struct Query;

#[graphql_object(context = Context)]
impl Query {
    fn deployment_status(
        context: &Context,
    ) -> FieldResult<crate::deployment::PlayerDeploymentStatus> {
        context
            .store
            .deployment
            .as_ref()
            .map(|deployment| deployment.player_status())
            .unwrap_or(Ok(crate::deployment::PlayerDeploymentStatus {
                draining: false,
                shutdown_at: None,
            }))
    }

    fn admin_session(context: &Context) -> FieldResult<admin::SessionStatus> {
        context.admin.status()
    }
    fn admin_dashboard(context: &Context) -> FieldResult<admin::dashboard::Dashboard> {
        admin::dashboard::get(context)
    }
    fn admin_recordings(
        context: &Context,
        #[graphql(default = 0)] offset: i32,
    ) -> FieldResult<game_archive::RecordingsPage> {
        context.require_admin()?;
        game_archive::recordings(context, offset)
    }
    fn admin_feedback(
        context: &Context,
        #[graphql(default = 0)] offset: i32,
    ) -> FieldResult<feedback::FeedbackPage> {
        context.require_admin()?;
        context
            .feedback
            .as_ref()
            .ok_or("feedback is unavailable.")?
            .list(offset)
    }

    fn match_making(context: &Context) -> FieldResult<match_making::Snapshot> {
        let snapshot = match_making::get(context)?;
        context.ensure_identity()?;
        Ok(snapshot)
    }

    fn matchmaking_room(context: &Context, ticket: String) -> FieldResult<MatchmakingRoom> {
        match_making::room(context, ticket)
    }

    fn matchmaking_text_alert(context: &Context) -> FieldResult<MatchmakingTextAlert> {
        match_making::text_alert(context)
    }

    fn admin_matchmaking_chat(context: &Context) -> FieldResult<MatchmakingModerationHistory> {
        context.require_admin()?;
        context.store.matchmaking_data.moderation()
    }

    fn admin_planning_errors(
        context: &Context,
        #[graphql(default = 0)] offset: i32,
    ) -> FieldResult<PlanningErrorPage> {
        planning_error::list(context, offset)
    }

    fn admin_analytics(
        context: &Context,
        log_id: Option<String>,
        before: Option<String>,
    ) -> FieldResult<AnalyticsPage> {
        analytics::list(context, log_id.as_deref(), before.as_deref())
    }

    fn chat(
        context: &Context,
        id: String,
        #[graphql(default = 0)] after: i32,
    ) -> FieldResult<Vec<ChatMessage>> {
        chat::messages(context, LobbyId::from_token(id), after)
    }

    fn combat_chart(input: chart::CombatChartInput) -> FieldResult<Vec<chart::CombatChartHit>> {
        chart::hits(input)
    }

    fn combat_backdrops() -> FieldResult<backdrop_calibration::CombatBackdropCatalog> {
        backdrop_calibration::available().map_err(|error| {
            tracing::error!(
                event = "combat_backdrops_load_failed",
                error = error.message(),
                "could not load combat backdrops"
            );
            server_log::internal_error(error.message())
        })
    }

    fn backdrop_calibrations() -> FieldResult<Vec<backdrop_calibration::CalibratedBackdrop>> {
        backdrop_calibration::list().map_err(|error| {
            tracing::error!(
                event = "backdrop_calibrations_load_failed",
                error = error.message(),
                "could not load backdrop calibrations"
            );
            server_log::internal_error(error.message())
        })
    }

    fn logged_games(context: &Context) -> FieldResult<Vec<game_archive::LoggedGameEntry>> {
        game_archive::games(context)
    }
    fn logged_games_page(
        context: &Context,
        #[graphql(default = 0)] offset: i32,
    ) -> FieldResult<game_archive::RecordingsPage> {
        game_archive::recordings(context, offset)
    }
    fn logged_game(context: &Context, id: String) -> FieldResult<game_archive::LoggedGame> {
        game_archive::game(context, id)
    }
    fn logged_turn(
        context: &Context,
        id: String,
        turn_number: i32,
        player_number: PlayerNumber,
        #[graphql(default = true)] fog_of_war: bool,
    ) -> FieldResult<GameSnapshot> {
        game_archive::turn(context, id, turn_number, player_number, fog_of_war)
    }

    fn maps(context: &Context) -> FieldResult<map_editor::MapCatalog> {
        map_editor::maps(context)
    }

    /// Playable maps in the order offered by the server. Available without editor access.
    fn map_options(context: &Context) -> FieldResult<Vec<MapId>> {
        context.editor.catalog_access().options().map_err(|error| {
            tracing::error!(event = "map_options_load_failed", error = %error, "could not load maps");
            server_log::internal_error(format!("could not load maps: {error}"))
        })
    }

    /// Public authored layouts, shared by map previews and game creation.
    fn map_previews(context: &Context) -> FieldResult<Vec<NamedMap>> {
        context.editor.catalog_access().catalog().map_err(|error| {
            tracing::error!(event = "map_previews_load_failed", error = %error, "could not load map previews");
            server_log::internal_error(format!("could not load maps: {error}"))
        })
    }

    fn health() -> bool {
        true
    }

    fn lobby(context: &Context, id: String) -> FieldResult<Snapshot> {
        let snapshot = lobby::get(context, LobbyId::from_token(id))?;
        context.ensure_identity()?;
        Ok(snapshot)
    }

    fn game(context: &Context, id: String) -> FieldResult<GameSnapshot> {
        game::get(context, LobbyId::from_token(id))
    }

    /// Initial game data, or null when the live session is gone.
    fn game_entry(context: &Context, id: String) -> FieldResult<Option<GameEntry>> {
        game::entry(context, LobbyId::from_token(id))
    }
}

//----------------------------------------------------------------
// MUTATIONS
//----------------------------------------------------------------

pub struct Mutation;

#[graphql_object(context = Context)]
impl Mutation {
    fn admin_login(context: &Context, password: String) -> FieldResult<admin::SessionStatus> {
        context.admit(Operation::AdminLogin)?;
        context.admin.login(&password)
    }
    fn admin_logout(context: &Context) -> FieldResult<bool> {
        context.admin.logout()
    }

    fn admin_send_test_sms(context: &Context) -> FieldResult<bool> {
        context.require_admin()?;
        let sms = context
            .matchmaking_sms
            .as_ref()
            .ok_or("matchmaking sms is disabled.")?;
        sms.send_test().map_err(juniper::FieldError::from)?;
        Ok(true)
    }

    fn join_match_making(context: &Context, name: String) -> FieldResult<match_making::Snapshot> {
        context.admit(Operation::JoinMatchMaking)?;
        match_making::join(context, &name)
    }

    fn poll_match_making(context: &Context, ticket: String) -> FieldResult<match_making::Snapshot> {
        match_making::poll(context, ticket)
    }

    fn leave_match_making(
        context: &Context,
        ticket: String,
    ) -> FieldResult<match_making::Snapshot> {
        match_making::leave(context, ticket)
    }

    fn match_against_ai(context: &Context, ticket: String) -> FieldResult<match_making::Snapshot> {
        context.admit(Operation::JoinMatchMaking)?;
        match_making::match_ai(context, ticket)
    }

    fn send_matchmaking_chat(
        context: &Context,
        input: MatchmakingChatInput,
    ) -> FieldResult<MatchmakingRoom> {
        context.admit(Operation::SendChat)?;
        match_making::send_chat(context, input)
    }

    fn request_matchmaking_text_alert_code(
        context: &Context,
        ticket: String,
        phone: String,
    ) -> FieldResult<MatchmakingTextAlert> {
        context.admit(Operation::MatchmakingTextAlert)?;
        match_making::request_text_alert_code(context, ticket, phone)
    }

    fn confirm_matchmaking_text_alert(
        context: &Context,
        code: String,
    ) -> FieldResult<MatchmakingTextAlert> {
        context.admit(Operation::ConfirmMatchmakingTextAlert)?;
        match_making::confirm_text_alert(context, code)
    }

    fn clear_matchmaking_text_alert(context: &Context) -> FieldResult<MatchmakingTextAlert> {
        // Players can cancel even after exhausting their signup budget.
        match_making::clear_text_alert(context)
    }

    fn admin_moderate_matchmaking_chat(
        context: &Context,
        id: String,
        action: MatchmakingModerationAction,
    ) -> FieldResult<MatchmakingModerationHistory> {
        context.require_admin()?;
        context.store.matchmaking_data.moderate(&id, action)
    }

    fn submit_feedback(context: &Context, text: String) -> FieldResult<bool> {
        context.admit(Operation::SubmitFeedback)?;
        feedback::submit(context, &text)
    }

    fn report_planning_errors(
        context: &Context,
        input: PlanningErrorBatchInput,
    ) -> FieldResult<bool> {
        context.admit(Operation::ReportPlanningError)?;
        planning_error::submit(context, input)
    }

    fn record_analytics(context: &Context, input: AnalyticsEventInput) -> FieldResult<bool> {
        context
            .mutation_limits
            .admit(Operation::RecordAnalytics, context.client_address, None)
            .map_err(server_limits::Rejection::into_field_error)?;
        analytics::submit(context, input)
    }

    fn send_chat(context: &Context, input: SendChatInput) -> FieldResult<ChatMessage> {
        context.admit(Operation::SendChat)?;
        chat::send(context, input)
    }

    fn copy_backdrop_calibrations(
        context: &Context,
        source_backdrop: String,
        destination_backdrop: String,
        unit_kind: Option<UnitKind>,
    ) -> FieldResult<Vec<backdrop_calibration::CalibratedBackdrop>> {
        backdrop_calibration::copy(context, source_backdrop, destination_backdrop, unit_kind)
    }

    fn save_backdrop_calibration(
        context: &Context,
        backdrop: String,
        unit_kind: UnitKind,
        calibration: backdrop_calibration::BackdropCalibrationInput,
    ) -> FieldResult<backdrop_calibration::CalibratedBackdrop> {
        backdrop_calibration::save(context, backdrop, unit_kind, calibration)
    }

    fn create_map(
        context: &Context,
        map_type: MapId,
        definition: map_editor::MapDefinitionInput,
        thumbnail: Option<String>,
    ) -> FieldResult<NamedMap> {
        map_editor::create_map(context, map_type, definition, thumbnail)
    }

    fn save_map(
        context: &Context,
        map_type: MapId,
        definition: map_editor::MapDefinitionInput,
        thumbnail: Option<String>,
    ) -> FieldResult<NamedMap> {
        map_editor::save_map(context, map_type, definition, thumbnail)
    }

    fn delete_map(context: &Context, map_type: MapId) -> FieldResult<MapId> {
        map_editor::delete_map(context, map_type)
    }

    fn create_lobby(context: &Context, name: String, lobby_name: String) -> FieldResult<Snapshot> {
        context.admit(Operation::CreateLobby)?;
        lobby::create(context, &name, &lobby_name)
    }

    fn join_lobby(context: &Context, id: String, name: String) -> FieldResult<Snapshot> {
        lobby::join(context, LobbyId::from_token(id), &name)
    }

    fn kick_lobby_player(context: &Context, id: String, name: String) -> FieldResult<Snapshot> {
        lobby::kick_player(context, LobbyId::from_token(id), &name)
    }

    fn close_lobby(context: &Context, id: String) -> FieldResult<bool> {
        context
            .store
            .close_lobby(LobbyId::from_token(id), context.identity().as_ref())
    }

    fn set_lobby_map(context: &Context, id: String, map_type: MapId) -> FieldResult<Snapshot> {
        lobby::set_map_type(context, LobbyId::from_token(id), map_type)
    }

    fn set_lobby_controller(
        context: &Context,
        id: String,
        controller: Controller,
    ) -> FieldResult<Snapshot> {
        lobby::set_controller(context, LobbyId::from_token(id), controller)
    }

    fn set_lobby_side(
        context: &Context,
        id: String,
        player_number: PlayerNumber,
    ) -> FieldResult<Snapshot> {
        lobby::set_player_number(context, LobbyId::from_token(id), player_number)
    }

    fn submit_turn(
        context: &Context,
        id: String,
        turn_number: i32,
        orders: Vec<crate::turns::UnitOrderInput>,
        factory_orders: Option<crate::factory::FactoryOrdersInput>,
    ) -> FieldResult<GameSnapshot> {
        context.admit(Operation::SubmitTurn)?;
        game::submit_turn(
            context,
            LobbyId::from_token(id),
            turn_number,
            orders,
            factory_orders.unwrap_or_default(),
        )
    }

    fn renew_inactivity_timer(
        context: &Context,
        id: String,
        turn_number: i32,
        reason: InactivityRenewalReason,
    ) -> FieldResult<GameSnapshot> {
        game::renew_inactivity_timer(context, LobbyId::from_token(id), turn_number, reason)
    }

    fn resign_game(context: &Context, id: String) -> FieldResult<GameSnapshot> {
        game::resign(context, LobbyId::from_token(id))
    }

    fn start_game(context: &Context, id: String) -> FieldResult<Snapshot> {
        context.store.start(
            LobbyId::from_token(id),
            context.identity().as_ref(),
            context.editor.catalog_access(),
        )
    }
}

//----------------------------------------------------------------
// SCHEMA
//----------------------------------------------------------------

pub type Schema = RootNode<Query, Mutation, EmptySubscription<Context>>;

pub fn schema() -> Schema {
    Schema::new(Query, Mutation, EmptySubscription::new())
}

//----------------------------------------------------------------
// HTTP
//----------------------------------------------------------------

enum ExecutedRequest {
    Completed {
        body: String,
        player_cookie: Option<session_token::CookieChange>,
        admin_cookie: Option<admin::CookieChange>,
    },
    Rejected(limits::Rejection),
}

enum RequestFailure {
    Worker(BlockingError),
    Serialization(serde_json::Error),
}

impl RequestFailure {
    fn log(&self) {
        match self {
            Self::Worker(error) => {
                tracing::error!(event = "graphql_worker_failed", error = %error, "GraphQL worker failed");
            }
            Self::Serialization(error) => {
                tracing::error!(event = "graphql_serialization_failed", error = %error, "could not serialize GraphQL response");
            }
        }
    }
}

/// Execute and serialize on the blocking pool, translating both failure layers
/// into the request boundary's error type. HTTP state stays on its Actix worker.
async fn execute_request(
    input: GraphQLRequest,
    endpoint: web::Data<Endpoint>,
    context: Context,
    dispatch: Dispatch,
    span: Span,
    permit: limits::Permit,
) -> Result<ExecutedRequest, RequestFailure> {
    let executed = web::block(move || -> Result<ExecutedRequest, serde_json::Error> {
        // The worker owns admission until it finishes, even if the client leaves.
        let _permit = permit;
        tracing::dispatcher::with_default(&dispatch, || {
            span.in_scope(|| {
                if let Err(rejection) = limits::document(&input.query, &endpoint.schema) {
                    return Ok(ExecutedRequest::Rejected(rejection));
                }
                let result = input.execute_sync(&endpoint.schema, &context).into_result();
                server_log::graphql_errors(&result);
                Ok(ExecutedRequest::Completed {
                    body: serde_json::to_string(&GraphQLResponse::from_result(result))?,
                    admin_cookie: context.admin.take_cookie_change(),
                    player_cookie: context.cookie_change(),
                })
            })
        })
    })
    .await
    .map_err(RequestFailure::Worker)?;
    executed.map_err(RequestFailure::Serialization)
}

pub async fn handle(
    request: HttpRequest,
    input: web::Json<GraphQLRequest>,
    store: web::Data<Store>,
    editor: Option<web::Data<map_editor::Editor>>,
    endpoint: web::Data<Endpoint>,
    archives: Option<web::Data<game_archive::Browser>>,
    feedback: Option<web::Data<feedback::Directory>>,
) -> HttpResponse {
    let environment = endpoint.environment;
    let request_id = RequestId::from_request(&request);
    let dispatch = server_log::dispatch(&request);
    let span = tracing::dispatcher::with_default(
        &dispatch,
        || tracing::info_span!("graphql", request_id = %request_id),
    );
    let permit = match endpoint.requests.acquire() {
        Ok(permit) => permit,
        Err(rejection) => return span.in_scope(|| rejected_request(rejection, request_id)),
    };
    let context = Context {
        admin: admin::Access::from_request(endpoint.admin.clone(), &request, environment),
        store: store.into_inner(),
        mutation_limits: endpoint.mutation_limits.clone(),
        client_address: ClientAddress::from_request(&request),
        feedback: feedback.map(web::Data::into_inner),
        planning_errors: request
            .app_data::<web::Data<planning_error::Directory>>()
            .cloned()
            .map(web::Data::into_inner),
        analytics: request
            .app_data::<web::Data<analytics::Recorder>>()
            .cloned()
            .map(web::Data::into_inner),
        matchmaking_sms: request
            .app_data::<web::Data<matchmaking_sms::Alerts>>()
            .cloned()
            .map(web::Data::into_inner),
        editor: map_editor::Access::from_request(editor, &request),
        archives: match archives {
            Some(archives) => game_archive::Access::from_browser(Some(archives)),
            None => match &endpoint.admin_archives {
                Some(browser) => game_archive::Access::Admin(browser.clone()),
                None => game_archive::Access::Disabled,
            },
        },
        request_identity: SessionToken::from_request(&request),
        new_visitor: OnceLock::new(),
        player_session: OnceLock::new(),
    };
    let executed = execute_request(
        input.into_inner(),
        endpoint,
        context,
        dispatch,
        span.clone(),
        permit,
    )
    .await;
    let executed = match executed {
        Ok(executed) => executed,
        Err(error) => {
            span.in_scope(|| error.log());
            return HttpResponse::InternalServerError()
                .insert_header(("Cache-Control", "no-store"))
                .insert_header(("X-Request-Id", request_id.to_string()))
                .finish();
        }
    };
    let (body, player_cookie, admin_cookie) = match executed {
        ExecutedRequest::Completed {
            body,
            player_cookie,
            admin_cookie,
        } => (body, player_cookie, admin_cookie),
        ExecutedRequest::Rejected(rejection) => {
            return span.in_scope(|| rejected_request(rejection, request_id));
        }
    };
    let mut response = HttpResponse::Ok();
    response.insert_header(("Cache-Control", "no-store"));
    response.insert_header(("X-Request-Id", request_id.to_string()));
    if let Some(change) = player_cookie {
        change.apply(&request, &mut response, environment);
    }
    if let Some(change) = admin_cookie {
        response.cookie(change.cookie(environment));
    }
    response.content_type("application/json").body(body)
}

fn rejected_request(rejection: limits::Rejection, request_id: RequestId) -> HttpResponse {
    tracing::warn!(
        event = "graphql_admission_rejected",
        reason = rejection.message(),
        "GraphQL request rejected"
    );
    let mut response = match rejection {
        limits::Rejection::Busy => {
            let mut response = HttpResponse::ServiceUnavailable();
            response.insert_header(("Retry-After", "1"));
            response
        }
        _ => HttpResponse::BadRequest(),
    };
    response
        .insert_header(("Cache-Control", "no-store"))
        .insert_header(("X-Request-Id", request_id.to_string()))
        .json(serde_json::json!({ "errors": [{ "message": rejection.message() }] }))
}

//----------------------------------------------------------------
// SCHEMA EXPORT
//----------------------------------------------------------------

/// Export the real resolver schema without starting a server or mutating game state.
pub fn export_schema() -> std::io::Result<()> {
    let context = Context {
        admin: admin::Access::disabled(),
        store: Arc::new(Store::new(crate::seed::Seed::new([0; 32]))),
        mutation_limits: Arc::new(server_limits::Limits::default()),
        client_address: ClientAddress::Unavailable,
        feedback: None,
        planning_errors: None,
        analytics: None,
        matchmaking_sms: None,
        editor: map_editor::Access::Disabled,
        archives: game_archive::Access::Disabled,
        request_identity: None,
        new_visitor: OnceLock::new(),
        player_session: OnceLock::new(),
    };
    let (data, errors) =
        juniper::introspect(&schema(), &context, juniper::IntrospectionFormat::All)
            .map_err(std::io::Error::other)?;
    if !errors.is_empty() {
        return Err(std::io::Error::other("Schema introspection failed"));
    }
    println!("{}", serde_json::json!({ "data": data }));
    Ok(())
}

//----------------------------------------------------------------
// TESTS
//----------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{
        map::MapTheme,
        map_definition::MapReleaseStatus,
        map_id,
        player_number::PlayerNumber,
        test_support::{FixtureValue, TestResult},
        visibility,
    };
    use actix_web::{App, http::StatusCode, test};
    use serde_json::{Value, json};
    use std::sync::Mutex;

    const FIELDS: &str = "id name mapType players { name isHost } isHost isMember gameUrl";

    #[actix_web::test]
    async fn exhausted_text_alert_signup_budget_still_allows_cancellation() -> TestResult<()> {
        let environment = Environment::Production;
        let session = SessionToken::from_token("text-alert-test".into());
        let store = Store::new(crate::seed::Seed::new([52; 32]));
        let data = &store.matchmaking_data;
        let phone = matchmaking_sms::PhoneNumber::parse("+12025550100").fixture()?;
        let code = matchmaking_sms::VerificationCode::parse("123456").fixture()?;
        data.request_code(
            &session.matchmaking_key(),
            &phone,
            &code.digest(&session).fixture()?,
        )
        .fixture()?;
        data.confirm_code(&session, &code).fixture()?;

        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(store))
                .app_data(web::Data::new(endpoint(environment)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let request = |query: &str| {
            test::TestRequest::post()
                .uri("/graphql")
                .cookie(session.cookie(environment))
                .set_json(json!({ "query": query }))
                .to_request()
        };
        let signup = "mutation {
            requestMatchmakingTextAlertCode(ticket: \"unused\", phone: \"\") { status }
        }";
        for _ in 0..4 {
            let body: Value = test::call_and_read_body_json(&app, request(signup)).await;
            assert_eq!(body["errors"][0]["message"], "text alerts are unavailable.");
        }
        let body: Value = test::call_and_read_body_json(&app, request(signup)).await;
        assert_eq!(body["errors"][0]["extensions"]["code"], "RATE_LIMITED");

        let body: Value = test::call_and_read_body_json(
            &app,
            request("mutation { clearMatchmakingTextAlert { status } }"),
        )
        .await;
        assert_eq!(
            body["data"]["clearMatchmakingTextAlert"]["status"], "UNAVAILABLE",
            "{body}"
        );
        Ok(())
    }

    #[actix_web::test]
    async fn public_write_limits_count_aliases_and_requests_without_cookies() -> TestResult<()> {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };
        let root = std::env::temp_dir().join(format!(
            "fightlines-public-budgets-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let frontend = root.join("public");
        fs::create_dir_all(&frontend)?;
        let feedback_path = root.join("feedback");
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(
                    Store::new(crate::seed::Seed::new([71; 32]))
                        .with_game_logs(crate::game_log::Directory::open(root.join("logs"))?),
                ))
                .app_data(web::Data::new(endpoint(Environment::Production)))
                .app_data(web::Data::new(feedback::Directory::open(
                    feedback_path.clone(),
                    &frontend,
                )?))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let created: Value = test::call_and_read_body_json(&app, test::TestRequest::post().uri("/graphql").set_json(json!({"query":"mutation { createLobby(name: \"Host\", lobbyName: \"Limits\") { id } }"})).to_request()).await;
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        for batch in 0..3 {
            let fields: String = (0..8).map(|index| format!("m{index}: sendChat(input: {{id: {id:?}, messageId: \"{batch}-{index}\", text: \"hello\"}}) {{ sequence }} ")).collect();
            let body: Value = test::call_and_read_body_json(
                &app,
                test::TestRequest::post()
                    .uri("/graphql")
                    .set_json(json!({"query":format!("mutation {{ {fields} }}")}))
                    .to_request(),
            )
            .await;
            assert!(body.get("errors").is_none(), "{body}");
        }
        let rejected: Value = test::call_and_read_body_json(&app, test::TestRequest::post().uri("/graphql").set_json(json!({"query":format!("mutation {{ sendChat(input: {{id: {id:?}, messageId: \"overflow\", text: \"hello\"}}) {{ sequence }} }}")})).to_request()).await;
        assert_eq!(rejected["errors"][0]["extensions"]["code"], "RATE_LIMITED");
        let history: Value = test::call_and_read_body_json(
            &app,
            test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({"query":format!("{{ chat(id: {id:?}) {{ sequence }} }}")}))
                .to_request(),
        )
        .await;
        assert_eq!(history["data"]["chat"].as_array().fixture()?.len(), 24);
        let fields: String = (0..6)
            .map(|index| format!("f{index}: submitFeedback(text: \"hello\") "))
            .collect();
        let body: Value = test::call_and_read_body_json(
            &app,
            test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({"query":format!("mutation {{ {fields} }}")}))
                .to_request(),
        )
        .await;
        assert_eq!(body["errors"][0]["extensions"]["code"], "RATE_LIMITED");
        assert_eq!(fs::read_dir(feedback_path)?.count(), 5);
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn existing_storage_over_budget_rejects_public_writes_without_removing_records()
    -> TestResult<()> {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };
        let root = std::env::temp_dir().join(format!(
            "fightlines-full-storage-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let frontend = root.join("public");
        let feedback_path = root.join("feedback");
        let logs = root.join("logs");
        for directory in [&frontend, &feedback_path, &logs] {
            fs::create_dir_all(directory)?;
        }
        // Sparse files exercise real startup accounting without allocating these bytes.
        fs::File::create(feedback_path.join("existing.json"))?.set_len(32 * 1024 * 1024)?;
        fs::File::create(logs.join("interrupted.pending"))?.set_len(128 * 1024 * 1024)?;
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(
                    Store::new(crate::seed::Seed::new([72; 32]))
                        .with_game_logs(crate::game_log::Directory::open(logs.clone())?),
                ))
                .app_data(web::Data::new(endpoint(Environment::Production)))
                .app_data(web::Data::new(feedback::Directory::open(
                    feedback_path.clone(),
                    &frontend,
                )?))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let created: Value = test::call_and_read_body_json(&app, test::TestRequest::post().uri("/graphql").set_json(json!({"query":"mutation { createLobby(name: \"Host\", lobbyName: \"Full storage\") { id } }"})).to_request()).await;
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        for query in [
            "mutation { submitFeedback(text: \"hello\") }".into(),
            format!(
                "mutation {{ sendChat(input: {{id: {id:?}, messageId: \"first\", text: \"hello\"}}) {{ sequence }} }}"
            ),
        ] {
            let body: Value = test::call_and_read_body_json(
                &app,
                test::TestRequest::post()
                    .uri("/graphql")
                    .set_json(json!({"query":query}))
                    .to_request(),
            )
            .await;
            assert_eq!(
                body["errors"][0]["extensions"]["code"], "STORAGE_FULL",
                "{body}"
            );
        }
        assert_eq!(fs::read_dir(feedback_path)?.count(), 1);
        assert_eq!(fs::read_dir(logs)?.count(), 1);
        let history: Value = test::call_and_read_body_json(
            &app,
            test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({"query":format!("{{ chat(id: {id:?}) {{ sequence }} }}")}))
                .to_request(),
        )
        .await;
        assert_eq!(history["data"]["chat"], json!([]));
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn mutation_budgets_count_aliases_and_cookie_rotation_without_limiting_reads()
    -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([37; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Production)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let create = "createLobby(name: \"Host\", lobbyName: \"Rate test\") { id }";
        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr("192.0.2.1:1234".parse()?)
            .set_json(json!({"query": format!("mutation {{ {create} }}")}))
            .to_request();
        let response = test::call_service(&app, request).await;
        let host = response.response().cookies().next().fixture()?.into_owned();
        let body: Value = test::read_body_json(response).await;
        assert!(body.get("errors").is_none(), "{body}");
        let request = test::TestRequest::post().uri("/graphql")
            .peer_addr("192.0.2.1:1234".parse()?).cookie(host.clone())
            .set_json(json!({"query": format!("mutation {{ a: {create} b: {create} c: {create} d: {create} }}")})).to_request();
        let response = test::call_service(&app, request).await;
        let body: Value = test::read_body_json(response).await;
        assert_eq!(body["errors"][0]["extensions"]["code"], "RATE_LIMITED");
        assert_eq!(body["errors"][0]["extensions"]["retryAfterSeconds"], 60);
        assert_eq!(body["errors"][0]["path"], json!(["d"]));
        // Dropping cookies does not bypass the address budget. Four creations
        // have run so far; six more are allowed, then the shared IP is limited.
        for index in 0..7 {
            let request = test::TestRequest::post()
                .uri("/graphql")
                .peer_addr("192.0.2.1:1234".parse()?)
                .insert_header(("x-forwarded-for", format!("198.51.100.{index}")))
                .set_json(json!({"query": format!("mutation {{ {create} }}")}))
                .to_request();
            let response = test::call_service(&app, request).await;
            let body: Value = test::read_body_json(response).await;
            if index < 6 {
                assert!(body.get("errors").is_none(), "{body}");
            } else {
                assert_eq!(body["errors"][0]["extensions"]["code"], "RATE_LIMITED");
            }
        }
        // Turn and lobby budgets are independent. Invalid turns also count.
        for index in 0..7 {
            let request = test::TestRequest::post().uri("/graphql")
                .peer_addr("192.0.2.1:1234".parse()?).cookie(host.clone())
                .set_json(json!({"query": "mutation { submitTurn(id: \"missing\", turnNumber: 1, orders: []) { turnNumber } }"})).to_request();
            let response = test::call_service(&app, request).await;
            let body: Value = test::read_body_json(response).await;
            if index < 6 {
                assert_eq!(body["errors"][0]["message"], "this game no longer exists.");
            } else {
                assert_eq!(body["errors"][0]["extensions"]["code"], "RATE_LIMITED");
            }
        }
        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr("192.0.2.1:1234".parse()?)
            .set_json(json!({"query": "{ health }"}))
            .to_request();
        let response = test::call_service(&app, request).await;
        let body: Value = test::read_body_json(response).await;
        assert_eq!(body["data"]["health"], true);
        Ok(())
    }

    #[actix_web::test]
    async fn feedback_validates_and_only_acknowledges_persisted_submissions() -> TestResult<()> {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };
        let root = std::env::temp_dir().join(format!(
            "fightlines-feedback-api-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let frontend = root.join("public");
        fs::create_dir_all(&frontend)?;
        let directory = root.join("feedback");
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([29; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Production)))
                .app_data(web::Data::new(feedback::Directory::open(
                    directory.clone(),
                    &frontend,
                )?))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let query = "mutation($text: String!) { submitFeedback(text: $text) }";
        for text in ["   ".to_owned(), "x".repeat(5001)] {
            let request = test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({"query": query, "variables": {"text": text}}))
                .to_request();
            let response = test::call_service(&app, request).await;
            let body: Value = test::read_body_json(response).await;
            assert!(body.get("errors").is_some(), "{body}");
            assert_eq!(fs::read_dir(&directory)?.count(), 0);
        }
        // Feedback works before a player has a lobby or a session cookie.
        let request = test::TestRequest::post()
            .uri("/graphql")
            .set_json(json!({"query": query, "variables": {"text": "  feedback\n世界  "}}))
            .to_request();
        let response = test::call_service(&app, request).await;
        assert_eq!(response.status(), StatusCode::OK);
        let body: Value = test::read_body_json(response).await;
        assert!(body.get("errors").is_none(), "{body}");
        assert_eq!(body["data"]["submitFeedback"], true);
        let file = fs::read_dir(&directory)?.next().fixture()??;
        let record: Value = serde_json::from_slice(&fs::read(file.path())?)?;
        assert_eq!(record["text"], "feedback\n世界");
        assert!(record.get("session").is_none());
        fs::remove_dir_all(&directory)?;
        let request = test::TestRequest::post()
            .uri("/graphql")
            .set_json(json!({"query": query, "variables": {"text": "unsaved feedback"}}))
            .to_request();
        let response = test::call_service(&app, request).await;
        let body: Value = test::read_body_json(response).await;
        assert_eq!(body["errors"][0]["extensions"]["code"], "INTERNAL_ERROR");
        assert!(!body.to_string().contains("unsaved feedback"));
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn joins_require_a_cookie_from_a_previous_request() -> TestResult {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([30; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let request = |query: &str| {
            test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({ "query": query }))
        };
        let create = r#"createLobby(name: "Host", lobbyName: "Invite") { id }"#;
        let host = request(&format!("mutation {{ {create} }}"));
        let created: Value = test::call_and_read_body_json(&app, host.to_request()).await;
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;

        for join in [
            format!(r#"joinLobby(id: {id:?}, name: "Guest") {{ id }}"#),
            r#"joinMatchMaking(name: "Guest") { __typename }"#.to_owned(),
        ] {
            let mutation = format!("mutation {{ {join} }}");
            for attempt in [
                request(&mutation),
                request(&mutation).insert_header(("Cookie", "fightlines_session=")),
                request(&format!("mutation {{ {create} {join} }}")),
            ] {
                let response = test::call_service(&app, attempt.to_request()).await;
                let body: Value = test::read_body_json(response).await;
                assert_eq!(
                    body["errors"][0]["message"],
                    "please enable cookies and reload the page before joining.",
                    "{body}"
                );
            }
        }

        // The lobby still has a free seat and a new arrival has nobody to pair with.
        let load = request(&format!("{{ lobby(id: {id:?}) {{ players {{ name }} }} }}"));
        let response = test::call_service(&app, load.to_request()).await;
        let cookie = response.response().cookies().next().fixture()?.into_owned();
        let lobby: Value = test::read_body_json(response).await;
        assert_eq!(
            lobby["data"]["lobby"]["players"],
            json!([{ "name": "Host" }])
        );
        assert_eq!(cookie.name(), "fightlines_visitor");
        let join = request(r#"mutation { joinMatchMaking(name: "New") { __typename } }"#)
            .cookie(cookie.clone());
        let response = test::call_service(&app, join.to_request()).await;
        let player = response
            .response()
            .cookies()
            .find(|issued| issued.name() == "fightlines_session")
            .fixture()?
            .into_owned();
        assert_eq!(player.value(), cookie.value());
        assert!(response.response().cookies().any(|issued| {
            issued.name() == cookie.name() && issued.max_age().is_some_and(|age| age.is_zero())
        }));
        let queued: Value = test::read_body_json(response).await;
        assert_eq!(
            queued["data"]["joinMatchMaking"]["__typename"],
            "MatchMakingWaiting"
        );
        Ok(())
    }

    #[actix_web::test]
    async fn delayed_visitor_cookie_cannot_displace_a_joined_player() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([31; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let request = |query: &str| {
            test::TestRequest::post()
                .uri("/graphql")
                .set_json(json!({ "query": query }))
        };
        let create =
            request(r#"mutation { createLobby(name: "Host", lobbyName: "Invite") { id } }"#);
        let created: Value = test::call_and_read_body_json(&app, create.to_request()).await;
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        let lobby = format!("{{ lobby(id: {id:?}) {{ isMember isHost }} }}");
        let load = test::call_service(&app, request(&lobby).to_request()).await;
        let visitor = load.response().cookies().next().fixture()?.into_owned();
        let other = request("{ matchMaking { __typename } }");
        let late = test::call_service(&app, other.to_request()).await;
        let stale = late.response().cookies().next().fixture()?.into_owned();
        assert_eq!(stale.name(), "fightlines_visitor");
        assert_ne!(visitor.value(), stale.value());

        let join = request(&format!(
            r#"mutation {{ joinLobby(id: {id:?}, name: "Guest") {{ isMember }} }}"#
        ))
        .cookie(visitor.clone());
        let response = test::call_service(&app, join.to_request()).await;
        let player = response
            .response()
            .cookies()
            .find(|cookie| cookie.name() == "fightlines_session")
            .fixture()?
            .into_owned();
        assert_eq!(player.value(), visitor.value());
        for cookies in [
            format!("{}; {}", stale.stripped(), player.stripped()),
            format!("{}; {}", player.stripped(), stale.stripped()),
        ] {
            let read = request(&lobby).insert_header(("Cookie", cookies));
            let response = test::call_service(&app, read.to_request()).await;
            assert_eq!(response.response().cookies().count(), 0);
            let body: Value = test::read_body_json(response).await;
            assert_eq!(
                body["data"]["lobby"],
                json!({"isMember": true, "isHost": false})
            );
        }
        Ok(())
    }

    #[actix_web::test]
    async fn hosting_environment_controls_host_and_guest_cookie_security() -> TestResult<()> {
        use actix_web::cookie::SameSite;

        for environment in [Environment::Development, Environment::Production] {
            let app = test::init_service(
                App::new()
                    .app_data(web::Data::new(Store::new(crate::seed::Seed::new([29; 32]))))
                    .app_data(web::Data::new(endpoint(environment)))
                    .route("/graphql", web::post().to(handle)),
            )
            .await;
            // The proxy-to-application connection is HTTP in production. Cookie
            // security follows trusted configuration, independent of proxy headers.
            let request = test::TestRequest::post()
                .uri("http://localhost/graphql")
                .insert_header(("X-Forwarded-Proto", "https"))
                .set_json(json!({"query": "mutation { createLobby(name: \"Host\", lobbyName: \"Cookie test\") { id } }"}))
                .to_request();
            let response = test::call_service(&app, request).await;
            assert_eq!(response.status(), StatusCode::OK);
            let host_cookie = response.response().cookies().next().fixture()?.into_owned();
            let body: Value = test::read_body_json(response).await;
            assert!(body.get("errors").is_none(), "{body}");
            let id = body["data"]["createLobby"]["id"].as_str().fixture()?;
            let request = test::TestRequest::post()
                .uri("http://localhost/graphql")
                .set_json(json!({"query": format!("{{ lobby(id: {id:?}) {{ id }} }}")}))
                .to_request();
            let response = test::call_service(&app, request).await;
            assert_eq!(response.status(), StatusCode::OK);
            let guest_cookie = response.response().cookies().next().fixture()?.into_owned();
            let body: Value = test::read_body_json(response).await;
            assert!(body.get("errors").is_none(), "{body}");
            for cookie in [host_cookie, guest_cookie] {
                assert_eq!(
                    cookie.secure() == Some(true),
                    environment == Environment::Production
                );
                assert_eq!(cookie.http_only(), Some(true));
                assert_eq!(cookie.same_site(), Some(SameSite::Lax));
                assert_eq!(cookie.path(), Some("/"));
                assert_eq!(
                    cookie.max_age(),
                    Some(actix_web::cookie::time::Duration::days(30))
                );
            }
        }
        Ok(())
    }

    #[actix_web::test]
    async fn combat_chart_is_read_only_and_rejects_invalid_health() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([0; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let query = "query($input: CombatChartInput!) { combatChart(input: $input) { attacker defender defense cover remainingHp calculation { damage factors { defenderFacing attackerAim } } } }";
        for health in [8, 0, 17] {
            let request = test::TestRequest::post()
                .uri("/graphql")
                .peer_addr("192.0.2.1:1234".parse()?)
                .set_json(json!({"query": query, "variables": { "input": {
                    "attack": "INDIRECT_FIRE", "attackerHp": health, "defenderHp": 16,
                    "attackerAim": "REAR", "readyOrder": "STAND_GROUND",
                    "entrenchedInfantry": false, "fortress": false
                }}}))
                .to_request();
            let body: Value = test::call_and_read_body_json(&app, request).await;
            if health == 8 {
                assert!(body.get("errors").is_none(), "{body}");
                let hits = body["data"]["combatChart"].as_array().fixture()?;
                assert_eq!(hits.len(), 12);
                for hit in hits {
                    assert_eq!(hit["attacker"], "FIELD_GUN");
                    assert_eq!(hit["calculation"]["factors"]["defenderFacing"], 1.0);
                    assert_eq!(hit["calculation"]["factors"]["attackerAim"], 1.0);
                }
            } else {
                assert!(body["errors"].is_array(), "{body}");
            }
        }
        Ok(())
    }

    #[actix_web::test]
    async fn map_options_are_public_and_match_the_server_catalog() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([0; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        // No session, editor mode, or localhost access is needed to list playable maps.
        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr("192.0.2.1:1234".parse()?)
            .set_json(json!({"query": "{ mapOptions __type(name: \"MapId\") { kind } }"}))
            .to_request();
        let body: Value = test::call_and_read_body_json(&app, request).await;
        assert!(body.get("errors").is_none(), "{body}");
        let options: Vec<MapId> = map_id::options().fixture()?;
        let expected: juniper::InputValue = juniper::ToInputValue::to_input_value(&options);
        assert_eq!(body["data"]["mapOptions"], serde_json::to_value(expected)?);
        let values = body["data"]["mapOptions"].as_array().fixture()?;
        assert_eq!(body["data"]["__type"]["kind"], "SCALAR");
        for value in values {
            assert_eq!(values.iter().filter(|option| *option == value).count(), 1);
        }
        Ok(())
    }

    #[actix_web::test]
    async fn draft_catalogs_and_playtesting_require_local_editor_access() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([93; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .app_data(web::Data::new(map_editor::Editor {
                    directory: map_id::directory(),
                    frontend: std::path::PathBuf::new(),
                    writes: Mutex::new(()),
                }))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let maps = map_id::catalog_in(&map_id::directory()).fixture()?;
        for (peer, access) in [
            ("127.0.0.1:1234", map_id::CatalogAccess::Editor),
            ("192.0.2.1:1234", map_id::CatalogAccess::Public),
        ] {
            let request = test::TestRequest::post().uri("/graphql")
                .peer_addr(peer.parse()?)
                .set_json(json!({"query": "{ mapOptions mapPreviews { mapType definition { releaseStatus } } }"}))
                .to_request();
            let body: Value = test::call_and_read_body_json(&app, request).await;
            assert!(body.get("errors").is_none(), "{body}");
            let expected: juniper::InputValue =
                juniper::ToInputValue::to_input_value(&access.options().fixture()?);
            assert_eq!(body["data"]["mapOptions"], serde_json::to_value(expected)?);
            let previews = body["data"]["mapPreviews"].as_array().fixture()?;
            assert_eq!(previews.len(), access.options().fixture()?.len());
            if peer != "127.0.0.1:1234" {
                for preview in previews {
                    assert_eq!(preview["definition"]["releaseStatus"], "RELEASED");
                }
            }
        }
        // Authored layouts remain freely editable; exercise draft playtesting
        // for whichever draft is currently in the catalog.
        if let Some(draft) = maps
            .iter()
            .find(|map| map.definition.release_status == MapReleaseStatus::Draft)
        {
            let request = test::TestRequest::post().uri("/graphql")
                .peer_addr("127.0.0.1:1234".parse()?)
                .set_json(json!({"query": "mutation { createLobby(name: \"Host\", lobbyName: \"Draft test\") { id mapType } }"}))
                .to_request();
            let response = test::call_service(&app, request).await;
            let host = response.response().cookies().next().fixture()?.into_owned();
            let body: Value = test::read_body_json(response).await;
            assert!(body.get("errors").is_none(), "{body}");
            let id = body["data"]["createLobby"]["id"].as_str().fixture()?;
            let map = draft.map_type.as_str();
            for (peer, query, succeeds) in [
                (
                    "192.0.2.1:1234",
                    format!(
                        "mutation {{ setLobbyMap(id: {id:?}, mapType: {map:?}) {{ mapType }} }}"
                    ),
                    false,
                ),
                (
                    "127.0.0.1:1234",
                    format!(
                        "mutation {{ setLobbyMap(id: {id:?}, mapType: {map:?}) {{ mapType }} }}"
                    ),
                    true,
                ),
                (
                    "127.0.0.1:1234",
                    format!(
                        "mutation {{ setLobbyController(id: {id:?}, controller: AI) {{ id }} }}"
                    ),
                    true,
                ),
                (
                    "192.0.2.1:1234",
                    format!("mutation {{ startGame(id: {id:?}) {{ id }} }}"),
                    false,
                ),
                (
                    "127.0.0.1:1234",
                    format!("mutation {{ startGame(id: {id:?}) {{ id }} }}"),
                    true,
                ),
            ] {
                let request = test::TestRequest::post()
                    .uri("/graphql")
                    .peer_addr(peer.parse()?)
                    .cookie(host.clone())
                    .set_json(json!({"query": query}))
                    .to_request();
                let body: Value = test::call_and_read_body_json(&app, request).await;
                assert_eq!(body.get("errors").is_none(), succeeds, "{body}");
                if !succeeds {
                    assert!(
                        body["errors"][0]["message"]
                            .as_str()
                            .fixture()?
                            .contains("not released"),
                        "{body}"
                    );
                }
            }
        }
        Ok(())
    }

    #[actix_web::test]
    async fn map_previews_are_public_and_match_current_definitions() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([0; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        let request = test::TestRequest::post()
            .uri("/graphql")
            .peer_addr("192.0.2.1:1234".parse()?)
            .set_json(json!({"query": "{ mapPreviews { mapType definition { description width height theme features { position { x y } terrain } buildings { position { x y } kind } units { id position { x y } playerNumber kind direction } } } }"}))
            .to_request();
        let body: Value = test::call_and_read_body_json(&app, request).await;
        assert!(body.get("errors").is_none(), "{body}");
        let previews = body["data"]["mapPreviews"].as_array().fixture()?;
        assert_eq!(previews.len(), map_id::options().fixture()?.len());
        for (preview, kind) in previews.iter().zip(map_id::options().fixture()?) {
            let definition = kind.definition().fixture()?;
            let map_type: juniper::InputValue = juniper::ToInputValue::to_input_value(&kind);
            assert_eq!(preview["mapType"], serde_json::to_value(map_type)?);
            assert_eq!(preview["definition"]["description"], definition.description);
            assert_eq!(preview["definition"]["width"], definition.width);
            assert_eq!(preview["definition"]["height"], definition.height);
            assert_eq!(
                preview["definition"]["features"]
                    .as_array()
                    .fixture()?
                    .len(),
                definition.features.len()
            );
            assert_eq!(
                preview["definition"]["buildings"]
                    .as_array()
                    .fixture()?
                    .len(),
                definition.buildings.len()
            );
            assert_eq!(
                preview["definition"]["units"].as_array().fixture()?.len(),
                definition.units.len()
            );
        }
        Ok(())
    }

    #[actix_web::test]
    async fn game_archives_replay_human_and_ai_turns_and_preserve_state_on_disk_failure()
    -> TestResult<()> {
        use crate::{game_log, seed::Seed};
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };
        let root = std::env::temp_dir().join(format!(
            "fightlines-game-logs-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        for ai in [false, true] {
            let directory = root.join(if ai { "ai" } else { "human" });
            let store = Store::new(Seed::new([34; 32]))
                .with_game_logs(game_log::Directory::open(directory.clone())?);
            let app = test::init_service(
                App::new()
                    .app_data(web::Data::new(store))
                    .app_data(web::Data::new(endpoint(Environment::Development)))
                    .route("/graphql", web::post().to(handle)),
            )
            .await;
            macro_rules! execute {
                ($query:expr, $cookie:expr) => {{
                    let mut request = test::TestRequest::post().uri("/graphql")
                        .set_json(json!({"query": $query}));
                    if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                    let response = test::call_service(&app, request.to_request()).await;
                    let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                    let body: Value = test::read_body_json(response).await;
                    (body, cookie)
                }};
            }
            let (created, host) = execute!(
                "mutation { createLobby(name: \"Archive host\", lobbyName: \"Archive test\") { id mapType } }",
                None
            );
            let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
            let guest = if ai {
                let (selected, _) = execute!(
                    format!(
                        "mutation {{ setLobbyController(id: \"{id}\", controller: AI) {{ id }} }}"
                    ),
                    host.clone()
                );
                assert!(selected.get("errors").is_none(), "{selected}");
                None
            } else {
                let (_, guest) = execute!(format!("{{ lobby(id: {id:?}) {{ id }} }}"), None);
                let (joined, _) = execute!(
                    format!(
                        "mutation {{ joinLobby(id: \"{id}\", name: \"Archive guest\") {{ id }} }}"
                    ),
                    guest.clone()
                );
                assert!(joined.get("errors").is_none(), "{joined}");
                guest
            };
            let start = format!("mutation {{ startGame(id: \"{id}\") {{ gameUrl }} }}");
            let offline = directory.with_extension("offline");
            fs::rename(&directory, &offline)?;
            let (failed, _) = execute!(&start, host.clone());
            assert!(failed["errors"].is_array(), "{failed}");
            fs::rename(&offline, &directory)?;
            for _ in 0..2 {
                let (started, _) = execute!(&start, host.clone());
                assert!(started.get("errors").is_none(), "{started}");
            }
            let paths = fs::read_dir(&directory)?.collect::<Result<Vec<_>, _>>()?;
            assert_eq!(paths.len(), 1);
            let archive = paths.first().fixture()?.path();
            assert!(game_log::replay(&archive)?.contains("0 submission records"));
            let initial: Value =
                serde_json::from_reader(fs::File::open(archive.join("00000000.json"))?)?;
            assert_eq!(
                initial["event"]["data"]["players"][0]["name"],
                "Archive host"
            );
            let map_type = created["data"]["createLobby"]["mapType"]
                .as_str()
                .fixture()?;
            let source = MapId::parse(map_type.into())?.scenario().fixture()?;
            let orders = |player| -> TestResult<String> {
                source
                    .units
                    .iter()
                    .filter(|unit| unit.player_number() == player)
                    .map(|unit| {
                        let position = unit.board_position().fixture()?;
                        Ok(format!(
                            "{{ unitId: \"{}\", path: [{{ x: {}, y: {} }}] }}",
                            unit.id(),
                            position.x(),
                            position.y()
                        ))
                    })
                    .collect::<TestResult<Vec<_>>>()
                    .map(|orders| orders.join(","))
            };
            let submit = |orders: &str| {
                format!(
                    "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: [{orders}]) {{ turnNumber submitted opponentSubmitted }} }}"
                )
            };
            let query =
                format!("{{ game(id: \"{id}\") {{ turnNumber submitted opponentSubmitted }} }}");
            let (invalid, _) = execute!(submit(""), host.clone());
            assert!(invalid["errors"].is_array());
            let (unauthorized, _) = execute!(submit(&orders(PlayerNumber::Player1)?), None);
            assert!(unauthorized["errors"].is_array());
            assert_eq!(fs::read_dir(&archive)?.count(), 1);
            let offline_archive = archive.with_extension("offline");
            fs::rename(&archive, &offline_archive)?;
            let (failed, _) = execute!(submit(&orders(PlayerNumber::Player1)?), host.clone());
            assert!(failed["errors"].is_array());
            let (unchanged, _) = execute!(&query, host.clone());
            assert_eq!(unchanged["data"]["game"]["turnNumber"], 1);
            assert_eq!(unchanged["data"]["game"]["submitted"], false);
            fs::rename(&offline_archive, &archive)?;
            let (accepted, _) = execute!(submit(&orders(PlayerNumber::Player1)?), host.clone());
            assert!(accepted.get("errors").is_none(), "{accepted}");
            if !ai {
                assert_eq!(accepted["data"]["submitTurn"]["turnNumber"], 1);
                assert!(game_log::replay(&archive)?.contains("1 submission records"));
                // A retry cannot replace locked orders, nor add duplicate log records.
                let (retry, _) = execute!(submit(""), host.clone());
                assert!(retry.get("errors").is_none(), "{retry}");
                assert_eq!(fs::read_dir(&archive)?.count(), 2);
                fs::rename(&archive, &offline_archive)?;
                let (failed, _) = execute!(submit(&orders(PlayerNumber::Player2)?), guest.clone());
                assert!(failed["errors"].is_array());
                let (waiting, _) = execute!(&query, guest.clone());
                assert_eq!(waiting["data"]["game"]["submitted"], false);
                assert_eq!(waiting["data"]["game"]["opponentSubmitted"], true);
                fs::rename(&offline_archive, &archive)?;
                let (accepted, _) =
                    execute!(submit(&orders(PlayerNumber::Player2)?), guest.clone());
                assert!(accepted.get("errors").is_none(), "{accepted}");
            }
            let (resolved, _) = execute!(&query, host.clone());
            assert_eq!(resolved["data"]["game"]["turnNumber"], 2);
            let expected = if ai { 1 } else { 2 };
            assert_eq!(fs::read_dir(&archive)?.count(), expected + 1);
            // Reopen files after gameplay; replay needs no live store or session.
            assert!(game_log::replay(&archive)?.contains(&format!(
                "Verified {expected} submission records; next turn 2"
            )));
            for entry in fs::read_dir(&archive)? {
                let bytes = fs::read_to_string(entry?.path())?;
                assert!(!bytes.contains("session"));
                assert!(!bytes.contains(host.as_ref().fixture()?.value()));
                if let Some(guest) = &guest {
                    assert!(!bytes.contains(guest.value()));
                }
            }
            let last = archive.join(format!("{expected:08}.json"));
            let mut changed: Value = serde_json::from_reader(fs::File::open(&last)?)?;
            changed["event"]["data"]["next_turn_number"] = json!(99);
            fs::write(&last, serde_json::to_vec(&changed)?)?;
            assert!(
                game_log::replay(&archive)
                    .err()
                    .fixture()?
                    .to_string()
                    .contains("replay differs")
            );
        }
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn resignation_is_authorized_terminal_and_durably_shared() -> TestResult<()> {
        use crate::{game_log, seed::Seed};
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };
        let root = std::env::temp_dir().join(format!(
            "fightlines-resign-{}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        for swapped in [false, true] {
            for resign_guest in [false, true] {
                for pending in [false, true] {
                    let directory = root.join(format!("{swapped}-{resign_guest}-{pending}"));
                    let app = test::init_service(
                        App::new()
                            .app_data(web::Data::new(
                                Store::new(Seed::new([47; 32]))
                                    .with_game_logs(game_log::Directory::open(directory.clone())?),
                            ))
                            .app_data(web::Data::new(endpoint(Environment::Development)))
                            .route("/graphql", web::post().to(handle)),
                    )
                    .await;
                    macro_rules! execute {
                        ($query:expr, $cookie:expr) => {{
                            let mut request = test::TestRequest::post().uri("/graphql")
                                .set_json(json!({"query": $query}));
                            if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                            let response = test::call_service(&app, request.to_request()).await;
                            let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                            let body: Value = test::read_body_json(response).await;
                            (body, cookie)
                        }};
                    }
                    let (created, host) = execute!(
                        "mutation { createLobby(name: \"Host\", lobbyName: \"Resign test\") { id mapType } }",
                        None
                    );
                    let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
                    let (_, guest) = execute!(format!("{{ lobby(id: {id:?}) {{ id }} }}"), None);
                    let (joined, _) = execute!(
                        format!("mutation {{ joinLobby(id: \"{id}\", name: \"Guest\") {{ id }} }}"),
                        guest.clone()
                    );
                    assert!(joined.get("errors").is_none(), "{joined}");
                    if swapped {
                        let (swapped, _) = execute!(
                            format!(
                                "mutation {{ setLobbySide(id: \"{id}\", playerNumber: PLAYER2) {{ id }} }}"
                            ),
                            host.clone()
                        );
                        assert!(swapped.get("errors").is_none(), "{swapped}");
                    }
                    let (started, _) = execute!(
                        format!("mutation {{ startGame(id: \"{id}\") {{ id }} }}"),
                        host.clone()
                    );
                    assert!(started.get("errors").is_none(), "{started}");
                    let fields = "turnNumber submitted opponentSubmitted outcome { winner resigned } scenario { units { id } }";
                    let resign = format!("mutation {{ resignGame(id: \"{id}\") {{ {fields} }} }}");
                    let query = format!("{{ game(id: \"{id}\") {{ {fields} }} }}");
                    for identity in [
                        None,
                        Some(
                            SessionToken::from_token("outsider".into())
                                .cookie(Environment::Development),
                        ),
                    ] {
                        let (denied, _) = execute!(&resign, identity);
                        assert!(denied["errors"].is_array(), "{denied}");
                    }
                    let (before, _) = execute!(&query, host.clone());
                    if pending {
                        let host_side = if swapped {
                            PlayerNumber::Player2
                        } else {
                            PlayerNumber::Player1
                        };
                        let map_type = created["data"]["createLobby"]["mapType"]
                            .as_str()
                            .fixture()?;
                        let orders = MapId::parse(map_type.into())?
                            .scenario()
                            .fixture()?
                            .units
                            .iter()
                            .filter(|unit| unit.player_number() == host_side)
                            .map(|unit| -> TestResult<String> {
                                let pos = unit.board_position().fixture()?;
                                Ok(format!(
                                    "{{ unitId: \"{}\", path: [{{ x: {}, y: {} }}] }}",
                                    unit.id(),
                                    pos.x(),
                                    pos.y()
                                ))
                            })
                            .collect::<TestResult<Vec<_>>>()?
                            .join(",");
                        let (submitted, _) = execute!(
                            format!(
                                "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: [{orders}]) {{ submitted }} }}"
                            ),
                            host.clone()
                        );
                        assert_eq!(
                            submitted["data"]["submitTurn"]["submitted"], true,
                            "{submitted}"
                        );
                    }
                    let archive = fs::read_dir(&directory)?.next().fixture()??.path();
                    let offline = archive.with_extension("offline");
                    fs::rename(&archive, &offline)?;
                    let resigning = if resign_guest {
                        guest.clone()
                    } else {
                        host.clone()
                    };
                    let (failed, _) = execute!(&resign, resigning.clone());
                    assert!(failed["errors"].is_array(), "{failed}");
                    let (unchanged, _) = execute!(&query, host.clone());
                    assert!(unchanged["data"]["game"]["outcome"].is_null());
                    assert_eq!(unchanged["data"]["game"]["submitted"], pending);
                    fs::rename(&offline, &archive)?;
                    let (ended, _) = execute!(&resign, resigning.clone());
                    assert!(ended.get("errors").is_none(), "{ended}");
                    let expected_winner = if swapped == resign_guest {
                        "PLAYER2"
                    } else {
                        "PLAYER1"
                    };
                    assert_eq!(
                        ended["data"]["resignGame"]["outcome"],
                        json!({"winner": expected_winner, "resigned": true})
                    );
                    for identity in [host.clone(), guest.clone()] {
                        let (observed, _) = execute!(&query, identity.clone());
                        assert_eq!(observed["data"]["game"], ended["data"]["resignGame"]);
                        assert_eq!(observed["data"]["game"]["turnNumber"], 1);
                        assert_eq!(observed["data"]["game"]["submitted"], false);
                        // A retry or the opponent resigning cannot reverse the first result.
                        let (retry, _) = execute!(&resign, identity.clone());
                        assert_eq!(retry["data"]["resignGame"], ended["data"]["resignGame"]);
                        let (rejected, _) = execute!(
                            format!(
                                "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: []) {{ turnNumber }} }}"
                            ),
                            identity
                        );
                        assert!(rejected["errors"].is_array());
                    }
                    assert!(
                        ended["data"]["resignGame"]["scenario"]["units"]
                            .as_array()
                            .fixture()?
                            .len()
                            >= before["data"]["game"]["scenario"]["units"]
                                .as_array()
                                .fixture()?
                                .len()
                    );
                    let archived = game_log::Archive::read(&archive)?;
                    let final_record = archived.submissions.last().fixture()?;
                    assert_eq!(
                        serde_json::to_value(&final_record.scenario)?,
                        serde_json::to_value(&archived.started.scenario)?
                    );
                    assert_eq!(archived.turn_count(), 0);
                    assert_eq!(archived.submissions.len(), if pending { 2 } else { 1 });
                    assert!(game_log::replay(&archive)?.contains("Resignation"));
                }
            }
        }
        fs::remove_dir_all(root)?;
        Ok(())
    }

    #[actix_web::test]
    async fn human_can_join_after_ai_slot_is_reopened() -> TestResult<()> {
        for environment in [Environment::Development, Environment::Production] {
            let app = test::init_service(
                App::new()
                    .app_data(web::Data::new(Store::new(crate::seed::Seed::new([31; 32]))))
                    .app_data(web::Data::new(endpoint(environment)))
                    .route("/graphql", web::post().to(handle)),
            )
            .await;
            macro_rules! execute {
                ($query:expr, $cookie:expr) => {{
                    let mut request = test::TestRequest::post().uri("/graphql")
                        .set_json(json!({ "query": $query }));
                    if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                    let response = test::call_service(&app, request.to_request()).await;
                    let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                    let body: Value = test::read_body_json(response).await;
                    (body, cookie)
                }};
            }
            let (other, existing_guest) = execute!(
                "mutation { createLobby(name: \"Guest\", lobbyName: \"Other lobby\") { id } }",
                None
            );
            assert!(other.get("errors").is_none(), "{other}");
            let existing_guest = existing_guest.fixture()?;
            for side in ["PLAYER1", "PLAYER2"] {
                for guest in [None, Some(existing_guest.clone())] {
                    let (created, host) = execute!(
                        "mutation { createLobby(name: \"Host\", lobbyName: \"Reopened slot\") { id } }",
                        None
                    );
                    let host = host.fixture()?;
                    let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
                    let (_, issued) =
                        execute!(format!("{{ lobby(id: {id:?}) {{ id }} }}"), guest.clone());
                    assert_eq!(issued.is_some(), guest.is_none());
                    let guest = issued.or(guest);
                    let (chosen, _) = execute!(
                        format!(
                            "mutation {{ setLobbySide(id: \"{id}\", playerNumber: {side}) {{ id }} }}"
                        ),
                        Some(host.clone())
                    );
                    assert!(chosen.get("errors").is_none(), "{chosen}");
                    let join = format!(
                        "mutation {{ joinLobby(id: \"{id}\", name: \"Guest\") {{ isMember players {{ isYou controller playerNumber }} }} }}"
                    );
                    // Retrying a full-lobby rejection must work once the host removes AI.
                    for _ in 0..2 {
                        let (selected, _) = execute!(
                            format!(
                                "mutation {{ setLobbyController(id: \"{id}\", controller: AI) {{ players {{ controller }} }} }}"
                            ),
                            Some(host.clone())
                        );
                        assert!(selected.get("errors").is_none(), "{selected}");
                        assert_eq!(
                            selected["data"]["setLobbyController"]["players"][1]["controller"],
                            "AI"
                        );
                        let (full, _) = execute!(&join, guest.clone());
                        assert!(
                            full["errors"][0]["message"]
                                .as_str()
                                .fixture()?
                                .contains("the lobby is full"),
                            "{full}"
                        );
                        let (reopened, _) = execute!(
                            format!(
                                "mutation {{ setLobbyController(id: \"{id}\", controller: HUMAN) {{ players {{ controller playerNumber }} }} }}"
                            ),
                            Some(host.clone())
                        );
                        assert!(reopened.get("errors").is_none(), "{reopened}");
                        let players = reopened["data"]["setLobbyController"]["players"]
                            .as_array()
                            .fixture()?;
                        assert_eq!(players.len(), 1);
                        assert_eq!(players[0]["controller"], "HUMAN");
                        assert_eq!(players[0]["playerNumber"], side);
                    }
                    let (joined, _) = execute!(&join, guest.clone());
                    assert!(joined.get("errors").is_none(), "{joined}");
                    assert_eq!(joined["data"]["joinLobby"]["isMember"], true);
                    assert_eq!(joined["data"]["joinLobby"]["players"][1]["isYou"], true);
                    assert_eq!(
                        joined["data"]["joinLobby"]["players"][1]["controller"],
                        "HUMAN"
                    );
                    let (rejoined, _) = execute!(&join, guest);
                    assert!(rejoined.get("errors").is_none(), "{rejoined}");
                    assert_eq!(
                        rejoined["data"]["joinLobby"]["players"]
                            .as_array()
                            .fixture()?
                            .len(),
                        2
                    );
                }
            }
        }
        Ok(())
    }

    #[actix_web::test]
    async fn ai_easy_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI", "Ai").await
    }

    #[actix_web::test]
    async fn ai_medium_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI_MEDIUM", "ArtillerySpotters").await
    }

    #[actix_web::test]
    async fn ai_hard_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI_HARD", "Learned").await
    }

    #[actix_web::test]
    async fn ai_checkpoint_040_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI_CHECKPOINT_040", "Checkpoint040").await
    }

    #[actix_web::test]
    async fn ai_checkpoint_05h_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI_CHECKPOINT_05H", "Checkpoint05h").await
    }

    #[actix_web::test]
    async fn ai_checkpoint_05b_lobby_authorization_and_turns_over_graphql() -> TestResult<()> {
        assert_ai_lobby_authorization_and_turns("AI_CHECKPOINT_05B", "Checkpoint05b").await
    }

    async fn assert_ai_lobby_authorization_and_turns(
        controller: &str,
        recorded_controller: &str,
    ) -> TestResult<()> {
        use std::{
            fs,
            time::{SystemTime, UNIX_EPOCH},
        };

        let directory = std::env::temp_dir().join(format!(
            "fightlines-ai-controller-{}-{controller}-{}",
            std::process::id(),
            SystemTime::now().duration_since(UNIX_EPOCH)?.as_nanos()
        ));
        let store = Store::new(crate::seed::Seed::new([19; 32]))
            .with_game_logs(crate::game_log::Directory::open(directory.clone())?);
        let endpoint = web::Data::new(endpoint(Environment::Development));
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(store))
                .app_data(endpoint.clone())
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        macro_rules! execute {
            ($query:expr, $cookie:expr) => {{
                let mut request = test::TestRequest::post().uri("/graphql")
                    .set_json(json!({ "query": $query }));
                if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                let response = test::call_service(&app, request.to_request()).await;
                let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                let body: Value = test::read_body_json(response).await;
                (body, cookie)
            }};
        }
        let (created, host) = execute!(
            "mutation { createLobby(name: \"Host\", lobbyName: \"AI match\") { id } }",
            None
        );
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        let ai = format!(
            "mutation {{ setLobbyController(id: \"{id}\", controller: {controller}) {{ players {{ name isAi }} isMember }} }}"
        );
        let (denied, _) = execute!(&ai, None);
        assert!(denied["errors"].is_array());
        let (selected, _) = execute!(&ai, host.clone());
        assert!(selected.get("errors").is_none(), "{selected}");
        assert_eq!(
            selected["data"]["setLobbyController"]["players"][1]["isAi"],
            true
        );
        let (updated, _) = execute!(
            format!(
                "mutation {{ setLobbyController(id: \"{id}\", controller: {controller}) {{ players {{ controller isAi }} }} }}"
            ),
            host.clone()
        );
        assert!(updated.get("errors").is_none(), "{updated}");
        assert_eq!(
            updated["data"]["setLobbyController"]["players"][0]["controller"],
            "HUMAN"
        );
        assert_eq!(
            updated["data"]["setLobbyController"]["players"][1]["controller"],
            controller
        );
        let (public, guest) = execute!(
            format!("{{ lobby(id: \"{id}\") {{ isMember isHost }} }}"),
            None
        );
        assert_eq!(public["data"]["lobby"]["isMember"], false);
        let join = format!("mutation {{ joinLobby(id: \"{id}\", name: \"Guest\") {{ id }} }}");
        let (full, _) = execute!(&join, guest.clone());
        assert!(full["errors"].is_array());
        let human = format!(
            "mutation {{ setLobbyController(id: \"{id}\", controller: HUMAN) {{ players {{ isAi }} }} }}"
        );
        let (cleared, _) = execute!(&human, host.clone());
        assert_eq!(
            cleared["data"]["setLobbyController"]["players"]
                .as_array()
                .fixture()?
                .len(),
            1
        );
        let (selected, _) = execute!(&ai, host.clone());
        assert!(selected.get("errors").is_none());
        let (started, _) = execute!(
            format!("mutation {{ startGame(id: \"{id}\") {{ gameUrl }} }}"),
            host.clone()
        );
        assert!(started.get("errors").is_none(), "{started}");
        let paths = fs::read_dir(&directory)?.collect::<Result<Vec<_>, _>>()?;
        assert_eq!(paths.len(), 1);
        let path = paths.first().fixture()?.path().join("00000000.json");
        let initial: Value = serde_json::from_reader(fs::File::open(path)?)?;
        assert_eq!(
            initial["event"]["data"]["players"][1]["controller"],
            recorded_controller
        );
        let (late, _) = execute!(&human, host.clone());
        assert!(late["errors"].is_array());
        let game_query = format!(
            "{{ game(id: \"{id}\") {{ turnNumber submitted players {{ isYou isAi controller }} scenario {{ units {{ id playerNumber location {{ ... on OnMap {{ position {{ x y }} }} }} }} }} }} }}"
        );
        let (game, _) = execute!(&game_query, host.clone());
        assert_eq!(game["data"]["game"]["players"][1]["isAi"], true);
        assert_eq!(game["data"]["game"]["players"][1]["controller"], controller);
        assert_eq!(game["data"]["game"]["players"][1]["isYou"], false);
        for number in 1..=3 {
            let (game, _) = execute!(&game_query, host.clone());
            let orders: Vec<String> = game["data"]["game"]["scenario"]["units"]
                .as_array()
                .fixture()?
                .iter()
                .filter(|unit| unit["playerNumber"] == "PLAYER1")
                .filter_map(|unit| {
                    let id = unit["id"].as_str()?;
                    let position = &unit["location"]["position"];
                    Some(format!(
                        "{{ unitId: \"{id}\", path: [{{ x: {}, y: {} }}] }}",
                        position["x"], position["y"]
                    ))
                })
                .collect();
            if number == 1 {
                let (invalid, _) = execute!(
                    format!(
                        "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: []) {{ turnNumber }} }}"
                    ),
                    host.clone()
                );
                assert!(invalid["errors"].is_array());
                let (unchanged, _) = execute!(&game_query, host.clone());
                assert_eq!(unchanged["data"]["game"]["turnNumber"], 1);
                assert_eq!(unchanged["data"]["game"]["submitted"], false);
                let permit = endpoint.mutation_limits.acquire_ai().fixture()?;
                let (busy, _) = execute!(
                    format!(
                        "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: [{}]) {{ turnNumber }} }}",
                        orders.join(",")
                    ),
                    host.clone()
                );
                assert_eq!(busy["errors"][0]["extensions"]["code"], "AI_BUSY");
                let (unchanged, _) = execute!(&game_query, host.clone());
                assert_eq!(unchanged, game);
                drop(permit);
            }
            let (result, _) = execute!(
                format!(
                    "mutation {{ submitTurn(id: \"{id}\", turnNumber: {number}, orders: [{}]) {{ turnNumber submitted lastResolution {{ turnNumber }} }} }}",
                    orders.join(",")
                ),
                host.clone()
            );
            assert!(result.get("errors").is_none(), "{result}");
            assert_eq!(result["data"]["submitTurn"]["turnNumber"], number + 1);
            assert_eq!(result["data"]["submitTurn"]["submitted"], false);
        }
        let (resigned, _) = execute!(
            format!(
                "mutation {{ resignGame(id: \"{id}\") {{ turnNumber outcome {{ winner resigned }} }} }}"
            ),
            host.clone()
        );
        assert!(resigned.get("errors").is_none(), "{resigned}");
        assert_eq!(resigned["data"]["resignGame"]["turnNumber"], 4);
        assert_eq!(
            resigned["data"]["resignGame"]["outcome"],
            json!({"winner": "PLAYER2", "resigned": true})
        );
        // A joined human retains the slot when the host attempts to select AI.
        let (created, _) = execute!(
            "mutation { createLobby(name: \"Host\", lobbyName: \"Human match\") { id } }",
            host.clone()
        );
        let other_id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        let (joined, _) = execute!(
            format!("mutation {{ joinLobby(id: \"{other_id}\", name: \"Guest\") {{ id }} }}"),
            guest.clone()
        );
        assert!(joined.get("errors").is_none());
        let change = format!(
            "mutation {{ setLobbyController(id: \"{other_id}\", controller: {controller}) {{ id }} }}"
        );
        for cookie in [host, guest] {
            let (denied, _) = execute!(&change, cookie);
            assert!(denied["errors"].is_array());
        }
        fs::remove_dir_all(directory)?;
        Ok(())
    }

    #[actix_web::test]
    async fn side_selection_preserves_identity_fog_and_turn_ownership() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([23; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        macro_rules! execute {
            ($query:expr, $cookie:expr) => {{
                let mut request = test::TestRequest::post().uri("/graphql")
                    .set_json(json!({ "query": $query }));
                if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                let response = test::call_service(&app, request.to_request()).await;
                let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                let body: Value = test::read_body_json(response).await;
                (body, cookie)
            }};
        }
        let roster = "players { name isHost isYou isAi playerNumber controller } isHost isMember";
        let (outsider, outsider_cookie) = execute!(
            "mutation { createLobby(name: \"Outsider\", lobbyName: \"Other\") { id } }",
            None
        );
        assert!(outsider.get("errors").is_none());
        for controller in ["HUMAN", "AI"] {
            let ai = controller != "HUMAN";
            for host_side in [PlayerNumber::Player1, PlayerNumber::Player2] {
                let side = match host_side {
                    PlayerNumber::Player1 => "PLAYER1",
                    PlayerNumber::Player2 => "PLAYER2",
                };
                let other_side = match host_side {
                    PlayerNumber::Player1 => "PLAYER2",
                    PlayerNumber::Player2 => "PLAYER1",
                };
                let (created, host) = execute!(
                    "mutation { createLobby(name: \"Host\", lobbyName: \"Choose sides\") { id mapType } }",
                    None
                );
                let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
                let map_type = created["data"]["createLobby"]["mapType"]
                    .as_str()
                    .fixture()?;
                let choose = format!(
                    "mutation {{ setLobbySide(id: \"{id}\", playerNumber: {side}) {{ {roster} }} }}"
                );
                for cookie in [None, outsider_cookie.clone()] {
                    let (denied, _) = execute!(&choose, cookie);
                    assert!(denied["errors"].is_array(), "{denied}");
                }
                // Choosing before another player arrives leaves the opposite side open.
                let (chosen, _) = execute!(&choose, host.clone());
                assert!(chosen.get("errors").is_none(), "{chosen}");
                assert_eq!(
                    chosen["data"]["setLobbySide"]["players"][0]["playerNumber"],
                    side
                );
                assert_eq!(chosen["data"]["setLobbySide"]["players"][0]["isYou"], true);
                assert_eq!(chosen["data"]["setLobbySide"]["isHost"], true);
                let guest = if ai {
                    let (selected, _) = execute!(
                        format!(
                            "mutation {{ setLobbyController(id: \"{id}\", controller: {controller}) {{ {roster} }} }}"
                        ),
                        host.clone()
                    );
                    assert!(selected.get("errors").is_none(), "{selected}");
                    assert_eq!(
                        selected["data"]["setLobbyController"]["players"][1]["playerNumber"],
                        other_side
                    );
                    assert_eq!(
                        selected["data"]["setLobbyController"]["players"][1]["isYou"],
                        false
                    );
                    assert_eq!(
                        selected["data"]["setLobbyController"]["players"][1]["controller"],
                        controller
                    );
                    // AI removal and replacement must retain the host's chosen side.
                    let (removed, _) = execute!(
                        format!(
                            "mutation {{ setLobbyController(id: \"{id}\", controller: HUMAN) {{ {roster} }} }}"
                        ),
                        host.clone()
                    );
                    assert_eq!(
                        removed["data"]["setLobbyController"]["players"][0]["playerNumber"],
                        side
                    );
                    assert_eq!(
                        removed["data"]["setLobbyController"]["players"]
                            .as_array()
                            .fixture()?
                            .len(),
                        1
                    );
                    let (selected, _) = execute!(
                        format!(
                            "mutation {{ setLobbyController(id: \"{id}\", controller: {controller}) {{ id }} }}"
                        ),
                        host.clone()
                    );
                    assert!(selected.get("errors").is_none(), "{selected}");
                    None
                } else {
                    let (_, guest) = execute!(format!("{{ lobby(id: {id:?}) {{ id }} }}"), None);
                    let (joined, _) = execute!(
                        format!(
                            "mutation {{ joinLobby(id: \"{id}\", name: \"Guest\") {{ {roster} }} }}"
                        ),
                        guest.clone()
                    );
                    assert!(joined.get("errors").is_none(), "{joined}");
                    assert_eq!(
                        joined["data"]["joinLobby"]["players"][1]["playerNumber"],
                        other_side
                    );
                    assert_eq!(joined["data"]["joinLobby"]["players"][1]["isYou"], true);
                    // A guest can swap both occupied sides, without acquiring host rights.
                    let (swapped, _) = execute!(&choose, guest.clone());
                    assert!(swapped.get("errors").is_none(), "{swapped}");
                    assert_eq!(
                        swapped["data"]["setLobbySide"]["players"][0]["playerNumber"],
                        other_side
                    );
                    assert_eq!(
                        swapped["data"]["setLobbySide"]["players"][1]["playerNumber"],
                        side
                    );
                    assert_eq!(swapped["data"]["setLobbySide"]["isHost"], false);
                    let (rejoined, _) = execute!(
                        format!(
                            "mutation {{ joinLobby(id: \"{id}\", name: \"Guest\") {{ {roster} }} }}"
                        ),
                        guest.clone()
                    );
                    assert_eq!(
                        rejoined["data"]["joinLobby"]["players"][1]["playerNumber"],
                        side
                    );
                    for query in [
                        format!("mutation {{ startGame(id: \"{id}\") {{ id }} }}"),
                        format!(
                            "mutation {{ setLobbyMap(id: \"{id}\", mapType: \"{map_type}\") {{ id }} }}"
                        ),
                        format!(
                            "mutation {{ setLobbyController(id: \"{id}\", controller: {controller}) {{ id }} }}"
                        ),
                    ] {
                        let (denied, _) = execute!(&query, guest.clone());
                        assert!(denied["errors"].is_array(), "{denied}");
                    }
                    guest
                };
                // Restore the requested assignment, then repeat to check idempotence.
                for _ in 0..2 {
                    let (chosen, _) = execute!(&choose, host.clone());
                    assert_eq!(
                        chosen["data"]["setLobbySide"]["players"][0]["playerNumber"],
                        side
                    );
                    assert_eq!(
                        chosen["data"]["setLobbySide"]["players"][1]["playerNumber"],
                        other_side
                    );
                    if ai {
                        assert_eq!(
                            chosen["data"]["setLobbySide"]["players"][1]["controller"],
                            controller
                        );
                    }
                }
                let (started, _) = execute!(
                    format!("mutation {{ startGame(id: \"{id}\") {{ gameUrl }} }}"),
                    host.clone()
                );
                assert!(started.get("errors").is_none(), "{started}");
                let (late, _) = execute!(&choose, host.clone());
                assert!(late["errors"].is_array());
                let accepted_fields =
                    "acceptedUnitOrders { unitId kind path { x y } movementCost }";
                let game_query = format!(
                    "{{ game(id: \"{id}\") {{ turnNumber submitted opponentSubmitted {accepted_fields} {roster} visibleTiles {{ x y }} scenario {{ units {{ id playerNumber }} }} lastResolution {{ reports {{ playerNumber }} }} }} }}"
                );
                let expected = MapId::parse(map_type.into())?.scenario().fixture()?;
                let (game, _) = execute!(&game_query, host.clone());
                assert!(game.get("errors").is_none(), "{game}");
                assert_eq!(game["data"]["game"]["players"][0]["playerNumber"], side);
                assert_eq!(game["data"]["game"]["players"][0]["isYou"], true);
                let visible = visibility::visible_tiles(&expected, host_side);
                let expected_tiles: Vec<_> = visible
                    .iter()
                    .map(|position| json!({"x":position.x(),"y":position.y()}))
                    .collect();
                assert_eq!(game["data"]["game"]["visibleTiles"], json!(expected_tiles));
                let observed = visibility::observed_scenario(&expected, host_side, &visible);
                let expected_ids: Vec<_> =
                    observed.units.iter().map(|unit| json!(unit.id())).collect();
                let actual_ids: Vec<_> = game["data"]["game"]["scenario"]["units"]
                    .as_array()
                    .fixture()?
                    .iter()
                    .map(|unit| unit["id"].clone())
                    .collect();
                assert_eq!(actual_ids, expected_ids);
                let hold_orders = |player: PlayerNumber| -> TestResult<String> {
                    expected
                        .units
                        .iter()
                        .filter(|unit| unit.player_number() == player)
                        .map(|unit| {
                            let position = unit.board_position().fixture()?;
                            Ok(format!(
                                "{{ unitId: \"{}\", path: [{{x: {}, y: {}}}] }}",
                                unit.id(),
                                position.x(),
                                position.y()
                            ))
                        })
                        .collect::<TestResult<Vec<_>>>()
                        .map(|orders| orders.join(","))
                };
                let opponent_side = host_side.opponent();
                let submit = |orders: &str| {
                    format!(
                        "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: [{orders}]) {{ turnNumber submitted opponentSubmitted {accepted_fields} }} }}"
                    )
                };
                let (foreign, _) = execute!(submit(&hold_orders(opponent_side)?), host.clone());
                assert!(foreign["errors"].is_array());
                let (unchanged, _) = execute!(&game_query, host.clone());
                assert_eq!(unchanged["data"]["game"]["submitted"], false);
                assert_eq!(unchanged["data"]["game"]["opponentSubmitted"], false);
                assert!(unchanged["data"]["game"]["acceptedUnitOrders"].is_null());
                let (submitted, _) = execute!(submit(&hold_orders(host_side)?), host.clone());
                assert!(submitted.get("errors").is_none(), "{submitted}");
                if !ai {
                    assert_eq!(submitted["data"]["submitTurn"]["submitted"], true);
                    let accepted = &submitted["data"]["submitTurn"]["acceptedUnitOrders"];
                    let owner_orders: Vec<_> = expected
                        .units
                        .iter()
                        .filter(|unit| unit.player_number() == host_side)
                        .map(|unit| {
                            let position = unit.board_position().fixture()?;
                            Ok(json!({
                                "unitId": unit.id(),
                                "kind": "HOLD",
                                "path": [{ "x": position.x(), "y": position.y() }],
                                "movementCost": 0
                            }))
                        })
                        .collect::<TestResult<_>>()?;
                    assert_eq!(accepted, &json!(owner_orders));
                    let (owner_poll, _) = execute!(&game_query, host.clone());
                    assert_eq!(&owner_poll["data"]["game"]["acceptedUnitOrders"], accepted);
                    let (retry, _) = execute!(submit(""), host.clone());
                    assert_eq!(&retry["data"]["submitTurn"]["acceptedUnitOrders"], accepted);
                    let (outsider, _) = execute!(&game_query, outsider_cookie.clone());
                    assert!(outsider["errors"].is_array());
                    let (waiting, _) = execute!(&game_query, guest.clone());
                    assert_eq!(waiting["data"]["game"]["submitted"], false);
                    assert_eq!(waiting["data"]["game"]["opponentSubmitted"], true);
                    assert!(waiting["data"]["game"]["acceptedUnitOrders"].is_null());
                    let (resolved, _) =
                        execute!(submit(&hold_orders(opponent_side)?), guest.clone());
                    assert!(resolved.get("errors").is_none(), "{resolved}");
                    assert_eq!(resolved["data"]["submitTurn"]["turnNumber"], 2);
                } else {
                    assert_eq!(submitted["data"]["submitTurn"]["turnNumber"], 2);
                }
                let (reconnected, _) = execute!(&game_query, host.clone());
                assert_eq!(reconnected["data"]["game"]["turnNumber"], 2);
                assert_eq!(reconnected["data"]["game"]["submitted"], false);
                assert!(reconnected["data"]["game"]["acceptedUnitOrders"].is_null());
                assert_eq!(
                    reconnected["data"]["game"]["players"][0]["playerNumber"],
                    side
                );
                let reports = reconnected["data"]["game"]["lastResolution"]["reports"]
                    .as_array()
                    .fixture()?;
                assert_eq!(reports.len(), 1);
                assert_eq!(reports[0]["playerNumber"], side);
            }
        }
        Ok(())
    }

    #[actix_web::test]
    async fn development_game_is_opt_in_and_does_not_replace_identity() -> TestResult<()> {
        let maps = map_id::options().fixture()?;
        let scenario = maps.first().fixture()?.scenario().fixture()?;
        let visible = visibility::visible_tiles(&scenario, PlayerNumber::Player1);
        let expected = visibility::observed_scenario(&scenario, PlayerNumber::Player1, &visible);
        let expected_units: Vec<_> = expected.units.iter().map(|unit| unit.id()).collect();
        let query = "{ game(id: \"00000000000000000000000000000000\") { id name isHost players { playerNumber isYou } movementRules { kind budget terrainCosts { terrain cost } } visibleTiles { x y } scenario { units { id playerNumber } buildings { position { x y } } } } }";
        for development in [false, true] {
            let seed = crate::seed::Seed::new([7; 32]);
            let store = if development {
                Store::development(seed).fixture()?
            } else {
                Store::new(seed)
            };
            let app = test::init_service(
                App::new()
                    .app_data(web::Data::new(store))
                    .app_data(web::Data::new(endpoint(Environment::Development)))
                    .route("/graphql", web::post().to(handle)),
            )
            .await;
            for identity in [
                None,
                Some(SessionToken::from_token("existing-player".into())),
            ] {
                let mut request = test::TestRequest::post()
                    .uri("/graphql")
                    .set_json(json!({ "query": query }));
                if let Some(identity) = identity {
                    request = request.cookie(identity.cookie(Environment::Development));
                }
                let response = test::call_service(&app, request.to_request()).await;
                assert!(response.response().cookies().next().is_none());
                let body: Value = test::read_body_json(response).await;
                if development {
                    assert!(body["errors"].is_null(), "{body}");
                    let game = &body["data"]["game"];
                    assert_eq!(game["movementRules"].as_array().fixture()?.len(), 4);
                    assert_eq!(game["movementRules"][0]["budget"], 4);
                    assert_eq!(game["name"], "Test game");
                    assert_eq!(game["players"][0]["playerNumber"], "PLAYER1");
                    assert_eq!(game["players"][0]["isYou"], true);
                    assert_eq!(game["players"][1]["playerNumber"], "PLAYER2");
                    assert_eq!(game["players"][1]["isYou"], false);
                    let unit_ids: Vec<_> = game["scenario"]["units"]
                        .as_array()
                        .fixture()?
                        .iter()
                        .map(|unit| unit["id"].as_str().fixture())
                        .collect::<TestResult<_>>()?;
                    assert_eq!(unit_ids, expected_units);
                    assert!(!game["visibleTiles"].as_array().fixture()?.is_empty());
                    assert_eq!(
                        game["scenario"]["buildings"].as_array().fixture()?.len(),
                        expected.buildings.len()
                    );
                } else {
                    assert!(body["errors"].is_array());
                }
            }
        }

        Ok(())
    }

    #[actix_web::test]
    async fn lifecycle_and_authorization_over_graphql() -> TestResult<()> {
        let app = test::init_service(
            App::new()
                .app_data(web::Data::new(Store::new(crate::seed::Seed::new([7; 32]))))
                .app_data(web::Data::new(endpoint(Environment::Development)))
                .route("/graphql", web::post().to(handle)),
        )
        .await;
        macro_rules! execute {
            ($query:expr, $cookie:expr) => {{
                let mut request = test::TestRequest::post().uri("/graphql")
                    .set_json(json!({ "query": $query }));
                if let Some(cookie) = $cookie { request = request.cookie(cookie); }
                let response = test::call_service(&app, request.to_request()).await;
                assert_eq!(response.status(), StatusCode::OK);
                assert_eq!(response.headers().get("Cache-Control").fixture()?, "no-store");
                let cookie = response.response().cookies().next().map(|cookie| cookie.into_owned());
                let body: Value = test::read_body_json(response).await;
                (body, cookie)
            }};
        }
        let entry_selection = "{ snapshot { id } messages { text } }";
        let missing_id = "ffffffffffffffffffffffffffffffff";
        let (missing, cookie) = execute!(
            format!("{{ gameEntry(id: {missing_id:?}) {entry_selection} }}"),
            None
        );
        assert_eq!(missing, json!({ "data": { "gameEntry": null } }));
        assert!(cookie.is_none());

        for query in [
            format!("{{ game(id: {missing_id:?}) {{ turnNumber }} }}"),
            format!("{{ chat(id: {missing_id:?}) {{ text }} }}"),
            format!("mutation {{ resignGame(id: {missing_id:?}) {{ id }} }}"),
        ] {
            let (gone, _) = execute!(query, None);
            assert_eq!(gone["errors"][0]["extensions"]["code"], "SESSION_NOT_FOUND");
        }

        let (invalid, cookie) = execute!(
            format!(
                "mutation {{ createLobby(name: \"   \", lobbyName: \" Friday Night \" ) {{ {FIELDS} }} }}"
            ),
            None
        );
        assert!(
            invalid["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("40")
        );
        assert!(cookie.is_none());
        for lobby_name in ["   ".to_owned(), "x".repeat(41)] {
            let (invalid, cookie) = execute!(
                format!(
                    "mutation {{ createLobby(name: \"Chad\", lobbyName: \"{lobby_name}\") {{ {FIELDS} }} }}"
                ),
                None
            );
            assert!(
                invalid["errors"][0]["message"]
                    .as_str()
                    .fixture()?
                    .contains("lobby name")
            );
            assert!(cookie.is_none());
        }
        let (created, host) = execute!(
            format!(
                "mutation {{ createLobby(name: \" Chad \", lobbyName: \" Friday Night \" ) {{ {FIELDS} }} }}"
            ),
            None
        );
        let host = host.fixture()?;
        assert_eq!(host.http_only(), Some(true));
        assert_eq!(created["data"]["createLobby"]["players"][0]["name"], "Chad");
        assert_eq!(created["data"]["createLobby"]["isHost"], true);
        assert_eq!(created["data"]["createLobby"]["name"], "Friday Night");
        assert!(created["data"]["createLobby"]["gameUrl"].is_null());
        let id = created["data"]["createLobby"]["id"].as_str().fixture()?;
        let (visitor, guest) = execute!(
            format!("{{ lobby(id: \"{id}\") {{ {FIELDS} }} health }}"),
            None
        );
        let guest = guest.fixture()?;
        assert_eq!(visitor["data"]["lobby"]["name"], "Friday Night");
        assert_eq!(visitor["data"]["lobby"]["isMember"], false);
        assert_eq!(visitor["data"]["health"], true);
        let (early, _) = execute!(
            format!("{{ gameEntry(id: {id:?}) {entry_selection} }}"),
            Some(host.clone())
        );
        assert!(
            early["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("not started")
        );
        let (solo, _) = execute!(
            format!("mutation {{ startGame(id: \"{id}\") {{ id }} }}"),
            Some(host.clone())
        );
        assert!(
            solo["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("requires 2 players")
        );
        let (duplicate, _) = execute!(
            format!("mutation {{ joinLobby(id: \"{id}\", name: \"chad\") {{ {FIELDS} }} }}"),
            Some(guest.clone())
        );
        assert!(duplicate["errors"].is_array());
        let join =
            format!("mutation {{ joinLobby(id: \"{id}\", name: \"Walter\") {{ {FIELDS} }} }}");
        let (joined, _) = execute!(&join, Some(guest.clone()));
        assert_eq!(
            joined["data"]["joinLobby"]["players"]
                .as_array()
                .fixture()?
                .len(),
            2
        );
        assert_eq!(joined["data"]["joinLobby"]["isHost"], false);
        // Retry with only the cookie from the page load, as if the join response was lost.
        let (rejoined, _) = execute!(&join, Some(guest.clone()));
        assert_eq!(rejoined["data"]["joinLobby"]["isMember"], true);
        assert_eq!(
            rejoined["data"]["joinLobby"]["players"]
                .as_array()
                .fixture()?
                .len(),
            2
        );
        let (_, third) = execute!(format!("{{ lobby(id: {id:?}) {{ id }} }}"), None);
        let (full, cookie) = execute!(
            format!("mutation {{ joinLobby(id: \"{id}\", name: \"Third\") {{ id }} }}"),
            third.clone()
        );
        assert!(
            full["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("full")
        );
        assert!(cookie.is_none());
        let maps = map_id::options().fixture()?;
        let map = maps.first().fixture()?;
        let map_type = map.as_str();
        assert_eq!(created["data"]["createLobby"]["mapType"], map_type);
        let set_map = format!(
            "mutation {{ setLobbyMap(id: \"{id}\", mapType: \"{map_type}\") {{ {FIELDS} }} }}"
        );
        for identity in [None, Some(guest.clone())] {
            let (denied, _) = execute!(&set_map, identity);
            assert!(
                denied["errors"][0]["message"]
                    .as_str()
                    .fixture()?
                    .contains("Only the host")
            );
        }
        let (configured, _) = execute!(&set_map, Some(host.clone()));
        assert_eq!(configured["data"]["setLobbyMap"]["mapType"], map_type);
        let (observed, _) = execute!(
            format!("{{ lobby(id: \"{id}\") {{ mapType }} }}"),
            Some(guest.clone())
        );
        assert_eq!(observed["data"]["lobby"]["mapType"], map_type);
        let (invalid_map, _) = execute!(
            format!("mutation {{ setLobbyMap(id: \"{id}\", mapType: \"unknown\") {{ id }} }}"),
            Some(host.clone())
        );
        assert!(invalid_map["errors"].is_array());
        let (unchanged, _) = execute!(
            format!("{{ lobby(id: \"{id}\") {{ mapType }} }}"),
            Some(host.clone())
        );
        assert_eq!(unchanged["data"]["lobby"]["mapType"], map_type);
        let (missing_map, _) = execute!(
            format!(
                "mutation {{ setLobbyMap(id: \"missing\", mapType: \"{map_type}\") {{ id }} }}"
            ),
            Some(host.clone())
        );
        assert!(missing_map["errors"].is_array());
        let start = format!("mutation {{ startGame(id: \"{id}\") {{ {FIELDS} }} }}");
        for identity in [None, Some(guest.clone())] {
            let (denied, _) = execute!(&start, identity);
            assert!(denied["errors"].is_array());
        }
        for _ in 0..2 {
            let (started, _) = execute!(&start, Some(host.clone()));
            assert_eq!(
                started["data"]["startGame"]["gameUrl"],
                format!("/game/{id}")
            );
        }
        let (locked, _) = execute!(&set_map, Some(host.clone()));
        assert!(
            locked["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("already started")
        );
        let (polled, _) = execute!(
            format!("{{ lobby(id: \"{id}\") {{ {FIELDS} }} }}"),
            Some(host.clone())
        );
        assert_eq!(polled["data"]["lobby"]["gameUrl"], format!("/game/{id}"));
        let (late, _) = execute!(&join, third);
        assert!(
            late["errors"][0]["message"]
                .as_str()
                .fixture()?
                .contains("already started")
        );
        let game = format!(
            "{{ game(id: \"{id}\") {{ {FIELDS} visibleTiles {{ x y }} players {{ playerNumber isYou }} scenario {{ map {{ width height baseTile theme features {{ position {{ x y }} terrain }} }} buildings {{ position {{ x y }} }} units {{ id playerNumber kind location {{ __typename ... on OnMap {{ position {{ x y }} }} ... on Aboard {{ carrierId }} }} }} }} }} }}"
        );
        let (member, _) = execute!(&game, Some(guest.clone()));
        assert_eq!(member["data"]["game"]["name"], "Friday Night");
        assert_eq!(member["data"]["game"]["mapType"], map_type);
        assert_eq!(member["data"]["game"]["isMember"], true);
        let scenario = &member["data"]["game"]["scenario"];
        let definition = map.definition().fixture()?;
        let expected = definition.scenario().fixture()?;
        let expected_theme = match definition.theme {
            MapTheme::GreenForest => "GREEN_FOREST",
            MapTheme::Desert => "DESERT",
            MapTheme::Snow => "SNOW",
        };
        assert_eq!(scenario["map"]["width"], definition.width);
        assert_eq!(scenario["map"]["height"], definition.height);
        assert_eq!(scenario["map"]["baseTile"], "PLAIN");
        assert_eq!(scenario["map"]["theme"], expected_theme);
        assert_eq!(
            scenario["map"]["features"].as_array().fixture()?.len(),
            definition.features.len()
        );
        assert_eq!(
            scenario["buildings"].as_array().fixture()?.len(),
            definition.buildings.len()
        );
        assert!(scenario["units"].as_array().fixture()?.iter().all(|unit| {
            unit["location"]["__typename"] == "OnMap"
                && unit["location"]["position"]["x"].is_number()
                && unit["location"].get("carrierId").is_none()
        }));
        assert_eq!(
            member["data"]["game"]["players"][0]["playerNumber"],
            "PLAYER1"
        );
        assert_eq!(
            member["data"]["game"]["players"][1]["playerNumber"],
            "PLAYER2"
        );
        assert_eq!(member["data"]["game"]["players"][1]["isYou"], true);
        let (host_view, _) = execute!(&game, Some(host.clone()));
        let host_scenario = &host_view["data"]["game"]["scenario"];
        assert_eq!(host_scenario["map"], scenario["map"]);
        for (response, player) in [
            (&member, PlayerNumber::Player2),
            (&host_view, PlayerNumber::Player1),
        ] {
            let visible = visibility::visible_tiles(&expected, player);
            let observed = visibility::observed_scenario(&expected, player, &visible);
            let unit_ids: Vec<_> = response["data"]["game"]["scenario"]["units"]
                .as_array()
                .fixture()?
                .iter()
                .map(|unit| unit["id"].as_str().fixture())
                .collect::<TestResult<_>>()?;
            let expected_ids: Vec<_> = observed.units.iter().map(|unit| unit.id()).collect();
            assert_eq!(unit_ids, expected_ids);
            let visible_tiles: Vec<_> = response["data"]["game"]["visibleTiles"]
                .as_array()
                .fixture()?
                .iter()
                .map(|position| json!({"x":position["x"],"y":position["y"]}))
                .collect();
            let expected_tiles: Vec<_> = visible
                .iter()
                .map(|position| json!({"x":position.x(),"y":position.y()}))
                .collect();
            assert_eq!(visible_tiles, expected_tiles);
        }
        assert_eq!(host_view["data"]["game"]["players"][0]["isYou"], true);
        let (outsider, _) = execute!(&game, None);
        assert!(outsider["errors"].is_array());
        let (reconnected, _) = execute!(&join, Some(guest.clone()));
        assert_eq!(
            reconnected["data"]["joinLobby"]["gameUrl"],
            format!("/game/{id}")
        );
        let (missing, _) = execute!("{ lobby(id: \"missing\") { id } }", None);
        assert!(missing["errors"].is_array());
        let (unknown, cookie) = execute!(
            "mutation { createLobby(name: \"Other\", lobbyName: \" Friday Night \" ) { unknownField } }",
            None
        );
        assert!(unknown["errors"].is_array());
        assert!(cookie.is_none());
        let (multiple, cookie) = execute!(
            "mutation { a: createLobby(name: \"One\", lobbyName: \" Friday Night \" ) { id isHost } b: createLobby(name: \"Two\", lobbyName: \" Friday Night \" ) { id isHost } }",
            None
        );
        let cookie = cookie.fixture()?;
        for alias in ["a", "b"] {
            let id = multiple["data"][alias]["id"].as_str().fixture()?;
            let (owner, _) = execute!(
                format!("{{ lobby(id: \"{id}\") {{ isHost }} }}"),
                Some(cookie.clone())
            );
            assert_eq!(owner["data"]["lobby"]["isHost"], true);
        }
        let submit = |player_number: &str| -> TestResult<String> {
            let own_scenario = if player_number == "PLAYER1" {
                host_scenario
            } else {
                scenario
            };
            let orders = own_scenario["units"]
                .as_array()
                .fixture()?
                .iter()
                .filter(|unit| unit["playerNumber"] == player_number)
                .map(|unit| {
                    Ok(format!(
                        "{{unitId: \"{}\", path: [{{x: {}, y: {}}}]}}",
                        unit["id"].as_str().fixture()?,
                        unit["location"]["position"]["x"],
                        unit["location"]["position"]["y"]
                    ))
                })
                .collect::<TestResult<Vec<_>>>()?
                .join(",");
            Ok(format!(
                "mutation {{ submitTurn(id: \"{id}\", turnNumber: 1, orders: [{orders}]) {{ turnNumber submitted opponentSubmitted lastResolution {{ turnNumber reports {{ playerNumber unitsLost enemyUnitsDestroyed damageInflicted suppliesConsumed }} events {{ kind unitId }} frames {{ units {{ id playerNumber }} visibleTiles {{ x y }} }} }} }} }}"
            ))
        };
        for identity in [None, Some(cookie.clone())] {
            let (denied, _) = execute!(submit("PLAYER1")?, identity);
            assert!(denied["errors"].is_array());
        }
        let (foreign, _) = execute!(submit("PLAYER2")?, Some(host.clone()));
        assert!(foreign["errors"].is_array());
        let (submitted, _) = execute!(submit("PLAYER1")?, Some(host.clone()));
        assert_eq!(submitted["data"]["submitTurn"]["turnNumber"], 1);
        assert_eq!(submitted["data"]["submitTurn"]["submitted"], true);
        let turn_query =
            format!("{{ game(id: \"{id}\") {{ turnNumber submitted opponentSubmitted }} }}");
        let (waiting, _) = execute!(&turn_query, Some(guest.clone()));
        assert_eq!(waiting["data"]["game"]["opponentSubmitted"], true);
        assert_eq!(waiting["data"]["game"]["submitted"], false);
        let (retry, _) = execute!(submit("PLAYER1")?, Some(host.clone()));
        assert_eq!(retry["data"]["submitTurn"]["turnNumber"], 1);
        let (resolved, _) = execute!(submit("PLAYER2")?, Some(guest));
        assert_eq!(resolved["data"]["submitTurn"]["turnNumber"], 2);
        assert_eq!(resolved["data"]["submitTurn"]["submitted"], false);
        let reports = resolved["data"]["submitTurn"]["lastResolution"]["reports"]
            .as_array()
            .fixture()?;
        assert_eq!(reports.len(), 1);
        let report = reports.first().fixture()?;
        assert_eq!(report["playerNumber"], "PLAYER2");
        assert_eq!(report["unitsLost"], 0);
        assert_eq!(report["enemyUnitsDestroyed"], 0);
        assert_eq!(report["damageInflicted"], 0);
        let own_units: Vec<_> = expected
            .units
            .iter()
            .filter(|unit| unit.player_number() == PlayerNumber::Player2)
            .collect();
        let upkeep: i32 = own_units
            .iter()
            .map(|unit| unit.supplies().upkeep_per_turn())
            .sum();
        assert_eq!(report["suppliesConsumed"], upkeep);
        let frames = resolved["data"]["submitTurn"]["lastResolution"]["frames"]
            .as_array()
            .fixture()?;
        assert_eq!(frames.len(), 2);
        assert!(!frames[0]["visibleTiles"].as_array().fixture()?.is_empty());
        let initial_units = scenario["units"].as_array().fixture()?;
        let frame_units = frames.first().fixture()?["units"].as_array().fixture()?;
        let unit_ids = |units: &[Value]| -> Vec<Value> {
            units.iter().map(|unit| unit["id"].clone()).collect()
        };
        assert_eq!(unit_ids(frame_units), unit_ids(initial_units));

        let events = resolved["data"]["submitTurn"]["lastResolution"]["events"]
            .as_array()
            .fixture()?;
        for unit in own_units {
            assert_eq!(
                events
                    .iter()
                    .filter(|event| event["unitId"] == unit.id())
                    .count(),
                1
            );
        }
        assert!(events.iter().all(|event| {
            initial_units
                .iter()
                .any(|unit| unit["id"] == event["unitId"])
        }));
        let (stale, _) = execute!(submit("PLAYER1")?, Some(host));
        assert!(stale["errors"].is_array());
        let old = test::TestRequest::get().uri("/api/health").to_request();
        assert_eq!(
            test::call_service(&app, old).await.status(),
            StatusCode::NOT_FOUND
        );

        Ok(())
    }
}
