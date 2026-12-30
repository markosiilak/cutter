//! cutter - remove silence from videos with ffmpeg.

mod audio;
mod ffmpeg;
mod filmcraft;
mod mcp;
mod mp4;
mod segments;

use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, ensure};
use clap::Parser;

use audio::SAMPLE_RATE;

#[derive(Parser)]
#[command(
    name = "cutter",
    version,
    about = "Remove silence from videos using ffmpeg",
    long_about = "Detects silent parts of a video's audio track and cuts them out.\n\
                  Requires ffmpeg and ffprobe to be installed.",
    after_help = "Compress for the web: cutter mp4 <INPUT>... (see cutter mp4 --help)"
)]
struct Cli {
    /// Input video file
    input: Option<PathBuf>,

    /// Run as an MCP server on stdio instead of processing a file
    #[arg(long)]
    mcp: bool,

    /// Output video file (default: <input>_cut.<ext>)
    #[arg(short, long, value_name = "FILE")]
    output: Option<PathBuf>,

    /// Silence threshold in dBFS; quieter windows count as silence
    #[arg(short = 't', long, default_value_t = -35.0)]
    threshold: f32,

    /// Padding around speech in milliseconds
    #[arg(short, long, default_value_t = 200)]
    padding: u32,

    /// RMS analysis window in milliseconds
    #[arg(long, default_value_t = 20)]
    window: u32,

    /// Keep silences shorter than this (milliseconds)
    #[arg(long, default_value_t = 300)]
    min_silence: u32,

    /// Stream-copy mode: much faster, but cuts only at keyframes
    #[arg(long)]
    copy: bool,

    /// Build a FilmCraft project from the kept segments instead of rendering
    #[arg(long)]
    filmcraft: bool,

    /// FilmCraft project path (default: <input>_cut.fcproj)
    #[arg(long, value_name = "FILE", requires = "filmcraft")]
    filmcraft_project: Option<PathBuf>,

    /// Send the cut sequence to a running FilmCraft app (host:port from --control)
    #[arg(long, value_name = "ADDR")]
    filmcraft_bridge: Option<String>,

    /// Never use the hardware encoder (h264_videotoolbox)
    #[arg(long)]
    no_hw: bool,

    /// Print the detected segments and the ffmpeg filter instead of rendering
    #[arg(long)]
    dry_run: bool,

    /// Print the detected speech ranges as JSON and exit
    #[arg(long)]
    ranges_json: bool,

    /// Keep the extracted temporary wav file
    #[arg(long)]
    keep_temp: bool,
}

fn main() {
    if let Err(err) = run() {
        eprintln!("error: {err:#}");
        std::process::exit(1);
    }
}

fn run() -> Result<()> {
    if std::env::args_os().nth(1).is_some_and(|arg| arg == "mp4") {
        return mp4::run(std::env::args_os().skip(1));
    }

    let cli = Cli::parse();

    if cli.mcp {
        return mcp::serve();
    }

    let input = cli
        .input
        .clone()
        .context("missing input video (or use --mcp to start the MCP server)")?;
    ensure!(input.is_file(), "input file not found: {}", input.display());
    ensure!(cli.window > 0, "--window must be greater than 0");

    let output = cli.output.clone().unwrap_or_else(|| default_output(&input));
    ensure!(output != input, "output file must differ from input");

    let window_samples = (SAMPLE_RATE as u64 * cli.window as u64 / 1000) as usize;
    let window_sec = window_samples as f64 / SAMPLE_RATE as f64;

    let duration = ffmpeg::probe_duration(&input)?;
    let wav = temp_wav_path();

    eprintln!(
        "Analyzing audio ({} ms window, {} dB threshold) ...",
        cli.window, cli.threshold
    );
    audio::extract_audio(&input, &wav)?;

    let result = analyze_and_render(
        &cli,
        &input,
        &wav,
        duration,
        &output,
        window_samples,
        window_sec,
    );

    if !cli.keep_temp {
        let _ = fs::remove_file(&wav);
    }
    result
}

fn analyze_and_render(
    cli: &Cli,
    input: &Path,
    wav: &Path,
    duration: f64,
    output: &Path,
    window_samples: usize,
    window_sec: f64,
) -> Result<()> {
    let mask = audio::speech_mask(wav, window_samples, cli.threshold)?;

    let pad_windows = (cli.padding as f64 / cli.window as f64).round() as usize;
    let padded = segments::pad_mask(&mask, pad_windows);
    let mut ranges = segments::mask_to_ranges(
        &padded,
        window_sec,
        duration,
        cli.min_silence as f64 / 1000.0,
    );

    if ranges.is_empty() {
        eprintln!(
            "warning: no speech detected above {} dB; keeping the whole video",
            cli.threshold
        );
        ranges = vec![(0.0, duration)];
    }

    if cli.ranges_json {
        println!(
            "{}",
            serde_json::to_string(&serde_json::json!({
                "duration": duration,
                "ranges": ranges,
            }))?
        );
        return Ok(());
    }

    let kept: f64 = ranges.iter().map(|(start, end)| end - start).sum();
    println!(
        "Keeping {} segment(s): {:.2}s of {:.2}s (removed {:.2}s)",
        ranges.len(),
        kept,
        duration,
        (duration - kept).max(0.0)
    );
    for (i, (start, end)) in ranges.iter().enumerate() {
        println!(
            "  {:>3}: {:>8.3}s - {:>8.3}s  ({:.3}s)",
            i + 1,
            start,
            end,
            end - start
        );
    }

    if cli.filmcraft || cli.filmcraft_bridge.is_some() {
        ensure!(
            cli.filmcraft_bridge.is_none() || cli.filmcraft_project.is_none(),
            "--filmcraft-project cannot be combined with --filmcraft-bridge"
        );
        let project = cli
            .filmcraft_project
            .clone()
            .unwrap_or_else(|| default_filmcraft_project(input));
        let name = input
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("cutter");
        match cli.filmcraft_bridge.as_deref() {
            Some(address) => println!("Sending cut sequence to FilmCraft at {address}"),
            None => println!("Building FilmCraft project -> {}", project.display()),
        }
        return filmcraft::build_project(
            &filmcraft::FilmcraftJob {
                input,
                project: &project,
                bridge: cli.filmcraft_bridge.as_deref(),
                ranges: &ranges,
                name,
            },
            cli.dry_run,
        );
    }

    if cli.dry_run {
        println!("\nfilter_complex:\n{}", ffmpeg::build_filter(&ranges));
        return Ok(());
    }

    // Nothing worth cutting: just copy the input.
    if ranges.len() == 1 && ranges[0].0 < 0.01 && ranges[0].1 > duration - 0.01 {
        fs::copy(input, output)?;
        println!("Nothing to cut; copied input to {}", output.display());
        return Ok(());
    }

    println!("Rendering -> {}", output.display());
    if cli.copy {
        ffmpeg::cut_copy(input, output, &ranges)
    } else {
        let hardware = !cli.no_hw && cfg!(target_os = "macos");
        ffmpeg::cut_reencode(input, output, &ranges, hardware)
    }
}

fn default_output(input: &Path) -> PathBuf {
    let stem = input
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("output");
    let ext = input.extension().and_then(|e| e.to_str()).unwrap_or("mp4");
    input.with_file_name(format!("{stem}_cut.{ext}"))
}

fn default_filmcraft_project(input: &Path) -> PathBuf {
    let stem = input
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("output");
    input.with_file_name(format!("{stem}_cut.fcproj"))
}

fn temp_wav_path() -> PathBuf {
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    std::env::temp_dir().join(format!("cutter-audio-{}-{nanos}.wav", std::process::id()))
}
