//! `opencord-voicebot`: joins a voice channel, plays a tone, can send a
//! synthetic camera and watch others', play soundboard sounds, and reports
//! what it hears and sees. For checking that a server's voice and video
//! work end to end.

use std::process::ExitCode;
use std::time::Duration;

use anyhow::Context as _;
use clap::Parser;
use opencord_core::api::types::{
    CoreEventPayload, ScreenShareRequest, ScreenShareResolution, StreamSourceKind,
    VoiceSettingsChanges,
};
use opencord_voicebot::{
    Heard, PlayoutReport, VoiceSession, Voicebot, path_summary, path_timeline,
};

#[derive(Debug, Parser)]
#[command(version, about)]
struct Args {
    /// Invite link, or host:port of a server the bot may join.
    #[arg(long)]
    server: String,
    /// Owner claim token, to claim a fresh server.
    #[arg(long)]
    claim: Option<String>,
    #[arg(long, default_value = "Voicebot")]
    name: String,
    /// Voice channel to join.
    #[arg(long, default_value = "General")]
    channel: String,
    /// Tone to play, in Hz; 0 stays silent.
    #[arg(long, default_value_t = 440.0)]
    tone: f32,
    /// Instead of a tone, a 100 ms beep at this frequency every second,
    /// timed when it comes back in someone else's audio: a round trip
    /// through their devices (plan §16.1).
    #[arg(long, value_name = "HZ")]
    ping: Option<f32>,
    /// Send a camera of real H.264 (a moving test scene in 180p, 360p and
    /// 720p layers), as the app's camera would.
    #[arg(long)]
    camera: bool,
    /// Send the synthetic test pattern instead: H.264-shaped pictures with
    /// checksums, to check that every picture arrives intact.
    #[arg(long, conflicts_with = "camera")]
    test_pattern: bool,
    /// Watch everyone's video in tiles this many pixels tall.
    #[arg(long, value_name = "HEIGHT")]
    watch: Option<u32>,
    /// Share a screen of real H.264 (the moving scene as a 1920×1080
    /// screen) at a quality such as 720p30 or 1080p60, within the server's
    /// maximum.
    #[arg(long, value_name = "QUALITY", value_parser = screen_quality)]
    screen: Option<ScreenShareRequest>,
    /// Watch every screen share in the channel (opt-in, plan §9.5); with
    /// --watch, their video comes too.
    #[arg(long)]
    watch_streams: bool,
    /// With --screen, share a stereo tone as the screen's sound: LEFT,RIGHT
    /// in Hz (plan §10.5).
    #[arg(long, value_name = "LEFT,RIGHT", value_parser = tone_pair, requires = "screen")]
    screen_tone: Option<(f32, f32)>,
    /// Report how loud these frequencies (Hz, comma-separated) were in the
    /// last seconds of each voice and screen share sound heard.
    #[arg(long, value_name = "HZ,HZ", value_delimiter = ',')]
    listen_for: Vec<f32>,
    /// With --watch-streams, stop (and report) once a stream watched ends.
    #[arg(long, requires = "watch_streams")]
    until_stream_ends: bool,
    /// Add an audio file (MP3, WAV, FLAC, OGG, M4A) to the soundboard
    /// before joining; needs Manage soundboard (the owner has it).
    #[arg(long, value_name = "FILE")]
    upload_sound: Option<String>,
    /// The uploaded sound's name.
    #[arg(long, default_value = "Voicebot", requires = "upload_sound")]
    sound_name: String,
    /// Play this soundboard sound once joined: server:<sha256>,
    /// default:<id>, or "uploaded" for the file from --upload-sound.
    #[arg(long, value_name = "REF")]
    sound: Option<String>,
    /// Play --sound again this often, in seconds.
    #[arg(long, value_name = "SECONDS", requires = "sound")]
    sound_every: Option<u64>,
    /// Allow screen shares up to this quality on the server first, such as
    /// 1080p60; needs Manage server (the owner has it).
    #[arg(long, value_name = "QUALITY", value_parser = screen_quality)]
    server_screen_cap: Option<ScreenShareRequest>,
    /// Once joined, write this in the voice channel's chat (Phase 2 §12).
    #[arg(long, value_name = "TEXT")]
    say: Option<String>,
    /// Write --say again this often, in seconds.
    #[arg(long, value_name = "SECONDS", requires = "say")]
    say_every: Option<u64>,
    /// Once joined, upload this song (MP3, WAV, FLAC, OGG, M4A) and play
    /// it now in the channel, as the app's music player does.
    #[arg(long, value_name = "FILE")]
    play_song: Option<String>,
    /// Report how each voice and the music would play in the app: every
    /// packet through the app's jitter buffer, counting concealed frames
    /// and dropouts.
    #[arg(long)]
    playout: bool,
    /// Print when each voice heard starts and stops, and others' mute and
    /// deafen as they change, in Unix milliseconds.
    #[arg(long)]
    timeline: bool,
    /// Media over TCP only, as with the app's "High quality voice
    /// connection" switched off; no UDP packet is sent for voice.
    #[arg(long)]
    tcp: bool,
    /// Stop (and report) as soon as this file exists, before --seconds.
    #[arg(long, value_name = "FILE")]
    until: Option<std::path::PathBuf>,
    #[arg(long, default_value_t = 10)]
    seconds: u64,
}

impl Args {
    /// The app's "High quality voice connection" switch: on unless --tcp.
    fn high_quality(&self) -> bool {
        !self.tcp
    }
}

/// With --timeline, a voice silent this long has stopped.
const TIMELINE_GAP: Duration = Duration::from_millis(250);

#[tokio::main]
async fn main() -> ExitCode {
    match run(Args::parse()).await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("opencord-voicebot: {error:#}");
            ExitCode::FAILURE
        }
    }
}

async fn run(args: Args) -> anyhow::Result<()> {
    // For --timeline: a moment on both clocks, to turn arrivals into Unix
    // milliseconds.
    let clock = (std::time::Instant::now(), std::time::SystemTime::now());
    let unix_ms = move |at: std::time::Instant| -> u128 {
        let since = clock
            .1
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default();
        (since + at.saturating_duration_since(clock.0)).as_millis()
    };
    let high_quality = args.high_quality();
    let mut bot = Voicebot::connect(&args.server, args.claim, &args.name).await?;
    if let Some(cap) = args.server_screen_cap {
        bot.client
            .update_voice_settings(
                &bot.server_key,
                VoiceSettingsChanges {
                    screen_share_max_resolution: Some(cap.resolution),
                    screen_share_max_fps: Some(cap.fps),
                    ..VoiceSettingsChanges::default()
                },
            )
            .await
            .context("raising the server's screen share cap")?;
        println!(
            "screen shares allowed up to {:?} at {} fps",
            cap.resolution, cap.fps
        );
    }
    let uploaded = match &args.upload_sound {
        Some(path) => {
            let sound = bot.upload_sound(path, &args.sound_name).await?;
            println!("uploaded {} as server:{}", sound.name, sound.sha256);
            Some(format!("server:{}", sound.sha256))
        }
        None => None,
    };
    let sound = match args.sound.as_deref() {
        Some("uploaded") => Some(uploaded.context("--sound uploaded needs --upload-sound")?),
        other => other.map(str::to_owned),
    };
    let channel = bot.voice_channel(&args.channel)?;
    let session = bot.join_with(channel, high_quality).await?;
    println!("joined {} as user {}", args.channel, bot.user_id());
    if let Some(path) = &args.play_song {
        let path = std::fs::canonicalize(path)
            .with_context(|| format!("finding {path}"))?
            .to_string_lossy()
            .into_owned();
        bot.client
            .music_subscribe(&bot.server_key, channel, true)
            .await
            .context("opening the channel's player")?;
        bot.client
            .music_upload_song(
                &bot.server_key,
                channel,
                "voicebot-song".to_owned(),
                path.clone(),
                true,
            )
            .await
            .with_context(|| format!("playing {path}"))?;
        println!("playing {path}");
    }
    if let Some(text) = args.say.clone() {
        let (client, key) = (bot.client.clone(), bot.server_key.clone());
        let every = args.say_every.map(Duration::from_secs);
        let name = args.channel.clone();
        tokio::spawn(async move {
            for said in 0u32.. {
                let nonce = format!("say-{said}-{}", std::process::id());
                match client
                    .send_message(&key, channel, text.clone(), nonce)
                    .await
                {
                    Ok(_) => println!("said {text:?} in {name}"),
                    Err(error) => eprintln!("could not write in {name}: {error}"),
                }
                let Some(every) = every else { return };
                tokio::time::sleep(every).await;
            }
        });
    }
    let duration = Duration::from_secs(args.seconds);
    if let Some(frequency) = args.ping {
        session.play_pings(
            frequency,
            Duration::from_secs(1),
            Duration::from_millis(100),
            duration,
        );
    } else if args.tone > 0.0 {
        session.play_tone(args.tone, duration);
    }
    // Track ids are unique in a channel.
    let track_id = format!("voicebot-camera-{}", bot.user_id());
    if args.camera {
        publish_camera(&session, &track_id).await?;
    }
    if args.test_pattern {
        session.publish_camera(&track_id).await?;
    }
    if let Some(height) = args.watch {
        session.watch(height, true);
    }
    if let Some(mut request) = args.screen {
        request.has_audio = args.screen_tone.is_some();
        go_live(&bot, &session, channel, request).await?;
        if let Some((left, right)) = args.screen_tone {
            share_tone(&session, left, right, duration);
        }
    }
    let self_id = bot.user_id();
    let mut watched: Vec<String> = Vec::new();
    if args.watch_streams {
        let streams: Vec<String> = bot
            .ready
            .streams
            .iter()
            .filter(|stream| stream.channel_id == channel && stream.user_id != self_id)
            .map(|stream| stream.stream_key.clone())
            .collect();
        for key in streams {
            watch_stream(&bot, &key).await;
            watched.push(key);
        }
    }
    let started = tokio::time::Instant::now();
    let deadline = started + duration;
    // Without --sound-every, the sound plays once.
    let mut next_sound = sound.as_ref().map(|_| started);
    let mut until_check = tokio::time::interval(Duration::from_millis(250));
    loop {
        let sound_due = async {
            match next_sound {
                Some(at) => tokio::time::sleep_until(at).await,
                None => std::future::pending().await,
            }
        };
        tokio::select! {
            () = tokio::time::sleep_until(deadline) => break,
            _ = until_check.tick(), if args.until.is_some() => {
                if args.until.as_ref().is_some_and(|file| file.exists()) {
                    break;
                }
            }
            () = sound_due => {
                if let Some(sound) = &sound {
                    match bot.play_sound(channel, sound).await {
                        Ok(()) => println!("played {sound}"),
                        Err(error) => eprintln!("voicebot: could not play {sound}: {error:#}"),
                    }
                }
                next_sound = args
                    .sound_every
                    .map(|every| tokio::time::Instant::now() + Duration::from_secs(every));
            }
            payload = bot.next_event() => match payload {
                Some(CoreEventPayload::StreamCreate(stream))
                    if args.watch_streams
                        && stream.channel_id == channel
                        && stream.user_id != self_id =>
                {
                    watch_stream(&bot, &stream.stream_key).await;
                    watched.push(stream.stream_key.clone());
                }
                Some(CoreEventPayload::StreamDelete { stream_key, .. })
                    if args.until_stream_ends && watched.contains(&stream_key) =>
                {
                    println!("stream {stream_key} ended");
                    break;
                }
                Some(CoreEventPayload::VoiceChannelEffect(effect)) => println!(
                    "sound {} ({}) from user {}, {} ms after start",
                    effect.sound_ref,
                    effect.name,
                    effect.user_id,
                    started.elapsed().as_millis(),
                ),
                Some(CoreEventPayload::VoiceStateUpdate(state))
                    if args.timeline && state.user_id != self_id =>
                {
                    println!(
                        "state user {} channel {:?} mute {} deaf {} at {} ms",
                        state.user_id,
                        state.channel_id,
                        state.self_mute,
                        state.self_deaf,
                        unix_ms(std::time::Instant::now()),
                    );
                }
                Some(_) => {}
                None => break,
            },
        }
    }
    let tones = |heard: &Heard| -> String {
        let mut levels = Vec::new();
        for channel in 0..heard.channels {
            for frequency in &args.listen_for {
                let side = match (heard.channels, channel) {
                    (1, _) => "",
                    (_, 0) => "left ",
                    _ => "right ",
                };
                levels.push(format!(
                    "{side}{frequency} Hz {:.1} dBFS",
                    heard.tone_dbfs(channel, *frequency)
                ));
            }
        }
        match levels.is_empty() {
            true => String::new(),
            false => format!("; {}", levels.join(", ")),
        }
    };
    for (user, heard) in session.heard() {
        println!(
            "user {user}: {} packets, {} decoded, peak {:.1} dBFS{}",
            heard.packets,
            heard.decoded,
            heard.peak_dbfs,
            tones(&heard)
        );
    }
    let paths = session.paths();
    println!("{}", path_summary(&paths, std::time::Instant::now()));
    if args.timeline {
        for line in path_timeline(&paths, unix_ms) {
            println!("{line}");
        }
        for (user, heard) in session.heard() {
            for (first, last, packets) in opencord_voicebot::spans(&heard.arrivals, TIMELINE_GAP) {
                println!(
                    "voice user {user}: {} to {} ms, {packets} packets",
                    unix_ms(first),
                    unix_ms(last)
                );
            }
        }
    }
    for (user, heard) in session.stream_heard() {
        println!(
            "stream sound from user {user}: {} packets, {} decoded, peak {:.1} dBFS{}",
            heard.packets,
            heard.decoded,
            heard.peak_dbfs,
            tones(&heard)
        );
    }
    if args.playout {
        let line = |what: String, report: &PlayoutReport| {
            println!(
                "playout {what}: {} played, {} recovered, {} concealed, {} dropouts ({} ms silent), {} late, delay {} ms",
                report.played,
                report.recovered,
                report.concealed,
                report.dropouts,
                report.silent.as_millis(),
                report.late,
                report.delay.as_millis(),
            );
        };
        for (user, report) in session.playouts() {
            line(format!("user {user}"), &report);
        }
        if let Some(report) = session.music_playout() {
            line("music".to_owned(), &report);
        }
    }
    let mut echoes = session.echoes();
    if !echoes.is_empty() {
        echoes.sort_unstable();
        let at = |share: f64| echoes[((echoes.len() - 1) as f64 * share) as usize].as_millis();
        println!(
            "round trip: {} ms (median), {} ms (95th), {} ms (most), over {} beeps",
            at(0.5),
            at(0.95),
            at(1.0),
            echoes.len()
        );
    }
    for (user, seen) in session.seen() {
        let [low, middle, high] = seen.layers;
        println!(
            "user {user}: {} pictures, {} intact, {} decoded, {} keyframes, {:.0} kbit/s; by layer {low}/{middle}/{high}",
            seen.frames,
            seen.intact,
            seen.decoded,
            seen.keyframes,
            seen.bytes as f64 * 8.0 / duration.as_secs_f64() / 1000.0,
        );
        let mut latencies = seen.latencies_ms.clone();
        if !latencies.is_empty() {
            latencies.sort_unstable();
            let at = |share: f64| latencies[((latencies.len() - 1) as f64 * share) as usize];
            println!(
                "user {user}: made to decoded in {} ms (median), {} ms (95th), {} ms (most), over {} stamped pictures",
                at(0.5),
                at(0.95),
                at(1.0),
                latencies.len()
            );
        }
    }
    Ok(())
}

async fn watch_stream(bot: &Voicebot, key: &str) {
    match bot.client.stream_watch(key, true).await {
        Ok(()) => println!("watching {key}"),
        Err(error) => eprintln!("voicebot: could not watch {key}: {error}"),
    }
}

/// "1000,2400": a frequency for each side.
fn tone_pair(text: &str) -> Result<(f32, f32), String> {
    let (left, right) = text
        .split_once(',')
        .ok_or("two frequencies, like 1000,2400")?;
    let parse = |hz: &str| {
        hz.trim()
            .parse::<f32>()
            .map_err(|_| format!("not a frequency: {hz}"))
    };
    Ok((parse(left)?, parse(right)?))
}

fn share_tone(session: &VoiceSession, left: f32, right: f32, duration: Duration) {
    session.share_tone(left, right, duration);
}

/// "720p30", "1080p60", "source60"...: a preset and a frame rate.
fn screen_quality(text: &str) -> Result<ScreenShareRequest, String> {
    let presets = [
        ("source", ScreenShareResolution::Source),
        ("1440p", ScreenShareResolution::P1440),
        ("1080p", ScreenShareResolution::P1080),
        ("720p", ScreenShareResolution::P720),
        ("480p", ScreenShareResolution::P480),
    ];
    let (resolution, fps) = presets
        .into_iter()
        .find_map(|(name, resolution)| Some((resolution, text.strip_prefix(name)?)))
        .ok_or("a quality is like 720p30 or source60")?;
    let fps = fps
        .parse()
        .map_err(|_| format!("no frame rate in {text}"))?;
    Ok(ScreenShareRequest {
        resolution,
        fps,
        has_audio: false,
    })
}

/// Goes live on the server, then sends the screen.
async fn go_live(
    bot: &Voicebot,
    session: &VoiceSession,
    channel: i64,
    request: ScreenShareRequest,
) -> anyhow::Result<()> {
    use opencord_common::video::ScreenPreset;
    use opencord_media::video::layers::ScreenShape;

    let stream = bot
        .client
        .create_stream(&bot.server_key, channel, StreamSourceKind::Screen, request)
        .await?;
    let preset = match request.resolution {
        ScreenShareResolution::P480 => ScreenPreset::P480,
        ScreenShareResolution::P720 => ScreenPreset::P720,
        ScreenShareResolution::P1080 => ScreenPreset::P1080,
        ScreenShareResolution::P1440 => ScreenPreset::P1440,
        ScreenShareResolution::Source => ScreenPreset::Source,
    };
    let shape = ScreenShape {
        max_pixels: preset.max_pixels(),
        fps: request.fps,
    };
    let track_id = format!("voicebot-screen-{}", bot.user_id());
    session.publish_encoded_screen(&track_id, shape).await?;
    println!("live as {}", stream.stream_key);
    Ok(())
}

async fn publish_camera(session: &VoiceSession, track_id: &str) -> anyhow::Result<()> {
    session.publish_encoded_camera(track_id).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn parse(extra: &[&str]) -> Args {
        let mut line = vec!["opencord-voicebot", "--server", "127.0.0.1:7710"];
        line.extend_from_slice(extra);
        Args::try_parse_from(line).expect("the options parse")
    }

    #[test]
    fn tcp_switches_high_quality_off() {
        assert!(parse(&[]).high_quality());
        assert!(!parse(&["--tcp"]).high_quality());
    }
}
