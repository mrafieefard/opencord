use std::process::ExitCode;

use clap::Parser;
use opencord_common::address::format_fingerprint;
use opencord_server::cli::{self, Cli, Command, InviteCommand, SettingCommand};
use opencord_server::hosting::{Sources, resolve_offline};
use opencord_server::server;
use tracing::{info, warn};

#[tokio::main]
async fn main() -> ExitCode {
    match run().await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error:#}");
            ExitCode::FAILURE
        }
    }
}

async fn run() -> anyhow::Result<()> {
    let cli = Cli::parse();
    let sources = Sources::read(&cli.config, |name| std::env::var(name).ok())?;
    match cli.command.unwrap_or(Command::Run) {
        Command::Run => {
            // The saved log filter is set once the database is open.
            let filter = std::env::var("OPENCORD_LOG").unwrap_or_else(|_| "info".to_owned());
            let log = cli::init_tracing(&filter);
            if !sources.file_found {
                info!(path = %cli.config.display(), "no config file; using the defaults");
            }
            serve(sources, log).await
        }
        Command::Fingerprint => {
            let config = resolve_offline(sources).await?;
            println!("{}", format_fingerprint(&cli::fingerprint(&config)?));
            Ok(())
        }
        Command::Invite {
            action:
                InviteCommand::Create {
                    max_uses,
                    expires_in,
                },
        } => {
            let config = resolve_offline(sources).await?;
            println!(
                "{}",
                cli::create_invite(&config, max_uses, expires_in).await?
            );
            Ok(())
        }
        Command::Setting { action } => {
            let key = match action {
                SettingCommand::List => {
                    for line in cli::list_settings(&sources).await? {
                        println!("{line}");
                    }
                    return Ok(());
                }
                SettingCommand::Set { key, value } => {
                    cli::change_setting(&sources, &key, Some(&value)).await?;
                    key
                }
                SettingCommand::Reset { key } => {
                    cli::change_setting(&sources, &key, None).await?;
                    key
                }
            };
            for line in cli::saved_lines(&key) {
                println!("{line}");
            }
            Ok(())
        }
        Command::ResetClaimToken => {
            println!("{}", cli::reset_claim_token(&sources.base).await?);
            Ok(())
        }
    }
}

async fn serve(sources: Sources, log: cli::LogControl) -> anyhow::Result<()> {
    let handle = server::start_from(sources, Some(log)).await?;
    let config = handle.state().config();
    let public_address = format!("{}:{}", config.server.public_host, config.public_port());
    info!(address = %handle.local_addr, "listening");
    info!(fingerprint = %format_fingerprint(&handle.fingerprint), "TLS certificate");
    if let Some(token) = &handle.claim_token {
        warn!(
            address = %public_address,
            claim_token = %token,
            "this server has no owner yet: add it in the app with this claim token to become the owner",
        );
    }
    if let Some(link) = &handle.invite_link {
        info!(invite = %link, "share this invite link");
    }
    cli::shutdown_signal().await;
    info!("shutting down");
    handle.shutdown().await;
    Ok(())
}
