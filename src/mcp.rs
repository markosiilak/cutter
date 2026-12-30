//! Minimal MCP (Model Context Protocol) server over stdio.
//!
//! Run with `cutter --mcp`. It exposes cutter's functionality as MCP tools so
//! agents (Claude, Codex, ...) can detect silence or cut it out, optionally
//! building a FilmCraft project. The tools shell out to the same binary, so the
//! behavior is exactly that of the CLI.

use std::io::{self, BufRead, Write};
use std::process::Command;

use anyhow::{Context, Result, bail};
use serde_json::{Value, json};

const PROTOCOL_VERSION: &str = "2024-11-05";

pub fn serve() -> Result<()> {
    let stdin = io::stdin();
    let mut stdout = io::stdout();

    for line in stdin.lock().lines() {
        let line = line?;
        if line.trim().is_empty() {
            continue;
        }
        let Ok(request) = serde_json::from_str::<Value>(&line) else {
            continue; // ignore malformed lines
        };
        if let Some(response) = handle(&request) {
            writeln!(stdout, "{}", serde_json::to_string(&response)?)?;
            stdout.flush()?;
        }
    }
    Ok(())
}

fn handle(request: &Value) -> Option<Value> {
    let id = request.get("id").cloned();
    let method = request.get("method")?.as_str()?;

    let result = match method {
        "initialize" => Ok(json!({
            "protocolVersion": PROTOCOL_VERSION,
            "capabilities": { "tools": {} },
            "serverInfo": { "name": "cutter", "version": env!("CARGO_PKG_VERSION") },
        })),
        "ping" => Ok(json!({})),
        "tools/list" => Ok(json!({ "tools": tools() })),
        "tools/call" => call_tool(request.get("params").unwrap_or(&Value::Null)),
        "notifications/initialized" => return None,
        other => {
            return id.map(|id| {
                json!({
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": { "code": -32601, "message": format!("method not found: {other}") },
                })
            });
        }
    };

    let id = id?; // notifications get no response
    Some(match result {
        Ok(result) => json!({ "jsonrpc": "2.0", "id": id, "result": result }),
        Err(err) => json!({
            "jsonrpc": "2.0",
            "id": id,
            "error": { "code": -32602, "message": format!("{err:#}") },
        }),
    })
}

fn call_tool(params: &Value) -> Result<Value> {
    let name = params
        .get("name")
        .and_then(Value::as_str)
        .context("missing tool name")?;
    let args = params
        .get("arguments")
        .cloned()
        .unwrap_or_else(|| json!({}));

    let output = match name {
        "detect_silence" => run_cutter(detect_args(&args)?),
        "cut_silence" => run_cutter(cut_args(&args)?),
        other => bail!("unknown tool: {other}"),
    };

    Ok(match output {
        Ok(text) => json!({
            "content": [{ "type": "text", "text": text }],
            "isError": false,
        }),
        Err(err) => json!({
            "content": [{ "type": "text", "text": format!("{err:#}") }],
            "isError": true,
        }),
    })
}

fn detect_args(args: &Value) -> Result<Vec<String>> {
    let mut argv = vec![required_str(args, "input")?.to_string()];
    argv.push("--ranges-json".into());
    push_analysis_args(&mut argv, args);
    Ok(argv)
}

fn cut_args(args: &Value) -> Result<Vec<String>> {
    let mut argv = vec![required_str(args, "input")?.to_string()];

    if let Some(project) = args.get("project").and_then(Value::as_str) {
        argv.push("--filmcraft".into());
        argv.push("--filmcraft-project".into());
        argv.push(project.into());
    } else if let Some(output) = args.get("output").and_then(Value::as_str) {
        argv.push("--output".into());
        argv.push(output.into());
    }

    if args.get("copy").and_then(Value::as_bool).unwrap_or(false) {
        argv.push("--copy".into());
    }

    push_analysis_args(&mut argv, args);
    Ok(argv)
}

fn push_analysis_args(argv: &mut Vec<String>, args: &Value) {
    for (key, flag) in [
        ("threshold", "--threshold"),
        ("padding", "--padding"),
        ("minSilence", "--min-silence"),
    ] {
        if let Some(value) = args.get(key).and_then(Value::as_f64) {
            argv.push(flag.into());
            argv.push(value.to_string());
        }
    }
}

fn required_str<'a>(args: &'a Value, key: &str) -> Result<&'a str> {
    args.get(key)
        .and_then(Value::as_str)
        .with_context(|| format!("missing required string argument: {key}"))
}

/// Runs this same executable with the given arguments and returns its stdout.
fn run_cutter(args: Vec<String>) -> Result<String> {
    let exe = std::env::current_exe().context("could not locate the cutter executable")?;
    let output = Command::new(exe)
        .args(&args)
        .output()
        .context("failed to run cutter")?;

    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_string();
    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr).trim().to_string();
        bail!(
            "cutter {} failed: {}",
            args.join(" "),
            if stderr.is_empty() { stdout } else { stderr }
        );
    }
    Ok(stdout)
}

fn tools() -> Value {
    json!([
        {
            "name": "detect_silence",
            "description": "Analyze a video/audio file and return the detected speech ranges (in seconds) as JSON. Everything outside the ranges is silence and would be cut.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "input": { "type": "string", "description": "Path to the input video/audio file" },
                    "threshold": { "type": "number", "description": "Silence threshold in dBFS (default -35)" },
                    "padding": { "type": "number", "description": "Padding around speech in milliseconds (default 200)" },
                    "minSilence": { "type": "number", "description": "Only cut pauses longer than this, in milliseconds (default 300)" }
                },
                "required": ["input"]
            }
        },
        {
            "name": "cut_silence",
            "description": "Remove silence from a video. Renders a new file with ffmpeg, or, when 'project' is given, builds a FilmCraft .fcproj project whose timeline contains only the speech segments.",
            "inputSchema": {
                "type": "object",
                "properties": {
                    "input": { "type": "string", "description": "Path to the input video file" },
                    "output": { "type": "string", "description": "Output video path (default <input>_cut.<ext>)" },
                    "project": { "type": "string", "description": "FilmCraft project path; when set, builds a .fcproj instead of rendering" },
                    "threshold": { "type": "number", "description": "Silence threshold in dBFS (default -35)" },
                    "padding": { "type": "number", "description": "Padding around speech in milliseconds (default 200)" },
                    "minSilence": { "type": "number", "description": "Only cut pauses longer than this, in milliseconds (default 300)" },
                    "copy": { "type": "boolean", "description": "Stream-copy mode: faster but cuts only at keyframes" }
                },
                "required": ["input"]
            }
        }
    ])
}
