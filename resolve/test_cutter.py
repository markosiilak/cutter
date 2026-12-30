#!/usr/bin/env python3
"""Tests for the DaVinci Resolve Cutter script."""

import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import Cutter  # noqa: E402


class FakeMediaPoolItem:
    def __init__(self, path, fps=10.0):
        self.path = path
        self.fps = fps

    def GetClipProperty(self, key=None):
        properties = {"File Path": self.path, "FPS": str(self.fps)}
        if key is None:
            return properties
        return properties.get(key, "")

    def GetName(self):
        return os.path.basename(self.path)


class FakeItem:
    def __init__(self, media_pool_item, source_start, source_end, duration, timeline_start=0, name="clip"):
        self.media_pool_item = media_pool_item
        self.source_start = source_start
        self.source_end = source_end
        self.duration = duration
        self.timeline_start = timeline_start
        self.name = name

    def GetName(self):
        return self.name

    def GetMediaPoolItem(self):
        return self.media_pool_item

    def GetSourceStartFrame(self):
        return self.source_start

    def GetSourceEndFrame(self):
        return self.source_end

    def GetDuration(self):
        return self.duration

    def GetStart(self):
        return self.timeline_start


class FakeTimeline:
    def __init__(self, name="Timeline 1", items=None, marks=None, start_frame=0, end_frame=None):
        self.name = name
        self.items = items or []
        self.marks = marks or {}
        self.start_frame = start_frame
        self.end_frame = end_frame

    def GetName(self):
        return self.name

    def GetTrackCount(self, track_type):
        return 1

    def GetItemListInTrack(self, track_type, index):
        return self.items

    def GetMarkInOut(self):
        return self.marks

    def GetStartFrame(self):
        return self.start_frame

    def GetEndFrame(self):
        if self.end_frame is None:
            raise RuntimeError("no end frame")
        return self.end_frame

    def GetSetting(self, key):
        return None

    def SetSetting(self, key, value):
        return True


class FakeMediaPool:
    def __init__(self):
        self.created = []
        self.appended = []

    def CreateEmptyTimeline(self, name):
        self.created.append(name)
        return FakeTimeline(name=name)

    def AppendToTimeline(self, clip_infos):
        self.appended.extend(clip_infos)
        return [object()]


class FakeProject:
    def __init__(self, timeline):
        self.timeline = timeline
        self.media_pool = FakeMediaPool()
        self.current_timeline = timeline

    def GetMediaPool(self):
        return self.media_pool

    def GetTimelineCount(self):
        return 1

    def GetTimelineByIndex(self, index):
        return self.timeline

    def SetCurrentTimeline(self, timeline):
        self.current_timeline = timeline
        return True

    def GetSetting(self, key):
        return "10" if key == "timelineFrameRate" else ""


class CutterTests(unittest.TestCase):
    def test_script_directory_without_dunder_file(self):
        original = Cutter.__dict__.pop("__file__", None)
        try:
            self.assertTrue(os.path.isdir(Cutter.script_directory()))
        finally:
            if original is not None:
                Cutter.__file__ = original

    def test_parse_fps(self):
        self.assertEqual(Cutter.parse_fps("29.97 DF"), 29.97)
        self.assertEqual(Cutter.parse_fps("24"), 24.0)
        self.assertEqual(Cutter.parse_fps("25,00"), 25.0)
        self.assertIsNone(Cutter.parse_fps(""))
        self.assertIsNone(Cutter.parse_fps("not a rate"))

    def test_ranges_to_source_frames(self):
        self.assertEqual(
            Cutter.ranges_to_source_frames([(0.2, 0.5), (1.0, 1.5)], 10.0, 0, 100),
            [(2, 4), (10, 14)],
        )
        self.assertEqual(
            Cutter.ranges_to_source_frames([(0.2, 0.5)], 10.0, 3, 4),
            [(3, 4)],
        )
        self.assertEqual(
            Cutter.ranges_to_source_frames([(0.0, 0.1), (0.1, 0.2)], 10.0, 0, 99),
            [(0, 1)],
        )

    def test_source_bounds_inclusive_and_exclusive(self):
        self.assertEqual(Cutter.source_bounds(FakeItem(None, 10, 33, 24)), (10, 33))
        self.assertEqual(Cutter.source_bounds(FakeItem(None, 10, 34, 24)), (10, 33))

    def test_marks_are_relative_to_timeline_start(self):
        item = FakeItem(None, 0, 9, 10, timeline_start=256744)
        timeline = FakeTimeline(
            marks={"video": {"in": 40744, "out": 40753}},
            start_frame=216000,
            end_frame=292836,
        )
        mark_in, mark_out = Cutter.timeline_mark(timeline)
        self.assertEqual((mark_in, mark_out), (256744, 256753))
        self.assertEqual(Cutter.trim_to_mark(item, 0, 9, mark_in, mark_out), (0, 9))

    def test_trim_to_mark(self):
        class MarkItem(FakeItem):
            def __init__(self):
                FakeItem.__init__(self, None, 0, 19, 20, timeline_start=10)

        item = MarkItem()
        self.assertEqual(Cutter.trim_to_mark(item, 0, 19, 12, 17), (2, 7))
        self.assertEqual(Cutter.trim_to_mark(item, 0, 19, 10, 29), (0, 19))
        self.assertIsNone(Cutter.trim_to_mark(item, 0, 19, 30, 40))

    def test_cut_timeline_appends_kept_segments(self):
        path = os.path.abspath(__file__)
        media = FakeMediaPoolItem(path, fps=10.0)
        items = [
            FakeItem(media, 0, 19, 20, timeline_start=0, name="first"),
            FakeItem(media, 5, 14, 10, timeline_start=20, name="second"),
        ]
        timeline = FakeTimeline(name="Demo", items=items)
        project = FakeProject(timeline)
        original = Cutter.run_cutter_ranges
        original_find = Cutter.find_cutter
        Cutter.run_cutter_ranges = lambda media_path, settings: ([(0.2, 0.5), (1.0, 1.5)], 2.0)
        Cutter.find_cutter = lambda: "/usr/local/bin/cutter"
        try:
            summary = Cutter.cut_timeline(project, timeline, Cutter.DEFAULT_SETTINGS)
        finally:
            Cutter.run_cutter_ranges = original
            Cutter.find_cutter = original_find

        self.assertEqual(project.media_pool.created, ["Demo Cutter"])
        appended = [(c["startFrame"], c["endFrame"]) for c in project.media_pool.appended]
        self.assertEqual(appended, [(2, 4), (10, 14), (10, 14)])
        self.assertEqual(summary["segments"], 3)
        self.assertAlmostEqual(summary["source_seconds"], 3.0)
        self.assertAlmostEqual(summary["kept_seconds"], 1.3)

    def test_cut_timeline_keeps_clip_whole_when_analysis_fails(self):
        path = os.path.abspath(__file__)
        media = FakeMediaPoolItem(path, fps=10.0)
        items = [FakeItem(media, 5, 14, 10, timeline_start=0, name="clip")]
        timeline = FakeTimeline(name="Demo", items=items)
        project = FakeProject(timeline)
        original = Cutter.run_cutter_ranges
        original_find = Cutter.find_cutter

        def fail(media_path, settings):
            raise Cutter.CutterError("no audio")

        Cutter.run_cutter_ranges = fail
        Cutter.find_cutter = lambda: "/usr/local/bin/cutter"
        try:
            summary = Cutter.cut_timeline(project, timeline, Cutter.DEFAULT_SETTINGS)
        finally:
            Cutter.run_cutter_ranges = original
            Cutter.find_cutter = original_find

        appended = [(c["startFrame"], c["endFrame"]) for c in project.media_pool.appended]
        self.assertEqual(appended, [(5, 14)])
        self.assertEqual(len(summary["notes"]), 1)

    def test_cut_timeline_uses_mark_in_out(self):
        path = os.path.abspath(__file__)
        media = FakeMediaPoolItem(path, fps=10.0)
        items = [FakeItem(media, 0, 19, 20, timeline_start=0, name="clip")]
        timeline = FakeTimeline(
            name="Demo",
            items=items,
            marks={"video": {"in": 5, "out": 14}},
        )
        project = FakeProject(timeline)
        original = Cutter.run_cutter_ranges
        original_find = Cutter.find_cutter
        Cutter.run_cutter_ranges = lambda media_path, settings: ([(0.2, 0.5), (1.0, 1.5)], 2.0)
        Cutter.find_cutter = lambda: "/usr/local/bin/cutter"
        try:
            Cutter.cut_timeline(project, timeline, Cutter.DEFAULT_SETTINGS)
        finally:
            Cutter.run_cutter_ranges = original
            Cutter.find_cutter = original_find

        appended = [(c["startFrame"], c["endFrame"]) for c in project.media_pool.appended]
        self.assertEqual(appended, [(10, 14)])


if __name__ == "__main__":
    unittest.main()
