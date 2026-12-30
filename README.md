# cutter

A video silence remover written in Rust, powered by FFmpeg. It analyzes a video's
audio track, finds the silent parts and cuts them out.

## Requirements

- Rust / Cargo
- `ffmpeg` and `ffprobe` (macOS: `brew install ffmpeg`)

## Build

```bash
cargo build --release
```

The binary is written to `target/release/cutter`. Optionally install it into your PATH:

```bash
cp target/release/cutter /usr/local/bin/        # Intel Mac
cp target/release/cutter /opt/homebrew/bin/     # Apple Silicon (Homebrew)
```

## Usage

```bash
# simplest: creates video_cut.mp4 next to the input
cutter video.mp4

# custom output file
cutter video.mp4 -o cleaned.mp4

# more / less sensitive silence detection (-35 dB is the default)
cutter video.mp4 -t -30 -p 250

# analysis only: show the cuts without rendering
cutter video.mp4 --dry-run

# ultra-fast mode without re-encoding (cuts only at keyframes)
cutter video.mp4 --copy
```

### Compress for the web

`cutter mp4` turns a video into a smaller MP4 (H.264 + AAC) that plays in every
modern browser:

```bash
cutter mp4 video.mov                  # creates video_web.mp4
cutter mp4 a.mov b.mov                # several files at once
cutter mp4 video.mov --max-size 1280  # smaller resolution
cutter mp4 video.mov --crf 28         # smaller file, lower quality (default 23)
cutter mp4 video.mov --no-audio       # for background videos
```

The longest side is limited to 1920 px, metadata (such as GPS position) is
removed, and existing files are only overwritten with `--force`. See
`cutter mp4 --help`.

```html
<video src="video_web.mp4" controls playsinline preload="metadata"></video>
```

### FilmCraft integration

If [`filmcraft-cli`](https://github.com/storytold/filmcraft) is on your PATH
(FilmCraft 0.21+), cutter can build a `.fcproj` project whose timeline already
contains only the speech segments, instead of rendering a new video:

```bash
# creates video_cut.fcproj next to the input
cutter video.mp4 --filmcraft

# custom project path
cutter video.mp4 --filmcraft --filmcraft-project my_cut.fcproj

# show the filmcraft-cli commands without running them
cutter video.mp4 --filmcraft --dry-run
```

Open the project in FilmCraft to fine-tune the cut, or export it headlessly:

```bash
filmcraft-cli --project my_cut.fcproj export out.mp4
```

An existing project is never overwritten.

You can also send the cut straight into a running FilmCraft app. Start it with a
control channel (see its `--help`) and run:

```bash
FILMCRAFT_CONTROL_TOKEN=<token> cutter video.mp4 --filmcraft-bridge 127.0.0.1:9876
```

This imports the media and adds a new cut sequence to the open project – the
project file itself is not overwritten. `filmcraft-cli` must be installed and the
same `FILMCRAFT_CONTROL_TOKEN` must be set in the environment.

The helper `scripts/filmcraft-cut.sh` (installed as `filmcraft-cut`) does both
steps for you: it starts FilmCraft with a control channel when it is not running,
then sends the cut.

```bash
filmcraft-cut video.mp4
# or with a custom port / token
FILMCRAFT_CONTROL_PORT=9877 filmcraft-cut video.mp4 -t -30
```

If FilmCraft is already running without a control channel, the helper asks you
to quit it first.

### Final Cut Pro extension

`fcp/` contains a Workflow Extension: a panel inside Final Cut Pro that removes
silence from a clip. It does not need ffmpeg and does not re-encode; the result
is an FCPXML project that refers to the original media.

```bash
fcp/build.sh --install   # builds and installs to ~/Applications
```

Restart Final Cut Pro and open **Window > Extensions > Cutter**. Select a clip or a range in
the timeline and move the pointer over the panel. Cutter sends **⌘C** to Final
Cut and reads the selection, which replaces the clipboard. This needs permission
under System Settings > Privacy & Security > Accessibility (press **Use
Timeline Selection** once to request it; an ad-hoc signed rebuild needs it
again). It reads Final Cut's private clipboard format, so an update of Final Cut
may break it. You can also drag a clip from
the browser onto the panel. Adjust the sliders, then drag the result back onto
an event (or use **Open in Final Cut** / **Save FCPXML…**).

#### Hotkey

`fcp/hotkey.sh` installs a menu bar app. Select a clip or range in the timeline
and press **⌃⌥C**. By default the silence is ripple-deleted from that timeline
with Final Cut's own commands, after making a project snapshot; hold **Esc** to
stop. Turn off **Overwrite timeline** to get a new project instead. It needs an
English Final Cut Pro with the default keyboard shortcuts. It also
needs the Accessibility permission (to send ⌘C), replaces the clipboard, and
asks for the permission again after a rebuild. Settings are in the ✂︎ menu.

The default build is ad-hoc signed for your own Mac. Distributing it needs a
Developer ID signature (`SIGN_IDENTITY`) and notarization.

### DaVinci Resolve script

[`resolve/Cutter.py`](./resolve/Cutter.py) is a DaVinci Resolve script that
removes silence from the active timeline. It uses the `cutter` CLI for audio
analysis and builds a new timeline containing only the speech parts of the
clips on video track 1; the original media is untouched and nothing is
re-encoded.

Requirements: DaVinci Resolve (tested with Resolve 21 on macOS), `cutter` on
`PATH` (or `CUTTER_PATH`) and `ffmpeg`/`ffprobe` on `PATH`.

```bash
resolve/install.sh              # copies Cutter.py into the user's Resolve Scripts folder
resolve/install.sh --uninstall
```

Restart DaVinci Resolve and run **Workspace > Scripts > Utility > Cutter**
(available on every page). The script analyzes the active timeline with these
settings:

- **Threshold** (`-t`) – silence threshold in dBFS (default `-35`)
- **Padding** (`-p`) – padding around speech in ms (default `200`)
- **Min. pause** – pauses shorter than this are kept (default `300` ms)
- **Window** – RMS analysis window in ms (default `20`)

If timeline mark in/out (**I/O**) is set, only that range is processed. Clips
without audio (or with an unreadable media file) are kept whole, and the result
window lists any skipped clips. The new timeline is named `<name> Cutter` and
becomes the active timeline.

Only video track 1 is processed; transitions, color grades, effects and other
tracks are not copied to the new timeline.

### MCP server

`cutter --mcp` starts a [Model Context Protocol](https://modelcontextprotocol.io)
server on stdio, so AI clients can call cutter directly. It exposes two tools:

- `detect_silence` – analyze a file and return the speech ranges as JSON
- `cut_silence` – render a cleaned video, or build a FilmCraft project when a
  `project` path is passed

Claude Desktop (`claude_desktop_config.json`):

```json
{
  "mcpServers": {
    "cutter": { "command": "cutter", "args": ["--mcp"] }
  }
}
```

Claude Code:

```bash
claude mcp add cutter -- cutter --mcp
```

Codex (`~/.codex/config.toml`):

```toml
[mcp_servers.cutter]
command = "cutter"
args = ["--mcp"]
```

If `cutter` is not on the client's PATH, use the absolute path
(`/opt/homebrew/bin/cutter`).

### Options

| Option | Default | Description |
|---|---|---|
| `input` | – | input video |
| `-o, --output` | `<name>_cut.<ext>` | output file |
| `-t, --threshold` | `-35` | silence threshold in dBFS |
| `-p, --padding` | `200` | padding around speech start/end (ms) |
| `--window` | `20` | RMS window length (ms) |
| `--min-silence` | `300` | pauses shorter than this are not cut (ms) |
| `--copy` | off | stream-copy mode (fast, but cuts only at keyframes) |
| `--filmcraft` | off | build a FilmCraft `.fcproj` project instead of rendering |
| `--filmcraft-project` | `<name>_cut.fcproj` | FilmCraft project path (requires `--filmcraft`) |
| `--filmcraft-bridge` | off | add the cut sequence to a running FilmCraft app (`host:port`, implies `--filmcraft`) |
| `--no-hw` | off | don't use the hardware encoder (`h264_videotoolbox`) |
| `--dry-run` | off | show the cuts and `filter_complex`, don't render |
| `--ranges-json` | off | print the detected speech ranges as JSON and exit |
| `--mcp` | off | run as an MCP server on stdio (no input file needed) |
| `--keep-temp` | off | keep the temporary wav file |

## How it works

1. **Audio extraction** – FFmpeg produces a temporary 16 kHz mono WAV (`-vn -ac 1 -ar 16000`).
2. **Windowing and RMS** – the WAV is read in 20 ms blocks; each block's
   root-mean-square is converted to decibels.
3. **Silence detection** – a block counts as speech when it is louder than the threshold.
4. **Padding and merging** – padding is added before and after speech blocks, and
   adjacent blocks are merged into time ranges.
5. **Cutting** – a `filter_complex` graph is generated (`trim`/`atrim` + `concat`) and the
   video is re-encoded. On macOS the `h264_videotoolbox` hardware encoder is used
   (falling back to libx264 on error). With `--filmcraft`, the segments are placed on a
   FilmCraft timeline through `filmcraft-cli` instead.

The temporary WAV is deleted automatically when the run finishes.
