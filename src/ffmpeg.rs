//! ffmpeg / ffprobe wrappers: probing, filter generation and cutting.

use std::path::Path;
use std::process::Command;
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, bail, ensure};

pub fn probe_duration(input: &Path) -> Result<f64> {
    let output = Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-show_entries",
            "format=duration",
            "-of",
            "default=nw=1:nk=1",
        ])
        .arg(input)
        .output()
        .context("failed to run ffprobe (is ffmpeg installed?)")?;
    ensure!(
        output.status.success(),
        "ffprobe failed: {}",
        String::from_utf8_lossy(&output.stderr).trim()
    );
    let duration: f64 = String::from_utf8_lossy(&output.stdout)
        .trim()
        .parse()
        .context("could not parse duration from ffprobe")?;
    ensure!(duration > 0.0, "input file has zero duration");
    Ok(duration)
}

/// Frame rate of the first video stream (e.g. 29.97 for 30000/1001).
pub fn probe_fps(input: &Path) -> Result<f64> {
    let output = Command::new("ffprobe")
        .args([
            "-v",
            "error",
            "-select_streams",
            "v:0",
            "-show_entries",
            "stream=avg_frame_rate",
            "-of",
            "default=nw=1:nk=1",
        ])
        .arg(input)
        .output()
        .context("failed to run ffprobe (is ffmpeg installed?)")?;
    ensure!(
        output.status.success(),
        "ffprobe failed: {}",
        String::from_utf8_lossy(&output.stderr).trim()
    );
    let text = String::from_utf8_lossy(&output.stdout);
    let text = text.trim();
    let (num, den) = text.split_once('/').unwrap_or((text, "1"));
    let num: f64 = num
        .parse()
        .context("could not parse frame rate from ffprobe")?;
    let den: f64 = den
        .parse()
        .context("could not parse frame rate from ffprobe")?;
    ensure!(
        num > 0.0 && den > 0.0,
        "invalid frame rate from ffprobe: {text}"
    );
    Ok(num / den)
}

fn time(seconds: f64) -> String {
    format!("{seconds:.3}")
}

fn unique_suffix() -> u128 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0)
}

fn is_mp4_family(path: &Path) -> bool {
    matches!(
        path.extension().and_then(|e| e.to_str()),
        Some("mp4" | "m4v" | "mov")
    )
}

/// Builds the `filter_complex` graph that trims and concatenates all ranges.
pub fn build_filter(ranges: &[(f64, f64)]) -> String {
    let mut parts = Vec::with_capacity(ranges.len() * 2 + 1);
    for (i, (start, end)) in ranges.iter().enumerate() {
        parts.push(format!(
            "[0:v]trim=start={}:end={},setpts=PTS-STARTPTS[v{i}]",
            time(*start),
            time(*end)
        ));
        parts.push(format!(
            "[0:a]atrim=start={}:end={},asetpts=PTS-STARTPTS[a{i}]",
            time(*start),
            time(*end)
        ));
    }
    let inputs: String = (0..ranges.len()).map(|i| format!("[v{i}][a{i}]")).collect();
    parts.push(format!(
        "{inputs}concat=n={}:v=1:a=1[outv][outa]",
        ranges.len()
    ));
    parts.join(";")
}

/// Frame-accurate cut: re-encodes with hardware acceleration on macOS when
/// available, falling back to libx264.
pub fn cut_reencode(
    input: &Path,
    output: &Path,
    ranges: &[(f64, f64)],
    hardware: bool,
) -> Result<()> {
    if hardware {
        match run_cut(input, output, ranges, true) {
            Ok(()) => return Ok(()),
            Err(err) => {
                eprintln!("hardware encoding failed ({err:#}); falling back to libx264");
            }
        }
    }
    run_cut(input, output, ranges, false)
}

fn run_cut(input: &Path, output: &Path, ranges: &[(f64, f64)], hardware: bool) -> Result<()> {
    let filter = build_filter(ranges);
    let mut cmd = Command::new("ffmpeg");
    cmd.args(["-hide_banner", "-loglevel", "warning", "-stats", "-y", "-i"])
        .arg(input)
        .arg("-filter_complex")
        .arg(&filter)
        .args(["-map", "[outv]", "-map", "[outa]"]);

    if hardware {
        cmd.args(["-c:v", "h264_videotoolbox", "-q:v", "65"]);
    } else {
        cmd.args(["-c:v", "libx264", "-preset", "veryfast", "-crf", "20"]);
    }
    cmd.args(["-c:a", "aac", "-b:a", "192k"]);
    if is_mp4_family(output) {
        cmd.args(["-movflags", "+faststart"]);
    }
    cmd.arg(output);

    let status = cmd.status().context("failed to run ffmpeg")?;
    ensure!(status.success(), "ffmpeg exited with {status}");
    Ok(())
}

/// Fast stream-copy cut. Cuts only land on keyframes, so small pauses around
/// each cut may remain.
pub fn cut_copy(input: &Path, output: &Path, ranges: &[(f64, f64)]) -> Result<()> {
    let tmp = std::env::temp_dir().join(format!(
        "cutter-copy-{}-{}",
        std::process::id(),
        unique_suffix()
    ));
    std::fs::create_dir_all(&tmp).with_context(|| format!("could not create {}", tmp.display()))?;

    let ext = input
        .extension()
        .and_then(|e| e.to_str())
        .filter(|e| matches!(*e, "mp4" | "mov" | "m4v" | "mkv" | "webm" | "avi"))
        .unwrap_or("mp4");

    let mut list = String::new();
    for (i, (start, end)) in ranges.iter().enumerate() {
        let segment = tmp.join(format!("seg_{i:04}.{ext}"));
        let status = Command::new("ffmpeg")
            .args(["-hide_banner", "-loglevel", "error", "-y", "-ss"])
            .arg(time(*start))
            .arg("-i")
            .arg(input)
            .args(["-t", &time(end - start)])
            .args(["-map", "0:v:0", "-map", "0:a?", "-c", "copy"])
            .arg(&segment)
            .status()
            .context("failed to run ffmpeg")?;
        ensure!(status.success(), "ffmpeg failed to extract segment {i}");
        list.push_str(&format!(
            "file '{}'\n",
            segment.display().to_string().replace('\'', "'\\''")
        ));
    }

    let list_path = tmp.join("list.txt");
    std::fs::write(&list_path, list)?;

    let status = Command::new("ffmpeg")
        .args([
            "-hide_banner",
            "-loglevel",
            "error",
            "-y",
            "-f",
            "concat",
            "-safe",
            "0",
            "-i",
        ])
        .arg(&list_path)
        .args(["-map", "0:v:0", "-map", "0:a?", "-c", "copy"])
        .arg(output)
        .status()
        .context("failed to run ffmpeg")?;

    let _ = std::fs::remove_dir_all(&tmp);

    if !status.success() {
        bail!("ffmpeg concat failed with {status}");
    }
    Ok(())
}
