//! `cutter mp4` - compress videos into web-ready MP4 files.

use std::ffi::OsString;
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

use anyhow::{Context, Result, bail, ensure};
use clap::Parser;

#[derive(Parser)]
#[command(
    name = "cutter mp4",
    bin_name = "cutter mp4",
    about = "Compress videos into web-ready MP4 files (H.264 + AAC)"
)]
struct Mp4Cli {
    /// Input video file(s)
    #[arg(required = true)]
    inputs: Vec<PathBuf>,

    /// Output file, only with a single input (default: <input>_web.mp4)
    #[arg(short, long, value_name = "FILE")]
    output: Option<PathBuf>,

    /// Quality: lower is better and bigger (sensible range 18-30)
    #[arg(long, default_value_t = 23, value_parser = clap::value_parser!(u8).range(0..=51))]
    crf: u8,

    /// Longest side in pixels; larger videos are scaled down, smaller ones kept
    #[arg(long, default_value_t = 1920, value_parser = clap::value_parser!(u32).range(2..))]
    max_size: u32,

    /// Remove the audio track (e.g. for background videos)
    #[arg(long)]
    no_audio: bool,

    /// Overwrite existing output files
    #[arg(short, long)]
    force: bool,
}

/// `args` starts with the `mp4` word itself, which clap treats as the binary name.
pub fn run(args: impl IntoIterator<Item = OsString>) -> Result<()> {
    let cli = Mp4Cli::parse_from(args);
    ensure!(
        cli.output.is_none() || cli.inputs.len() == 1,
        "--output can only be used with a single input"
    );

    let mut failed = 0;
    for input in &cli.inputs {
        if let Err(err) = compress(&cli, input) {
            eprintln!("error: {}: {err:#}", input.display());
            failed += 1;
        }
    }
    if failed > 0 {
        bail!("{failed} of {} file(s) failed", cli.inputs.len());
    }
    Ok(())
}

fn compress(cli: &Mp4Cli, input: &Path) -> Result<()> {
    ensure!(input.is_file(), "input file not found");
    let output = cli.output.clone().unwrap_or_else(|| default_output(input));
    ensure!(
        output
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("mp4")),
        "output file must end with .mp4"
    );
    if output.exists() {
        ensure!(
            fs::canonicalize(&output)? != fs::canonicalize(input)?,
            "output file must differ from input"
        );
        ensure!(
            cli.force,
            "{} already exists (use --force to overwrite)",
            output.display()
        );
    }

    // Encode into a temporary file so a failed or interrupted run never leaves
    // a broken file under the final name.
    let partial = output.with_extension(format!("{}.part.mp4", std::process::id()));
    println!("Compressing {} -> {}", input.display(), output.display());

    let max = cli.max_size;
    let scale = format!(
        "scale=w='min({max},iw)':h='min({max},ih)'\
         :force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p"
    );

    let mut cmd = Command::new("ffmpeg");
    cmd.args(["-hide_banner", "-loglevel", "error", "-stats", "-y", "-i"])
        .arg(input)
        .args(["-map", "0:V:0", "-vf", &scale])
        .args(["-c:v", "libx264", "-preset", "slow"])
        .args(["-crf", &cli.crf.to_string()]);
    if cli.no_audio {
        cmd.arg("-an");
    } else {
        cmd.args(["-map", "0:a:0?", "-c:a", "aac", "-b:a", "128k", "-ac", "2"]);
    }
    // Drop metadata (GPS position, device name) and move the index to the front
    // so browsers can start playing before the download finishes.
    cmd.args(["-map_metadata", "-1", "-movflags", "+faststart"])
        .arg(&partial);

    let result = cmd
        .status()
        .context("failed to run ffmpeg (is it installed?)")
        .and_then(|status| {
            ensure!(status.success(), "ffmpeg exited with {status}");
            fs::rename(&partial, &output)?;
            Ok(())
        });
    if result.is_err() {
        let _ = fs::remove_file(&partial);
    }
    result?;

    let before = fs::metadata(input)?.len();
    let after = fs::metadata(&output)?.len();
    let change = (after as f64 / before as f64 - 1.0) * 100.0;
    println!("Done: {} -> {} ({change:+.0}%)", size(before), size(after));
    if after >= before {
        println!("note: the result is not smaller; try a higher --crf or a lower --max-size");
    }
    Ok(())
}

fn default_output(input: &Path) -> PathBuf {
    let stem = input
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("output");
    input.with_file_name(format!("{stem}_web.mp4"))
}

fn size(bytes: u64) -> String {
    format!("{:.1} MB", bytes as f64 / 1_000_000.0)
}
