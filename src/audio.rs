//! Audio extraction (via ffmpeg) and RMS-based speech detection.

use std::path::Path;
use std::process::Command;

use anyhow::{Context, Result, ensure};

/// Sample rate used for the temporary analysis wav.
pub const SAMPLE_RATE: u32 = 16_000;

/// Extracts a mono 16 kHz wav from the input file with ffmpeg.
pub fn extract_audio(input: &Path, wav: &Path) -> Result<()> {
    let status = Command::new("ffmpeg")
        .args(["-hide_banner", "-loglevel", "error", "-y", "-i"])
        .arg(input)
        .args(["-vn", "-ac", "1", "-ar", "16000", "-f", "wav"])
        .arg(wav)
        .status()
        .context("failed to run ffmpeg (is it installed?)")?;
    ensure!(
        status.success(),
        "ffmpeg could not extract audio (exit {status}); does the input have an audio track?"
    );
    Ok(())
}

fn rms_to_db(rms: f64) -> f64 {
    20.0 * rms.max(1e-9).log10()
}

/// Reads the wav in `window_samples` blocks and marks blocks louder than
/// `threshold_db` as speech.
pub fn speech_mask(wav: &Path, window_samples: usize, threshold_db: f32) -> Result<Vec<bool>> {
    ensure!(
        window_samples > 0,
        "analysis window must be at least 1 sample"
    );

    let mut reader = hound::WavReader::open(wav)
        .with_context(|| format!("could not open temporary audio {}", wav.display()))?;
    let spec = reader.spec();
    ensure!(
        spec.channels == 1,
        "expected mono audio, got {} channels",
        spec.channels
    );

    let threshold = threshold_db as f64;
    let mask = match spec.sample_format {
        hound::SampleFormat::Float => windows_from_iter(
            reader.samples::<f32>(),
            |v| v.clamp(-1.0, 1.0),
            window_samples,
            threshold,
        )?,
        hound::SampleFormat::Int => match spec.bits_per_sample {
            1..=8 => windows_from_iter(
                reader.samples::<i8>(),
                |v| v as f32 / 128.0,
                window_samples,
                threshold,
            )?,
            9..=16 => windows_from_iter(
                reader.samples::<i16>(),
                |v| v as f32 / 32768.0,
                window_samples,
                threshold,
            )?,
            bits => {
                let scale = (1i64 << (bits - 1)) as f32;
                windows_from_iter(
                    reader.samples::<i32>(),
                    move |v| v as f32 / scale,
                    window_samples,
                    threshold,
                )?
            }
        },
    };

    ensure!(!mask.is_empty(), "temporary audio file contains no samples");
    Ok(mask)
}

fn windows_from_iter<S, I, F>(
    iter: I,
    mut to_f32: F,
    window_samples: usize,
    threshold_db: f64,
) -> Result<Vec<bool>>
where
    I: Iterator<Item = std::result::Result<S, hound::Error>>,
    F: FnMut(S) -> f32,
{
    let mut mask = Vec::new();
    let mut filled = 0usize;
    let mut sum_squares = 0.0f64;

    for sample in iter {
        let value = to_f32(sample?);
        sum_squares += (value as f64) * (value as f64);
        filled += 1;

        if filled == window_samples {
            let rms = (sum_squares / window_samples as f64).sqrt();
            mask.push(rms_to_db(rms) > threshold_db);
            filled = 0;
            sum_squares = 0.0;
        }
    }

    // Include a partial trailing window so speech at the very end is not lost.
    if filled > 0 {
        let rms = (sum_squares / filled as f64).sqrt();
        mask.push(rms_to_db(rms) > threshold_db);
    }

    Ok(mask)
}
