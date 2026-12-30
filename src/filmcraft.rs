//! Builds a FilmCraft project (or a sequence in the running app) containing
//! only the detected speech segments.
//!
//! This drives [`filmcraft-cli`](https://github.com/storytold/filmcraft) command
//! by command: create a project, import the media, create an empty sequence and
//! place each kept range as a trimmed clip. With `bridge` the commands are sent
//! to a running FilmCraft app (started with `filmcraft --control <port>`)
//! instead of a headless project file.

use std::ffi::OsString;
use std::path::Path;
use std::process::Command;

use anyhow::{Context, Result, ensure};
use serde_json::Value;

use crate::ffmpeg;

/// FilmCraft times are in ticks; one second is 254_016_000_000 ticks.
const TICKS_PER_SECOND: f64 = 254_016_000_000.0;

pub struct FilmcraftJob<'a> {
    pub input: &'a Path,
    pub project: &'a Path,
    /// `host:port` of a running FilmCraft app's control server.
    pub bridge: Option<&'a str>,
    pub ranges: &'a [(f64, f64)],
    pub name: &'a str,
}

pub fn build_project(job: &FilmcraftJob, dry_run: bool) -> Result<()> {
    let fps = ffmpeg::probe_fps(job.input)?;
    ensure!(fps > 0.0, "could not determine the video frame rate");

    // With a bridge we add to the app's open project instead of creating one.
    if job.bridge.is_none() {
        if !dry_run {
            ensure!(
                !job.project.exists(),
                "FilmCraft project already exists: {} (delete it or choose another path)",
                job.project.display()
            );
            if let Some(parent) = job.project.parent() {
                if !parent.as_os_str().is_empty() {
                    std::fs::create_dir_all(parent)?;
                }
            }
        }

        run(
            &[
                "--save-as".into(),
                job.project.into(),
                "exec".into(),
                "file.newProject".into(),
                format!("name={}", job.name).into(),
            ],
            dry_run,
        )?;
    }

    let mut import = session_prefix(job.project, job.bridge);
    import.push("import".into());
    import.push(job.input.into());
    let imported = run(&import, dry_run)?;

    let item = match imported {
        Some(value) => value
            .get("items")
            .and_then(Value::as_array)
            .and_then(|items| items.first())
            .and_then(Value::as_i64)
            .context("filmcraft-cli import did not return an item id")?,
        None => 0, // dry run: only used for the printed command
    };
    let item_arg = if dry_run {
        "item=<id>".to_string()
    } else {
        format!("item={item}")
    };

    run(
        &exec(
            job.project,
            job.bridge,
            &["file.newSequence", &format!("name={} cut", job.name)],
        ),
        dry_run,
    )?;

    // Snap source in/out and the record position to frames so consecutive
    // clips line up exactly on the sequence's frame grid.
    let mut record_frames: i64 = 0;
    for (index, (start, end)) in job.ranges.iter().enumerate() {
        let length_frames = (((end - start) * fps).round() as i64).max(1);
        let mut args = vec![
            "timeline.place".to_string(),
            item_arg.clone(),
            "track=V1".to_string(),
            format!("time={}", ticks_from_frames(record_frames, fps)),
            format!(
                "sourceIn={}",
                ticks_from_frames((start * fps).round() as i64, fps)
            ),
            format!("duration={}", ticks_from_frames(length_frames, fps)),
        ];
        // The first clip on an empty sequence also sets its size and frame rate.
        if index == 0 {
            args.push("matchSequence=true".to_string());
        }
        let refs: Vec<&str> = args.iter().map(String::as_str).collect();
        run(&exec(job.project, job.bridge, &refs), dry_run)?;
        record_frames += length_frames;
    }

    Ok(())
}

fn session_prefix(project: &Path, bridge: Option<&str>) -> Vec<OsString> {
    match bridge {
        Some(address) => vec!["--bridge".into(), address.into()],
        None => vec!["--project".into(), project.into(), "--save".into()],
    }
}

fn exec(project: &Path, bridge: Option<&str>, command: &[&str]) -> Vec<OsString> {
    let mut args = session_prefix(project, bridge);
    args.push("exec".into());
    args.extend(command.iter().map(OsString::from));
    args
}

fn ticks_from_frames(frames: i64, fps: f64) -> i64 {
    (frames as f64 / fps * TICKS_PER_SECOND).round() as i64
}

fn run(args: &[OsString], dry_run: bool) -> Result<Option<Value>> {
    let printable = args
        .iter()
        .map(|a| a.to_string_lossy())
        .collect::<Vec<_>>()
        .join(" ");

    if dry_run {
        println!("filmcraft-cli {printable}");
        return Ok(None);
    }

    let output = Command::new("filmcraft-cli")
        .args(args)
        .output()
        .context("failed to run filmcraft-cli (is it installed?)")?;
    ensure!(
        output.status.success(),
        "filmcraft-cli {printable} failed: {}",
        String::from_utf8_lossy(&output.stderr).trim()
    );

    let stdout = String::from_utf8_lossy(&output.stdout);
    if stdout.trim().is_empty() {
        return Ok(None);
    }
    let value = serde_json::from_str(stdout.trim())
        .with_context(|| format!("unexpected filmcraft-cli output: {stdout}"))?;
    Ok(Some(value))
}
