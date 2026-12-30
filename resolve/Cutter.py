#!/usr/bin/env python3
"""Cutter for DaVinci Resolve.

Analyzes the clips on the first video track of the current timeline and builds
a new timeline containing only the speech parts. Audio analysis is done by the
cutter command line tool, so cutter and ffmpeg must be installed.

Install with resolve/install.sh and run it from
Workspace > Scripts > Utility > Cutter.
"""

import json
import os
import re
import shutil
import subprocess
import sys

DEFAULT_SETTINGS = {
    "threshold": -35.0,
    "padding": 200.0,
    "min_silence": 300.0,
    "window": 20.0,
}

WINDOW_ID = "ee.cutter.resolve.window"


class CutterError(RuntimeError):
    pass


def script_directory():
    path = globals().get("__file__")
    if path:
        return os.path.dirname(os.path.abspath(path))
    return os.getcwd()


def find_cutter():
    env_path = os.environ.get("CUTTER_PATH")
    candidates = []
    if env_path:
        candidates.append(env_path)
    found = shutil.which("cutter")
    if found:
        candidates.append(found)
    candidates.extend([
        "/usr/local/bin/cutter",
        "/opt/homebrew/bin/cutter",
        os.path.expanduser("~/.local/bin/cutter"),
        os.path.join(script_directory(), "cutter"),
    ])
    for path in candidates:
        if path and os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    return None


def child_env():
    env = os.environ.copy()
    parts = env.get("PATH", "").split(os.pathsep) if env.get("PATH") else []
    for directory in ("/usr/local/bin", "/opt/homebrew/bin", os.path.expanduser("~/.local/bin")):
        if directory not in parts:
            parts.insert(0, directory)
    env["PATH"] = os.pathsep.join([part for part in parts if part])
    return env


def format_number(value):
    return "{:g}".format(float(value))


def run_cutter_ranges(media_path, settings):
    cutter = find_cutter()
    if not cutter:
        raise CutterError(
            "cutter CLI-d ei leitud. Paigalda cutter või sea CUTTER_PATH."
        )
    command = [
        cutter,
        media_path,
        "--ranges-json",
        "--threshold={}".format(format_number(settings.get("threshold", DEFAULT_SETTINGS["threshold"]))),
        "--padding={}".format(format_number(settings.get("padding", DEFAULT_SETTINGS["padding"]))),
        "--min-silence={}".format(format_number(settings.get("min_silence", DEFAULT_SETTINGS["min_silence"]))),
        "--window={}".format(format_number(settings.get("window", DEFAULT_SETTINGS["window"]))),
    ]
    try:
        process = subprocess.run(
            command,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            env=child_env(),
            universal_newlines=True,
        )
    except OSError as exc:
        raise CutterError("cutter CLI käivitamine ebaõnnestus: {}".format(exc))
    if process.returncode != 0:
        message = (process.stderr or process.stdout or "").strip()
        raise CutterError(message or "cutter lõpetas veaga ({}).".format(process.returncode))
    try:
        data = json.loads(process.stdout)
    except ValueError:
        raise CutterError("cutter tagastas vigased andmed.")
    ranges = []
    for item in data.get("ranges") or []:
        if isinstance(item, (list, tuple)) and len(item) >= 2:
            ranges.append((float(item[0]), float(item[1])))
    return ranges, float(data.get("duration") or 0.0)


def parse_fps(value):
    if value is None:
        return None
    text = str(value).strip().replace(",", ".")
    match = re.search(r"\d+(?:\.\d+)?", text)
    if not match:
        return None
    try:
        number = float(match.group(0))
    except ValueError:
        return None
    return number if number > 0 else None


def source_fps(media_pool_item, project):
    for key in ("FPS", "Frame Rate", "Video Rate"):
        try:
            fps = parse_fps(media_pool_item.GetClipProperty(key))
        except Exception:
            fps = None
        if fps:
            return fps
    try:
        properties = media_pool_item.GetClipProperty() or {}
        if isinstance(properties, dict):
            for key in ("FPS", "Frame Rate", "Video Rate"):
                fps = parse_fps(properties.get(key))
                if fps:
                    return fps
    except Exception:
        pass
    try:
        fps = parse_fps(project.GetSetting("timelineFrameRate"))
        if fps:
            return fps
    except Exception:
        pass
    return 24.0


def maybe_int(value):
    if value is None:
        return None
    try:
        return int(round(float(value)))
    except (TypeError, ValueError):
        return None


def source_bounds(item):
    try:
        start = int(round(float(item.GetSourceStartFrame())))
        end = int(round(float(item.GetSourceEndFrame())))
    except Exception:
        return None
    duration = 0
    try:
        duration = int(round(float(item.GetDuration())))
    except Exception:
        pass
    if duration > 0:
        if end - start + 1 == duration:
            return start, end
        if end - start == duration:
            return start, end - 1
    return start, end


def ranges_to_source_frames(ranges, fps, source_start, source_end):
    segments = []
    for start_seconds, end_seconds in ranges:
        start = int(round(float(start_seconds) * fps))
        end = int(round(float(end_seconds) * fps)) - 1
        if end < start:
            continue
        start = max(start, source_start)
        end = min(end, source_end)
        if end < start:
            continue
        if segments and start <= segments[-1][1] + 1:
            segments[-1] = (segments[-1][0], max(segments[-1][1], end))
        else:
            segments.append((start, end))
    return segments


def timeline_mark(timeline):
    try:
        marks = timeline.GetMarkInOut() or {}
    except Exception:
        return None, None
    mark = marks.get("video") or marks.get("audio")
    if not isinstance(mark, dict):
        return None, None
    mark_in = maybe_int(mark.get("in"))
    mark_out = maybe_int(mark.get("out"))
    if mark_in is None or mark_out is None:
        return None, None
    if mark_out < mark_in:
        mark_in, mark_out = mark_out, mark_in

    timeline_start = 0
    timeline_end = None
    try:
        timeline_start = int(round(float(timeline.GetStartFrame())))
    except Exception:
        pass
    try:
        timeline_end = int(round(float(timeline.GetEndFrame())))
    except Exception:
        pass
    if timeline_start == 0:
        return mark_in, mark_out

    def fits(start, end):
        if timeline_end is None:
            return start >= timeline_start - 1
        return start >= timeline_start - 1 and end <= timeline_end + 1

    relative = (mark_in + timeline_start, mark_out + timeline_start)
    if fits(relative[0], relative[1]):
        return relative
    absolute = (mark_in, mark_out)
    if fits(absolute[0], absolute[1]):
        return absolute
    return relative


def trim_to_mark(item, source_start, source_end, mark_in, mark_out):
    if mark_in is None or mark_out is None:
        return source_start, source_end
    try:
        timeline_start = int(round(float(item.GetStart())))
        duration = int(round(float(item.GetDuration())))
    except Exception:
        return source_start, source_end
    if duration <= 0:
        return source_start, source_end
    timeline_end = timeline_start + duration - 1
    start_at = max(timeline_start, mark_in)
    end_at = min(timeline_end, mark_out)
    if end_at < start_at:
        return None
    source_length = source_end - source_start + 1
    if source_length <= 0:
        return None
    offset_start = start_at - timeline_start
    offset_end = end_at - timeline_start
    if source_length == duration:
        return source_start + offset_start, source_start + offset_end
    ratio = float(source_length - 1) / float(duration - 1) if duration > 1 else 0.0
    return (
        source_start + int(round(offset_start * ratio)),
        source_start + int(round(offset_end * ratio)),
    )


def clip_property(media_pool_item, key):
    try:
        value = media_pool_item.GetClipProperty(key)
    except Exception:
        return ""
    return value.strip() if isinstance(value, str) else ""


def item_name(item):
    try:
        name = item.GetName()
        if name:
            return name
    except Exception:
        pass
    try:
        media_pool_item = item.GetMediaPoolItem()
        if media_pool_item:
            return media_pool_item.GetName()
    except Exception:
        pass
    return "klipp"


def unique_timeline_name(project, base):
    names = set()
    try:
        count = int(project.GetTimelineCount())
        for index in range(1, count + 1):
            existing = project.GetTimelineByIndex(index)
            if existing:
                names.add(existing.GetName())
    except Exception:
        pass
    if base not in names:
        return base
    number = 2
    while "{} {}".format(base, number) in names:
        number += 1
    return "{} {}".format(base, number)


def copy_timeline_settings(old_timeline, new_timeline):
    for key in (
        "timelineFrameRate",
        "timelineResolutionWidth",
        "timelineResolutionHeight",
        "timelineColorSpace",
    ):
        try:
            value = old_timeline.GetSetting(key)
        except Exception:
            continue
        if value:
            try:
                new_timeline.SetSetting(key, value)
            except Exception:
                pass


def plan_timeline(project, timeline, settings, progress=None):
    if not find_cutter():
        raise CutterError("cutter CLI-d ei leitud. Paigalda cutter või sea CUTTER_PATH.")
    try:
        video_tracks = int(timeline.GetTrackCount("video"))
    except Exception:
        video_tracks = 0
    if video_tracks < 1:
        raise CutterError("Timeline'il pole videoradu.")
    items = timeline.GetItemListInTrack("video", 1) or []
    if not items:
        raise CutterError("Videorajal 1 pole ühtegi klippi.")
    items = sorted(items, key=lambda item: item.GetStart())

    mark_in, mark_out = timeline_mark(timeline)
    cache = {}
    plan = []
    notes = []
    source_seconds = 0.0
    kept_seconds = 0.0
    clips = 0

    for index, item in enumerate(items, 1):
        if progress:
            progress("Analüüsin klippi {}/{}…".format(index, len(items)))
        name = item_name(item)
        media_pool_item = item.GetMediaPoolItem()
        if not media_pool_item:
            notes.append("{}: pole meediafailiga klipp (jätsin vahele).".format(name))
            continue
        bounds = source_bounds(item)
        if not bounds:
            notes.append("{}: allika ajapiirid puuduvad (jätsin vahele).".format(name))
            continue
        source_start, source_end = bounds
        trimmed = trim_to_mark(item, source_start, source_end, mark_in, mark_out)
        if trimmed is None:
            notes.append("{}: jääb I/O vahemikust välja.".format(name))
            continue
        source_start, source_end = trimmed
        if source_end < source_start:
            notes.append("{}: I/O vahemik ei jää klipi sisse.".format(name))
            continue

        fps = source_fps(media_pool_item, project)
        clips += 1
        source_seconds += float(source_end - source_start + 1) / fps

        path = clip_property(media_pool_item, "File Path")
        kept = None
        if path and os.path.isfile(path):
            if path not in cache:
                try:
                    cache[path] = run_cutter_ranges(path, settings)
                except CutterError as exc:
                    cache[path] = exc
            cached = cache[path]
            if isinstance(cached, Exception):
                notes.append("{}: {} — hoidsin klipi terve.".format(name, cached))
            else:
                ranges, _duration = cached
                kept = ranges_to_source_frames(ranges, fps, source_start, source_end)
                if not kept:
                    notes.append("{}: valitud osas kõnet ei leitud.".format(name))
        else:
            notes.append(
                "{}: meediafaili ei leitud ({}) — hoidsin klipi terve.".format(name, path or "?")
            )
        if kept is None:
            kept = [(source_start, source_end)]
        for start_frame, end_frame in kept:
            plan.append({
                "media_pool_item": media_pool_item,
                "start": start_frame,
                "end": end_frame,
                "name": name,
            })
            kept_seconds += float(end_frame - start_frame + 1) / fps

    return {
        "plan": plan,
        "notes": notes,
        "clips": clips,
        "source_seconds": source_seconds,
        "kept_seconds": kept_seconds,
        "mark_in": mark_in,
        "mark_out": mark_out,
    }


def cut_timeline(project, timeline, settings, progress=None):
    planned = plan_timeline(project, timeline, settings, progress)
    plan = planned["plan"]
    if not plan:
        message = "Ühegi klippi jaoks ei jäänud vahemikke alles."
        if planned["notes"]:
            message += " " + " ".join(planned["notes"])
        raise CutterError(message)
    media_pool = project.GetMediaPool()
    if not media_pool:
        raise CutterError("Meediafond pole saadaval.")

    new_name = unique_timeline_name(project, "{} Cutter".format(timeline.GetName()))
    new_timeline = media_pool.CreateEmptyTimeline(new_name)
    if not new_timeline:
        raise CutterError("Uue timeline'i loomine ebaõnnestus (nimi: {}).".format(new_name))
    copy_timeline_settings(timeline, new_timeline)
    if not project.SetCurrentTimeline(new_timeline):
        raise CutterError("Uue timeline'i aktiivseks seadmine ebaõnnestus.")

    for segment in plan:
        clip_info = {
            "mediaPoolItem": segment["media_pool_item"],
            "startFrame": segment["start"],
            "endFrame": segment["end"],
        }
        appended = media_pool.AppendToTimeline([clip_info])
        if not appended:
            raise CutterError(
                "Klipi {} lisamine timeline'ile ebaõnnestus.".format(segment["name"])
            )

    return {
        "name": new_name,
        "clips": planned["clips"],
        "segments": len(plan),
        "source_seconds": planned["source_seconds"],
        "kept_seconds": planned["kept_seconds"],
        "notes": planned["notes"],
    }


def read_settings(window):
    settings = dict(DEFAULT_SETTINGS)
    fields = (
        ("threshold", "Lävi (dB)"),
        ("padding", "Varu (ms)"),
        ("min_silence", "Min. paus (ms)"),
        ("window", "Aken (ms)"),
    )
    for key, label in fields:
        try:
            text = window.Find(key).Text.strip().replace(",", ".")
        except Exception:
            raise CutterError("{} väärtust ei õnnestunud lugeda.".format(label))
        try:
            settings[key] = float(text)
        except ValueError:
            raise CutterError("{} peab olema arv.".format(label))
    if settings["window"] <= 0:
        raise CutterError("Aken peab olema suurem kui 0.")
    if settings["padding"] < 0 or settings["min_silence"] < 0:
        raise CutterError("Varu ja min. paus ei tohi olla negatiivsed.")
    return settings


def show_window(resolve_obj, fusion_obj, bmd_obj):
    ui = fusion_obj.UIManager
    existing = ui.FindWindow(WINDOW_ID)
    if existing:
        existing.Show()
        existing.Raise()
        return

    dispatcher = bmd_obj.UIDispatcher(ui)
    window = dispatcher.AddWindow(
        {
            "ID": WINDOW_ID,
            "Geometry": [220, 160, 520, 500],
            "WindowTitle": "Cutter – eemalda vaikus",
        },
        ui.VGroup([
            ui.Label({"Text": "<b>Cutter — eemalda videost vaikus</b>", "Weight": 0}),
            ui.Label({
                "Text": "Analüüsib aktiivse timeline'i esimese videoraja klippe ja loob uue timeline'i, kus on alles ainult kõne.",
                "WordWrap": True,
                "Weight": 0,
            }),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Lävi (dB):", "Weight": 1}),
                ui.LineEdit({"ID": "threshold", "Text": "-35", "Weight": 1}),
            ]),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Varu (ms):", "Weight": 1}),
                ui.LineEdit({"ID": "padding", "Text": "200", "Weight": 1}),
            ]),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Min. paus (ms):", "Weight": 1}),
                ui.LineEdit({"ID": "min_silence", "Text": "300", "Weight": 1}),
            ]),
            ui.HGroup({"Weight": 0}, [
                ui.Label({"Text": "Aken (ms):", "Weight": 1}),
                ui.LineEdit({"ID": "window", "Text": "20", "Weight": 1}),
            ]),
            ui.Label({"ID": "info", "Text": "", "WordWrap": True, "Weight": 0}),
            ui.TextEdit({"ID": "log", "Text": "Valmis.", "ReadOnly": True, "Weight": 1}),
            ui.HGroup({"Weight": 0}, [
                ui.Button({"ID": "cut", "Text": "Tee lõik"}),
                ui.Button({"ID": "close", "Text": "Sulge"}),
            ]),
        ]),
    )

    def refresh_info():
        try:
            project = resolve_obj.GetProjectManager().GetCurrentProject()
            timeline = project.GetCurrentTimeline() if project else None
        except Exception:
            timeline = None
        if not timeline:
            window.Find("info").Text = "Aktiivset timeline'i pole."
            return
        try:
            track_count = int(timeline.GetTrackCount("video"))
            clips = len(timeline.GetItemListInTrack("video", 1) or []) if track_count else 0
        except Exception:
            clips = 0
        mark_in, mark_out = timeline_mark(timeline)
        text = "Aktiivne timeline: {} (videorajal 1: {} klippi)".format(
            timeline.GetName(), clips
        )
        if mark_in is not None and mark_out is not None:
            text += "\nKasutan I/O märgitud vahemikku: {}–{}".format(mark_in, mark_out)
        window.Find("info").Text = text

    def on_close(_event):
        dispatcher.ExitLoop()

    def on_cut(_event):
        log = window.Find("log")
        log.PlainText = "Alustan…"
        try:
            window.Update()
        except Exception:
            pass
        try:
            project = resolve_obj.GetProjectManager().GetCurrentProject()
            if not project:
                raise CutterError("Ühtegi projekti pole avatud.")
            timeline = project.GetCurrentTimeline()
            if not timeline:
                raise CutterError("Aktiivset timeline'i pole.")
            settings = read_settings(window)

            def progress(message):
                log.PlainText = message
                try:
                    window.Update()
                except Exception:
                    pass

            summary = cut_timeline(project, timeline, settings, progress=progress)
            lines = [
                "Valmis! Loodi uus timeline: {}".format(summary["name"]),
                "Klippe: {}, segmente: {}".format(summary["clips"], summary["segments"]),
                "Kestus: {:.2f} s → {:.2f} s (eemaldatud {:.2f} s)".format(
                    summary["source_seconds"],
                    summary["kept_seconds"],
                    max(0.0, summary["source_seconds"] - summary["kept_seconds"]),
                ),
            ]
            if summary["notes"]:
                lines.append("")
                lines.append("Märkused:")
                lines.extend("• " + note for note in summary["notes"])
            text = "\n".join(lines)
            log.PlainText = text
            print(text)
            refresh_info()
        except Exception as exc:
            log.PlainText = "Viga: {}".format(exc)

    window.On[WINDOW_ID].Close = on_close
    window.On["cut"].Clicked = on_cut
    window.On["close"].Clicked = on_close

    refresh_info()
    window.Show()
    dispatcher.RunLoop()


def get_resolve_obj():
    resolve_obj = globals().get("resolve")
    if resolve_obj is not None:
        return resolve_obj
    try:
        import DaVinciResolveScript as dvr
    except Exception:
        return None
    try:
        return dvr.scriptapp("Resolve")
    except Exception:
        return None


def get_fusion_obj(resolve_obj):
    fusion_obj = globals().get("fusion")
    if fusion_obj is not None:
        return fusion_obj
    try:
        return resolve_obj.Fusion()
    except Exception:
        return None


def get_bmd_obj():
    bmd_obj = globals().get("bmd")
    if bmd_obj is not None:
        return bmd_obj
    return sys.modules.get("DaVinciResolveScript") or sys.modules.get("fusionscript")


def main():
    resolve_obj = get_resolve_obj()
    if not resolve_obj:
        print("Cutter: DaVinci Resolve ei ole käivitatud või scripting ei ole lubatud.")
        return
    fusion_obj = get_fusion_obj(resolve_obj)
    bmd_obj = get_bmd_obj()
    if not fusion_obj or not bmd_obj:
        print("Cutter: UI pole saadaval. Käivita skript Resolve'is: Workspace > Scripts > Utility > Cutter.")
        return
    show_window(resolve_obj, fusion_obj, bmd_obj)


if __name__ == "__main__" or any(name in globals() for name in ("resolve", "fusion", "bmd")):
    main()
