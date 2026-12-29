"""Synthetic-log tests for tools/unattended/summarize-session.py."""

import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "summarize_session", ROOT / "tools/unattended/summarize-session.py")
tool = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(tool)

START = 22 * 3600  # console log, UTC
LOCAL = 2 * 3600   # Pimax log is local time


def clock(seconds):
    return f"{int(seconds // 3600) % 24:02}:{int(seconds // 60) % 60:02}:{seconds % 60:06.3f}"


def console_log(rate):
    lines = [f"{clock(START)} [Application] STARTUP",
             f"{clock(START + 5)} [Lua] INFO [StateLoading] [_start_loading] "
             "needs_load_level(true), mission_name(tg_shooting_range), x",
             f"{clock(START + 10)} [Lua] DMF:ON_GAME_STATE_CHANGED(), status: enter, "
             "state: StateGameplay"]
    pairs = 0
    for second in range(10, 71, 2):
        lines.append(f"{clock(START + second)} [Lua] [MOD][darktidevr][INFO] DARKTIDEVR_STEREO "
                     f"boundary arms=0 transitions=0 captures={pairs}/{pairs} pose=0/0")
        pairs += int(rate * 2)
    lines.append(f"{clock(START + 71)} [Lua] DMF:ON_GAME_STATE_CHANGED(), status: exit, "
                 "state: StateGameplay")
    return "\n".join(lines) + "\n"


def viewer_log(shown, submission=72.0, gap=28.0):
    lines = []
    for index in range(36):  # 72 s
        stereo = 120 if index >= 5 else 0
        lines.append("openxr.frame_stage_timing clock=steady last_display_period_ms=13.8889 "
                     f"active_loop_mean=14 active_loop_max={gap if stereo else 15}")
        lines.append(
            f"openxr.live.submission_fps=70 fresh_pair_fps=1 interval_seconds=2 "
            f"interval_submission_fps={submission} "
            f"interval_distinct_pair_fps={shown if stereo else 0} "
            f"cadence_distinct={stereo} cadence_repeats=0 shared_ready=55")
        if stereo and index % 5 == 0:
            done = (index - 4) * 100
            lines.append(f"openxr.native_original_direct submitted={done} "
                         f"sequence={int(done * 1.25)}")
    return "\n".join(lines) + "\n"


def pimax_log(gpu, app=72.0):
    def line(seconds, text):
        return f"[26-12-28 {clock(seconds + LOCAL)}][1][info][PSRV] {text}"

    def status(seconds, pid, load, rate):
        return line(seconds, f"{pid} Normal rendering fps:(a:{rate},c:72.000000) "
                             f"Missed:(a:0,c:0,bl:0) GPU: {load}% CPU: 25%")

    lines = [status(START - 600, 0, 3, 0), line(START + 1, "client darktidevr-xr-harness(77) connected.")]
    lines += [status(START + second, 77, gpu, app) for second in range(1, 72)]
    lines.append(status(START + 30, 5, 99, 30))  # another application in the same file
    lines.append(line(START + 73, "client darktidevr-xr-harness(77) disconnected."))
    return "\n".join(lines) + "\n"


class SummarizeSessionTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.folder = Path(temporary.name)

    def write(self, **logs):
        for name, text in logs.items():
            (self.folder / f"{name}.log").write_text(text, encoding="utf-8", newline="\n")
        return tool.summarise(self.folder)

    def test_normal(self):
        result = self.write(console=console_log(60), viewer=viewer_log(55), pimax=pimax_log(95))
        self.assertEqual(result["session"], "worn")
        [scene] = result["scenes"]
        self.assertEqual(scene["name"], "shooting range")
        self.assertEqual(scene["pairs_made_per_second"]["p50"], 60)
        self.assertEqual(scene["shown"]["new_pairs_fps"]["p50"], 55)
        self.assertEqual(scene["shown"]["repeats"], 0)
        late = scene["shown"]["late"]
        self.assertEqual(late["windows_with_gap_about_2_periods"], late["windows_timed"])
        self.assertAlmostEqual(scene["thrown_away"]["per_second"], 12.5)
        self.assertEqual(scene["pimax"]["gpu_percent"]["p50"], 95)  # not the other pid
        self.assertEqual(scene["verdict"], "GPU-limited")

    def test_capped_is_not_cpu_bound(self):
        result = self.write(console=console_log(90), viewer=viewer_log(70), pimax=pimax_log(57))
        self.assertEqual(result["scenes"][0]["verdict"], "capped")
        self.assertEqual(result["total"]["verdict"], "capped")

    def test_idle_gpu_without_cap_is_unproven(self):
        result = self.write(console=console_log(63), viewer=viewer_log(60), pimax=pimax_log(57))
        self.assertEqual(result["scenes"][0]["verdict"],
                         "not GPU-limited (CPU or wait, unproven)")

    def test_unworn(self):
        result = self.write(console=console_log(90), viewer=viewer_log(5, submission=10),
                            pimax=pimax_log(20, app=10))
        self.assertEqual(result["session"], "unworn")
        self.assertEqual(result["total"]["verdict"], "unknown")
        self.assertFalse(result["total"]["shown"]["valid"])
        self.assertIn("NOT VALID", tool.report(result))

    def test_missing_files(self):
        result = self.write(console=console_log(90))
        self.assertEqual(result["scenes"][0]["pairs_made_per_second"]["p50"], 90)
        self.assertIsNone(result["total"]["shown"])
        self.assertEqual(result["total"]["verdict"], "unknown")
        (self.folder / "console.log").unlink()
        result = self.write(viewer=viewer_log(70))
        self.assertEqual(result["scenes"], [])
        self.assertIsNone(result["total"]["pairs_made_per_second"])
        self.assertEqual(result["total"]["shown"]["new_pairs_fps"]["p50"], 70)
        (self.folder / "viewer.log").unlink()
        with self.assertRaises(ValueError):
            tool.summarise(self.folder)

    def test_truncated_last_line_is_ignored(self):
        cut = f"{clock(START + 71)} [Lua] x DARKTIDEVR_STEREO boundary captures=5400/54 "
        result = self.write(
            console=console_log(90) + cut,
            viewer=viewer_log(70) + "openxr.live.submission_fps=70 interval_seconds=2 "
                                    "interval_submission_fps=7",
            pimax=pimax_log(57) + "[26-12-28 00:01:1")
        self.assertEqual(result["scenes"][0]["pairs_made_per_second"]["p10"], 90)
        self.assertEqual(result["total"]["shown"]["windows_below_20fps"], 0)

    def test_command_writes_reports(self):
        self.write(console=console_log(90), viewer=viewer_log(70), pimax=pimax_log(57))
        out = self.folder / "out"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(tool.main([str(self.folder), "--out", str(out)]), 0)
        self.assertEqual(json.loads((out / "performance.json").read_text())["session"], "worn")
        self.assertTrue((out / "performance.txt").is_file())


if __name__ == "__main__":
    unittest.main()
