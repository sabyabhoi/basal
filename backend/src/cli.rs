//! Command line: run the server, or manage the single user's account on the box.
//!
//! The password is never an argument (it would show up in `ps` and shell history): it comes
//! from the terminal prompt, or from one line of stdin with `--password-stdin`.

use std::io::{self, BufRead};

use anyhow::{Context, bail};
use clap::{Parser, Subcommand};
use deadpool_sqlite::Pool;

use crate::{
    config::Config,
    db, password,
    users::{self, UserError},
};

#[derive(Parser)]
#[command(version, about)]
pub struct Cli {
    /// Defaults to `serve`.
    #[command(subcommand)]
    pub command: Option<Command>,
}

#[derive(Subcommand)]
pub enum Command {
    /// Run the HTTP server (the default)
    Serve,
    /// Create a user; fails if the email is already taken
    CreateUser {
        email: String,
        /// Read the password from one line of stdin instead of prompting
        #[arg(long)]
        password_stdin: bool,
    },
    /// Change a user's password and log them out everywhere
    SetPassword {
        email: String,
        /// Read the password from one line of stdin instead of prompting
        #[arg(long)]
        password_stdin: bool,
    },
}

/// Runs `create-user` or `set-password` against the configured database, migrating it first.
/// Returns the line to print on success. `Serve` is handled by `main`, not here.
pub async fn run_admin(command: Command, config: &Config) -> anyhow::Result<String> {
    let pool = db::open(&config.database_path)
        .await
        .context("opening database")?;
    match command {
        Command::Serve => bail!("serve is not an account command"),
        Command::CreateUser {
            email,
            password_stdin,
        } => create_user(&pool, &email, || read_new_password(password_stdin)).await,
        Command::SetPassword {
            email,
            password_stdin,
        } => set_password(&pool, &email, || read_new_password(password_stdin)).await,
    }
}

/// `read_password` runs only after the email checks out, so a typo fails before the prompt.
pub async fn create_user(
    pool: &Pool,
    email: &str,
    read_password: impl FnOnce() -> anyhow::Result<String>,
) -> anyhow::Result<String> {
    if users::exists(pool, email).await? {
        // Same wording as the insert-time error, which still guards the race.
        bail!(UserError::EmailTaken(users::normalize_email(email)?));
    }
    let password = read_password()?;
    let user = users::create(pool, email, &password).await?;
    Ok(format!("created user {} (id {})", user.email, user.id))
}

/// Deletes every session of the user, so they must log in again with the new password.
pub async fn set_password(
    pool: &Pool,
    email: &str,
    read_password: impl FnOnce() -> anyhow::Result<String>,
) -> anyhow::Result<String> {
    if !users::exists(pool, email).await? {
        bail!(UserError::NotFound(users::normalize_email(email)?));
    }
    let password = read_password()?;
    let revoked = users::set_password(pool, email, &password).await?;
    Ok(format!(
        "password updated for {}; {revoked} session(s) logged out",
        users::normalize_email(email)?
    ))
}

fn read_new_password(from_stdin: bool) -> anyhow::Result<String> {
    if from_stdin {
        return read_password_line(io::stdin().lock());
    }
    let prompt = |text: &str| {
        rpassword::prompt_password(text)
            .context("reading password from the terminal (no terminal? use --password-stdin)")
    };
    let password = prompt("New password: ")?;
    // Fail on a policy violation now, before asking the user to type it again.
    password::validate(&password)?;
    if prompt("Confirm password: ")? != password {
        bail!("passwords do not match");
    }
    Ok(password)
}

/// One line, without its line ending. Spaces are part of the password, so nothing else is
/// trimmed. An empty stream is an error rather than an empty password.
fn read_password_line(mut reader: impl BufRead) -> anyhow::Result<String> {
    let mut line = String::new();
    if reader
        .read_line(&mut line)
        .context("reading password from stdin")?
        == 0
    {
        bail!("no password on stdin");
    }
    let line = line.strip_suffix('\n').unwrap_or(&line);
    Ok(line.strip_suffix('\r').unwrap_or(line).to_owned())
}

#[cfg(test)]
mod tests {
    use std::io::Cursor;

    use clap::CommandFactory;

    use super::*;
    use crate::test_util::test_app;

    const PW: &str = "correct horse battery";

    fn pw(s: &'static str) -> impl FnOnce() -> anyhow::Result<String> {
        move || Ok(s.to_string())
    }

    /// Prompting for a password here would mean the pre-checks did not stop the command.
    fn no_prompt() -> anyhow::Result<String> {
        panic!("password prompt reached")
    }

    #[test]
    fn clap_definition_is_valid() {
        Cli::command().debug_assert();
    }

    #[test]
    fn parses_subcommands() {
        let cli = Cli::try_parse_from(["basal"]).unwrap();
        assert!(cli.command.is_none());
        let cli = Cli::try_parse_from(["basal", "serve"]).unwrap();
        assert!(matches!(cli.command, Some(Command::Serve)));
        let cli =
            Cli::try_parse_from(["basal", "create-user", "a@b.c", "--password-stdin"]).unwrap();
        assert!(matches!(
            cli.command,
            Some(Command::CreateUser { ref email, password_stdin: true }) if email == "a@b.c"
        ));
        let cli = Cli::try_parse_from(["basal", "set-password", "a@b.c"]).unwrap();
        assert!(matches!(
            cli.command,
            Some(Command::SetPassword {
                password_stdin: false,
                ..
            })
        ));
    }

    #[test]
    fn email_is_required_and_there_is_no_password_argument() {
        assert!(Cli::try_parse_from(["basal", "create-user"]).is_err());
        assert!(Cli::try_parse_from(["basal", "set-password"]).is_err());
        assert!(Cli::try_parse_from(["basal", "create-user", "a@b.c", "--password", "x"]).is_err());
    }

    #[test]
    fn password_line_keeps_inner_and_edge_spaces() {
        let read = |s: &str| read_password_line(Cursor::new(s.to_string())).unwrap();
        assert_eq!(read("hunter two three\n"), "hunter two three");
        assert_eq!(read("  padded  \r\n"), "  padded  ");
        assert_eq!(read("no newline"), "no newline");
        // Only the first line counts.
        assert_eq!(read("first\nsecond\n"), "first");
        assert_eq!(read("\n"), "");
    }

    #[test]
    fn empty_stdin_is_an_error() {
        let err = read_password_line(Cursor::new("")).unwrap_err();
        assert_eq!(err.to_string(), "no password on stdin");
    }

    #[tokio::test]
    async fn create_user_creates_and_normalizes() {
        let app = test_app().await;
        let msg = create_user(&app.state.db, " Me@Example.com ", pw(PW))
            .await
            .unwrap();
        assert_eq!(msg, "created user me@example.com (id 1)");
        // The new account can log in.
        assert_eq!(app.login("me@example.com", PW).await.status, 200);
    }

    #[tokio::test]
    async fn create_user_fails_clearly_for_an_existing_email_before_prompting() {
        let app = test_app().await;
        app.create_user("me@example.com", PW).await;
        let err = create_user(&app.state.db, "ME@example.com", no_prompt)
            .await
            .unwrap_err();
        assert_eq!(
            err.to_string(),
            "a user with email me@example.com already exists"
        );
    }

    #[tokio::test]
    async fn create_user_rejects_bad_email_before_prompting_and_bad_password_after() {
        let app = test_app().await;
        let err = create_user(&app.state.db, "nope", no_prompt)
            .await
            .unwrap_err();
        assert_eq!(err.to_string(), "email must contain exactly one '@'");

        let err = create_user(&app.state.db, "me@example.com", pw("short"))
            .await
            .unwrap_err();
        assert_eq!(err.to_string(), "password must be at least 12 characters");
        assert!(
            !users::exists(&app.state.db, "me@example.com")
                .await
                .unwrap()
        );
    }

    #[tokio::test]
    async fn set_password_fails_clearly_for_a_missing_user_before_prompting() {
        let app = test_app().await;
        let err = set_password(&app.state.db, "Ghost@example.com", no_prompt)
            .await
            .unwrap_err();
        assert_eq!(err.to_string(), "no user with email ghost@example.com");
    }

    #[tokio::test]
    async fn set_password_changes_the_password_and_logs_everyone_out() {
        let app = test_app().await;
        let cookie = app.logged_in("me@example.com", PW).await;
        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            200
        );

        let msg = set_password(&app.state.db, "me@example.com", pw("a brand new password"))
            .await
            .unwrap();
        assert_eq!(
            msg,
            "password updated for me@example.com; 1 session(s) logged out"
        );

        assert_eq!(
            app.get_with_cookie("/api/auth/me", &cookie).await.status,
            401
        );
        assert_eq!(app.login("me@example.com", PW).await.status, 401);
        assert_eq!(
            app.login("me@example.com", "a brand new password")
                .await
                .status,
            200
        );
    }

    #[tokio::test]
    async fn set_password_enforces_the_policy() {
        let app = test_app().await;
        app.create_user("me@example.com", PW).await;
        let too_long = || Ok("x".repeat(129));
        let err = set_password(&app.state.db, "me@example.com", too_long)
            .await
            .unwrap_err();
        assert_eq!(err.to_string(), "password must be at most 128 characters");
        assert_eq!(app.login("me@example.com", PW).await.status, 200);
    }
}
