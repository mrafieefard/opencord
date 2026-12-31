//! Command-line interface.

use std::path::PathBuf;

use anyhow::Context as _;
use clap::{Parser, Subcommand};
use opencord_common::address::{Fingerprint, InviteLink, ServerAddress};

use crate::bootstrap::{self, BootstrapError};
use crate::config::Config;
use crate::db::meta::ServerMeta;
use crate::db::{self, invites};
use crate::state::now_ms;
use crate::tls;
use tracing_subscriber::EnvFilter;

#[derive(Debug, Parser)]
#[command(
    name = "opencord-server",
    version,
    about = "Self-hostable Opencord community server"
)]
pub struct Cli {
    /// Config file. Optional: without it the server starts on its defaults.
    #[arg(short, long, env = "OPENCORD_CONFIG", default_value = "opencord.toml")]
    pub config: PathBuf,
    #[command(subcommand)]
    pub command: Option<Command>,
}

#[derive(Debug, Subcommand, PartialEq, Eq)]
pub enum Command {
    /// Run the server. This is the default.
    Run,
    /// Print the fingerprint of the server's TLS certificate.
    Fingerprint,
    /// Manage invites.
    Invite {
        #[command(subcommand)]
        action: InviteCommand,
    },
    /// Issue a new owner claim token. Whoever uses it becomes the owner,
    /// replacing the current one.
    ResetClaimToken,
}

#[derive(Debug, Subcommand, PartialEq, Eq)]
pub enum InviteCommand {
    /// Create an invite and print its link.
    Create {
        /// How many people can join with it. Unlimited if omitted.
        #[arg(long)]
        max_uses: Option<u32>,
        /// Seconds until it expires. Never expires if omitted.
        #[arg(long, value_name = "SECONDS")]
        expires_in: Option<u32>,
    },
}

pub fn fingerprint(config: &Config) -> anyhow::Result<Fingerprint> {
    let tls = tls::load_or_generate(
        &config.tls,
        &config.server.data_dir.join("tls"),
        std::slice::from_ref(&config.server.public_host),
    )?;
    Ok(tls.fingerprint)
}

pub async fn create_invite(
    config: &Config,
    max_uses: Option<u32>,
    expires_in: Option<u32>,
) -> anyhow::Result<InviteLink> {
    let pool = open_database(config).await?;
    let mut conn = pool.acquire().await?;
    ServerMeta::load(&mut conn)
        .await?
        .ok_or(BootstrapError::NotInitialized)?;
    let invite = invites::create(&mut conn, None, max_uses, expires_in, None, now_ms()).await?;
    Ok(InviteLink {
        address: ServerAddress {
            host: config.server.public_host.to_ascii_lowercase(),
            port: config.public_port(),
        },
        code: invite.code,
        fingerprint: Some(fingerprint(config)?),
    })
}

pub async fn reset_claim_token(config: &Config) -> anyhow::Result<String> {
    let pool = open_database(config).await?;
    Ok(bootstrap::reset_claim_token(&pool).await?)
}

/// Changes the log filter of the running server.
pub struct LogControl {
    reload: Box<dyn Fn(EnvFilter) -> Result<(), tracing_subscriber::reload::Error> + Send + Sync>,
}

impl std::fmt::Debug for LogControl {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("LogControl")
    }
}

impl LogControl {
    /// A subscriber that writes to `writer`, and what changes its filter.
    /// A filter that doesn't parse is `info`.
    pub fn build<W>(
        filter: &str,
        ansi: bool,
        writer: W,
    ) -> (impl tracing::Subscriber + Send + Sync + 'static, Self)
    where
        W: for<'a> tracing_subscriber::fmt::MakeWriter<'a> + Send + Sync + 'static,
    {
        let filter = EnvFilter::try_new(filter).unwrap_or_else(|_| EnvFilter::new("info"));
        let builder = tracing_subscriber::fmt()
            .with_env_filter(filter)
            .with_ansi(ansi)
            .with_writer(writer)
            .with_filter_reloading();
        let handle = builder.reload_handle();
        let control = Self {
            reload: Box::new(move |filter| handle.reload(filter)),
        };
        (builder.finish(), control)
    }

    /// Uses `filter` from now on. A filter that doesn't parse changes nothing.
    pub fn set(&self, filter: &str) -> anyhow::Result<()> {
        let filter = EnvFilter::try_new(filter).context("is not a log filter")?;
        (self.reload)(filter).context("could not change the log filter")
    }
}

/// Logs to stderr with a tracing filter such as "info".
pub fn init_tracing(filter: &str) -> LogControl {
    // Colours only on a terminal: not in `docker compose logs` or journald.
    let ansi = std::io::IsTerminal::is_terminal(&std::io::stdout());
    let (subscriber, control) = LogControl::build(filter, ansi, std::io::stdout);
    // Already set, as in a test: that one stays.
    let _ = tracing_subscriber::util::SubscriberInitExt::try_init(subscriber);
    control
}

/// Waits for Ctrl-C, or SIGTERM on Unix.
pub async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        match tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            Ok(mut signal) => {
                signal.recv().await;
            }
            Err(_) => std::future::pending::<()>().await,
        }
    };
    #[cfg(not(unix))]
    let terminate = std::future::pending::<()>();
    tokio::select! {
        () = ctrl_c => {}
        () = terminate => {}
    }
}

async fn open_database(config: &Config) -> anyhow::Result<sqlx::SqlitePool> {
    let data_dir = &config.server.data_dir;
    std::fs::create_dir_all(data_dir)
        .with_context(|| format!("could not create {}", data_dir.display()))?;
    db::connect(&data_dir.join(db::DATABASE_FILE))
        .await
        .context("could not open the database")
}

#[cfg(test)]
mod tests {
    use opencord_common::snowflake::SnowflakeGenerator;

    use super::*;

    fn config(dir: &tempfile::TempDir) -> Config {
        let mut config = Config::default();
        config.server.data_dir = dir.path().to_owned();
        config.server.public_host = "Chat.Example.com".to_owned();
        config
    }

    /// Lines written, shared with the subscriber under test.
    #[derive(Clone, Default)]
    struct Lines(std::sync::Arc<std::sync::Mutex<Vec<u8>>>);

    impl std::io::Write for Lines {
        fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
            self.0.lock().unwrap().extend_from_slice(bytes);
            Ok(bytes.len())
        }

        fn flush(&mut self) -> std::io::Result<()> {
            Ok(())
        }
    }

    impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Lines {
        type Writer = Lines;

        fn make_writer(&'a self) -> Lines {
            self.clone()
        }
    }

    #[test]
    fn the_log_filter_changes_at_once() {
        // Change that must fail it: `LogControl::set` doing nothing.
        let lines = Lines::default();
        let (subscriber, control) = LogControl::build("info", false, lines.clone());
        tracing::subscriber::with_default(subscriber, || {
            tracing::debug!("before the change");
            control.set("debug").unwrap();
            tracing::debug!("after the change");
            assert!(control.set("a=b=c").is_err(), "a bad filter is refused");
            tracing::debug!("after a refused change");
        });
        let text = String::from_utf8(lines.0.lock().unwrap().clone()).unwrap();
        assert!(!text.contains("before the change"), "{text}");
        assert!(text.contains("after the change"), "{text}");
        assert!(text.contains("after a refused change"), "{text}");
    }

    #[test]
    fn parses_subcommands() {
        let cli = Cli::try_parse_from([
            "opencord-server",
            "--config",
            "/etc/opencord.toml",
            "invite",
            "create",
            "--max-uses",
            "3",
        ])
        .unwrap();

        assert_eq!(cli.config, PathBuf::from("/etc/opencord.toml"));
        assert_eq!(
            cli.command,
            Some(Command::Invite {
                action: InviteCommand::Create {
                    max_uses: Some(3),
                    expires_in: None
                }
            })
        );
        assert_eq!(
            Cli::try_parse_from(["opencord-server"]).unwrap().command,
            None
        );
    }

    #[tokio::test]
    async fn creates_an_invite_link_for_the_public_address() {
        let dir = tempfile::tempdir().unwrap();
        let config = config(&dir);
        let pool = open_database(&config).await.unwrap();
        bootstrap::initialize(&pool, "Test", &SnowflakeGenerator::new(0).unwrap(), 0)
            .await
            .unwrap();

        let link = create_invite(&config, Some(2), None).await.unwrap();

        assert_eq!(link.address.host, "chat.example.com");
        assert_eq!(link.address.port, 7710);
        assert_eq!(link.fingerprint, Some(fingerprint(&config).unwrap()));
        let stored = invites::find(&mut pool.acquire().await.unwrap(), &link.code)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(stored.max_uses, Some(2));
    }

    #[tokio::test]
    async fn commands_need_a_started_server() {
        let dir = tempfile::tempdir().unwrap();

        assert!(create_invite(&config(&dir), None, None).await.is_err());
        assert!(reset_claim_token(&config(&dir)).await.is_err());
    }
}
