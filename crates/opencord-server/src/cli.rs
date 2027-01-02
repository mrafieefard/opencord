//! Command-line interface.

use std::path::PathBuf;

use anyhow::Context as _;
use clap::{Parser, Subcommand};
use opencord_common::address::{Fingerprint, InviteLink, OwnerLink, ServerAddress};

use crate::bootstrap::{self, BootstrapError};
use crate::config::Config;
use crate::db::meta::ServerMeta;
use crate::db::{self, invites};
use crate::hosting::registry::{self, SETTINGS};
use crate::hosting::{Hosting, SAVED_PREFIX, Sources, import, resolve_offline, saved_offline};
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
    /// Print a new owner link. Whoever uses it becomes the owner,
    /// replacing the current one.
    ResetClaimToken,
    /// Show or change the server's settings. A change applies when the
    /// server starts again.
    Setting {
        #[command(subcommand)]
        action: SettingCommand,
    },
}

#[derive(Debug, Subcommand, PartialEq, Eq)]
pub enum SettingCommand {
    /// Print every setting, its value and where the value comes from.
    List,
    /// Save a value for a setting.
    Set { key: String, value: String },
    /// Go back to the setting's default.
    Reset { key: String },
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

/// A new claim token, as a link to the host and port saved in the app.
pub async fn reset_claim_token(sources: Sources) -> anyhow::Result<OwnerLink> {
    let config = &resolve_offline(sources).await?;
    let pool = open_database(config).await?;
    let claim_token = bootstrap::reset_claim_token(&pool).await?;
    Ok(OwnerLink {
        address: ServerAddress {
            host: config.server.public_host.to_ascii_lowercase(),
            port: config.public_port(),
        },
        claim_token,
        fingerprint: Some(fingerprint(config)?),
    })
}

/// What `setting set` and `setting reset` print.
pub const SAVED_MESSAGE: &str = "Saved. It applies when the server starts again.";

/// What `setting set` and `setting reset` print once the value is saved: the
/// saved line, and for a key with an environment variable this shell doesn't
/// set, a note. The command can't see the running server's environment, which
/// may set it, as the systemd unit and the compose file do.
pub fn saved_lines(key: &str) -> Vec<String> {
    let mut lines = vec![SAVED_MESSAGE.to_owned()];
    if let Some(var) = registry::find(key).and_then(|def| def.env) {
        lines.push(format!(
            "If the server's environment sets {var}, that still wins."
        ));
    }
    lines
}

/// One line per setting: key, value and where the value comes from. Works
/// before the first start too.
pub async fn list_settings(sources: &Sources) -> anyhow::Result<Vec<String>> {
    let saved = saved_offline(sources).await?;
    let hosting = Hosting::new(sources.base.clone(), sources.held.clone(), saved.clone());
    let resolved = hosting.resolved();
    Ok(SETTINGS
        .iter()
        .map(|def| {
            let source = if let Some(name) = hosting.held_by(def.key) {
                format!("environment ({name})")
            } else if saved
                .get(def.key)
                .is_some_and(|value| def.set(&mut Config::default(), value).is_ok())
            {
                "app".to_owned()
            } else {
                "default".to_owned()
            };
            format!("{}  {}  {source}", def.key, def.get(&resolved))
        })
        .collect())
}

/// Saves `value` for the setting `key`, or with `None` goes back to its
/// default. Checks it as the app does, and refuses a key the environment
/// holds. The import from the config file runs first, so a later start
/// doesn't bring back a value that was reset here.
pub async fn change_setting(
    sources: &Sources,
    key: &str,
    value: Option<&str>,
) -> anyhow::Result<()> {
    let def = registry::find(key).with_context(|| format!("there is no setting called {key}"))?;
    if let Some(name) = sources.held.get(def.key) {
        anyhow::bail!(
            "{} is set by the server's environment ({name}); change it there",
            def.label
        );
    }
    if let Some(value) = value {
        def.set(&mut Config::default(), value)
            .map_err(anyhow::Error::msg)?;
    }
    let pool = open_database(&sources.base).await?;
    let mut conn = pool.acquire().await?;
    ServerMeta::load(&mut conn)
        .await?
        .ok_or(BootstrapError::NotInitialized)?;
    drop(conn);
    import::run(&pool, &sources.file).await?;
    let mut conn = pool.acquire().await?;
    db::meta::put(&mut conn, &format!("{SAVED_PREFIX}{}", def.key), value).await?;
    Ok(())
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

    async fn started(dir: &tempfile::TempDir) -> sqlx::SqlitePool {
        let pool = open_database(&config(dir)).await.unwrap();
        bootstrap::initialize(&pool, "Test", &SnowflakeGenerator::new(0).unwrap(), 0)
            .await
            .unwrap();
        pool
    }

    async fn line(sources: &Sources, key: &str) -> String {
        let prefix = format!("{key}  ");
        list_settings(sources)
            .await
            .unwrap()
            .into_iter()
            .find(|line| line.starts_with(&prefix))
            .unwrap()
    }

    #[tokio::test]
    async fn a_wrong_port_can_be_reset_from_the_command_line() {
        // Change that must fail it: `reset` deleting another key too.
        let dir = tempfile::tempdir().unwrap();
        started(&dir).await;
        let sources = Sources::from_config(config(&dir));

        change_setting(&sources, "voice.udp_port", Some("9999"))
            .await
            .unwrap();
        change_setting(&sources, "uploads.max_file_mb", Some("5"))
            .await
            .unwrap();
        assert_eq!(
            line(&sources, "voice.udp_port").await,
            "voice.udp_port  9999  app"
        );

        change_setting(&sources, "voice.udp_port", None)
            .await
            .unwrap();

        assert_eq!(
            line(&sources, "voice.udp_port").await,
            format!(
                "voice.udp_port  {}  default",
                Config::default().voice.udp_port
            )
        );
        assert_eq!(
            line(&sources, "uploads.max_file_mb").await,
            "uploads.max_file_mb  5  app"
        );
    }

    #[test]
    fn the_saved_message_says_the_servers_environment_may_still_win() {
        // Change that must fail it: never printing the note.
        let lines = saved_lines("server.public_host");
        assert_eq!(lines[0], SAVED_MESSAGE);
        assert_eq!(
            lines[1],
            "If the server's environment sets OPENCORD_PUBLIC_HOST, that still wins."
        );
        assert_eq!(lines.len(), 2);
        // A key with no environment variable has nothing to warn about.
        assert_eq!(saved_lines("voice.local"), vec![SAVED_MESSAGE.to_owned()]);
    }

    #[tokio::test]
    async fn set_refuses_a_held_or_unknown_key_and_a_bad_value() {
        // Change that must fail it: `change_setting` skipping the registry's
        // check of the value.
        let dir = tempfile::tempdir().unwrap();
        let pool = started(&dir).await;
        let mut sources = Sources::from_config(config(&dir));
        sources
            .held
            .insert("voice.udp_port", "OPENCORD_VOICE_UDP_PORT");

        let held = change_setting(&sources, "voice.udp_port", Some("9000"))
            .await
            .unwrap_err();
        assert!(
            held.to_string().contains("OPENCORD_VOICE_UDP_PORT"),
            "{held}"
        );
        let reset = change_setting(&sources, "voice.udp_port", None)
            .await
            .unwrap_err();
        assert!(
            reset.to_string().contains("OPENCORD_VOICE_UDP_PORT"),
            "{reset}"
        );
        assert!(
            change_setting(&sources, "voice.nonsense", Some("1"))
                .await
                .is_err()
        );
        assert!(
            change_setting(&sources, "uploads.max_file_mb", Some("lots"))
                .await
                .is_err()
        );
        assert!(
            change_setting(&sources, "uploads.max_file_mb", Some("0"))
                .await
                .is_err()
        );

        let mut conn = pool.acquire().await.unwrap();
        assert!(
            crate::hosting::load_saved(&mut conn)
                .await
                .unwrap()
                .is_empty()
        );
        assert_eq!(
            line(&sources, "voice.udp_port").await,
            format!(
                "voice.udp_port  {}  environment (OPENCORD_VOICE_UDP_PORT)",
                Config::default().voice.udp_port
            )
        );
    }

    #[tokio::test]
    async fn set_before_the_first_start_after_an_update_keeps_the_files_other_values() {
        // Change that must fail it: `change_setting` not running the import.
        let dir = tempfile::tempdir().unwrap();
        let pool = started(&dir).await;
        let mut sources = Sources::from_config(config(&dir));
        sources
            .file
            .insert("voice.udp_port".to_owned(), toml::Value::Integer(9999));
        sources
            .file
            .insert("uploads.max_file_mb".to_owned(), toml::Value::Integer(7));

        change_setting(&sources, "voice.udp_port", None)
            .await
            .unwrap();

        let mut conn = pool.acquire().await.unwrap();
        assert!(import::is_imported(&mut conn).await.unwrap());
        let saved = crate::hosting::load_saved(&mut conn).await.unwrap();
        assert_eq!(
            saved.get("uploads.max_file_mb").map(String::as_str),
            Some("7")
        );
        assert!(!saved.contains_key("voice.udp_port"), "{saved:?}");
        drop(conn);
        // The next start doesn't bring the reset value back.
        assert!(import::run(&pool, &sources.file).await.unwrap());
        assert_eq!(
            line(&sources, "voice.udp_port").await,
            format!(
                "voice.udp_port  {}  default",
                Config::default().voice.udp_port
            )
        );
    }

    #[tokio::test]
    async fn commands_need_a_started_server() {
        let dir = tempfile::tempdir().unwrap();

        assert!(create_invite(&config(&dir), None, None).await.is_err());
        assert!(
            reset_claim_token(Sources::from_config(config(&dir)))
                .await
                .is_err()
        );
        let sources = Sources::from_config(config(&dir));
        assert!(
            change_setting(&sources, "uploads.max_file_mb", Some("5"))
                .await
                .is_err()
        );
    }
}
