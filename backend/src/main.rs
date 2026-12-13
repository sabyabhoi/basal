use std::net::SocketAddr;

use anyhow::Context;
use backend::{
    app::build_app,
    cli::{Cli, Command},
    config::Config,
    db, session,
    state::AppState,
};
use clap::Parser;
use tokio::net::TcpListener;
use tracing_subscriber::EnvFilter;

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    let cli = Cli::parse();
    tracing_subscriber::fmt()
        .with_env_filter(
            EnvFilter::try_from_default_env().unwrap_or_else(|_| "info,tower_http=debug".into()),
        )
        .init();

    let config = Config::from_env().context("loading config")?;
    match cli.command.unwrap_or(Command::Serve) {
        Command::Serve => serve(config).await,
        account_command => {
            println!(
                "{}",
                backend::cli::run_admin(account_command, &config).await?
            );
            Ok(())
        }
    }
}

async fn serve(config: Config) -> anyhow::Result<()> {
    let db = db::open(&config.database_path)
        .await
        .context("opening database")?;
    let listener = TcpListener::bind(config.addr)
        .await
        .with_context(|| format!("binding {}", config.addr))?;
    tracing::info!(
        addr = %config.addr,
        cookie_secure = config.cookie_secure,
        google = config.google.is_some(),
        "listening"
    );

    session::spawn_purge_task(db.clone());
    let interval = config.sync_interval;
    let state = AppState::new(db, config);
    match &state.google {
        Some(engine) => engine.clone().spawn_scheduler(interval),
        None => tracing::warn!("google health is not configured; sync is off"),
    }
    let app = build_app(state);
    // Connect info gives login rate limiting the TCP peer when there is no X-Forwarded-For.
    axum::serve(
        listener,
        app.into_make_service_with_connect_info::<SocketAddr>(),
    )
    .with_graceful_shutdown(shutdown_signal())
    .await
    .context("serving")
}

async fn shutdown_signal() {
    use tokio::signal::unix::{SignalKind, signal};

    let mut term = signal(SignalKind::terminate()).expect("installing SIGTERM handler");
    tokio::select! {
        _ = tokio::signal::ctrl_c() => {}
        _ = term.recv() => {}
    }
    tracing::info!("shutting down");
}
