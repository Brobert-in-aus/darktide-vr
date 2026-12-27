"""Summarise the performance of one Darktide VR session.

Input is a folder with console.log (game), viewer.log and optionally pimax.log.
Writes performance.json and performance.txt. Standard library only.

Nothing here is a per-frame time: pairs-made rates cover about 2 s, viewer
windows 120 frames (about 1.7 s at 72 Hz) and Pimax lines about 1 s.
The viewer's ready/shared_ready counters belong to the old one-slot mailbox,
not to the headset picture, and are deliberately not read.
"""

from __future__ import annotations

import argparse
import datetime
import json
import re
import statistics
import sys
from pathlib import Path

CAPS = (72.0, 90.0, 120.0)
UNWORN_FPS = 20.0
SCENES = {"hub_ship": "hub", "tg_shooting_range": "shooting range"}

PAIR = re.compile(r"(\S+?)=(\S+)")
CONSOLE_TIME = re.compile(r"^(\d\d):(\d\d):(\d\d\.\d+) ")
BOUNDARY = re.compile(r"DARKTIDEVR_STEREO boundary .*captures=(\d+)/(\d+) ")
MISSION = re.compile(r"\[_start_loading\].*mission_name\(([^)]+)\)")
STATE = re.compile(r"DMF:ON_GAME_STATE_CHANGED\(\), status: (enter|exit), state: StateGameplay\s*$")
PIMAX_TIME = re.compile(r"^\[(\d\d)-(\d\d)-(\d\d) (\d\d):(\d\d):(\d\d\.\d+)\]")
PIMAX_CLIENT = re.compile(r"client darktidevr[^(]*\((\d+)\) (connected|disconnected)")
PIMAX_STATUS = re.compile(
    r"\]\[PSRV\] (\d+) \w+ rendering fps:\(a:([\d.]+),c:([\d.]+)\).*"
    r"GPU: (-?\d+)% CPU: (-?\d+)%")


def lines_of(path):
    """Complete lines only: an unterminated last line may hold a cut number."""
    if not path.is_file():
        return None
    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.split("\n")
    lines.pop()  # "" after a final newline, or the truncated tail
    return [line.rstrip("\r") for line in lines]


def percentile(values, fraction):
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    low = int(position)
    high = min(low + 1, len(ordered) - 1)
    return ordered[low] + (ordered[high] - ordered[low]) * (position - low)


def spread(values, points=(10, 50, 90)):
    if not values:
        return None
    result = {f"p{point}": round(percentile(values, point / 100), 3) for point in points}
    result["n"] = len(values)
    return result


def parse_console(lines):
    boundaries, scenes = [], []
    previous, days, mission, open_scene = None, 0, None, None
    first = last = None
    for line in lines:
        stamp = CONSOLE_TIME.match(line)
        if not stamp:
            continue
        hour, minute, second = stamp.groups()
        now = int(hour) * 3600 + int(minute) * 60 + float(second) + days * 86400
        if previous is not None and now < previous - 43200:
            days += 1
            now += 86400
        previous = last = now
        first = now if first is None else first
        if match := BOUNDARY.search(line):
            boundaries.append((now, int(match.group(2))))
        elif match := MISSION.search(line):
            mission = match.group(1)
        elif match := STATE.search(line):
            if match.group(1) == "enter":
                name = SCENES.get(mission, mission or "unknown mission")
                open_scene = {"name": name, "start": now}
            elif open_scene:
                scenes.append({**open_scene, "end": now})
                open_scene = None
    if open_scene:
        scenes.append({**open_scene, "end": last})
    return {"boundaries": boundaries, "scenes": scenes, "start": first, "end": last}


def parse_viewer(lines):
    windows, submitted, stage, clock = [], [], None, 0.0
    for line in lines:
        if line.startswith("openxr.frame_stage_timing "):
            stage = dict(PAIR.findall(line))
        elif line.startswith("openxr.live.submission_fps="):
            fields = dict(PAIR.findall(line))
            try:
                length = float(fields["interval_seconds"])
                window = {
                    "start": clock, "end": clock + length,
                    "submission_fps": float(fields["interval_submission_fps"]),
                    "new_fps": float(fields["interval_distinct_pair_fps"]),
                    "distinct": int(fields["cadence_distinct"]),
                    "repeats": int(fields["cadence_repeats"]),
                }
            except (KeyError, ValueError):
                continue
            if stage:
                try:
                    window["period_ms"] = float(stage["last_display_period_ms"])
                    window["loop_mean_ms"] = float(stage["active_loop_mean"])
                    window["loop_max_ms"] = float(stage["active_loop_max"])
                except (KeyError, ValueError):
                    pass
                stage = None
            windows.append(window)
            clock += length
        elif line.startswith("openxr.native_original_direct submitted="):
            fields = dict(PAIR.findall(line))
            if "sequence" in fields:
                submitted.append((clock, int(fields["submitted"]), int(fields["sequence"])))
    return {"windows": windows, "submitted": submitted}


def pimax_stamp(line):
    match = PIMAX_TIME.match(line)
    if not match:
        return None
    year, month, day, hour, minute, second = match.groups()
    date = datetime.date(2000 + int(year), int(month), int(day))
    return date.toordinal() * 86400 + int(hour) * 3600 + int(minute) * 60 + float(second)


def parse_pimax(lines):
    status, clients, open_clients = [], [], {}
    for line in lines:
        if "rendering fps" in line:
            match = PIMAX_STATUS.search(line)
            now = pimax_stamp(line)
            if match and now is not None:
                pid, app, compositor, gpu, cpu = match.groups()
                status.append((now, int(pid), float(app), float(compositor), int(gpu), int(cpu)))
        elif "client darktidevr" in line:
            match = PIMAX_CLIENT.search(line)
            now = pimax_stamp(line)
            if not match or now is None:
                continue
            pid = int(match.group(1))
            if match.group(2) == "connected":
                open_clients[pid] = now
            elif pid in open_clients:
                clients.append({"pid": pid, "start": open_clients.pop(pid), "end": now})
    end = status[-1][0] if status else None
    clients += [{"pid": pid, "start": start, "end": end or start}
                for pid, start in open_clients.items()]
    return {"status": status, "clients": clients}


def match_client(pimax, console, utc_offset_hours):
    """Find the viewer connection of this session and local minus UTC, in seconds."""
    best = None
    for client in pimax["clients"]:
        if client["end"] - client["start"] < 20:
            continue  # smoke tests connect for well under a few seconds
        if utc_offset_hours is not None:
            offset = utc_offset_hours * 3600
        else:
            offset = round((client["start"] % 86400 - console["start"] % 86400) / 900) * 900
            offset = (offset + 43200) % 86400 - 43200
        start = (client["start"] - offset) % 86400
        lag = (start - console["start"] % 86400 + 43200) % 86400 - 43200
        length = console["end"] - console["start"]
        if -60 <= lag <= min(length, 600):
            score = abs((client["end"] - client["start"]) - (length - max(lag, 0)))
            if best is None or score <= best[0]:
                day = int((client["start"] - offset) // 86400)
                best = (score, client, offset + day * 86400, console["start"] + lag)
    if not best:
        return None
    _, client, shift, started = best
    # shift turns console seconds into Pimax local seconds.
    return {"client": client, "shift": shift, "viewer_start": started}


def viewer_anchor(console, viewer, matched):
    """Console time at which the summed viewer intervals are zero.

    The pair sequence in viewer.log is not the console capture count (they drift
    apart by hundreds of pairs), so it is not used to place the viewer.
    """
    if matched:
        return matched["viewer_start"], "the Pimax viewer connect time"
    if console and viewer:
        made = next((t for t, count in console["boundaries"] if count > 0), None)
        seen = next((w["end"] for w in viewer["windows"] if w["distinct"] > 0), None)
        if made is not None and seen is not None:
            return made - seen, "matching the first stereo window to the first captured pair (a few seconds rough)"
    if console:
        return console["start"], "assuming the viewer started with the game (weak)"
    return 0.0, "the viewer clock only"


def inside(scenes, start, end=None):
    end = start if end is None else end
    middle = (start + end) / 2
    return any(scene["start"] <= middle <= scene["end"] for scene in scenes)


def made_stats(boundaries, scenes):
    rates, idle = [], 0
    for (t0, c0), (t1, c1) in zip(boundaries, boundaries[1:]):
        if not 0 < t1 - t0 < 10 or c1 < c0:
            continue
        if not any(s["start"] <= t0 and t1 <= s["end"] for s in scenes):
            continue
        if c1 == c0:
            idle += 1
        else:
            rates.append((c1 - c0) / (t1 - t0))
    if not rates:
        return None
    return {**spread(rates), "intervals_without_pairs": idle, "resolution": "about 2 s average"}


def shown_stats(windows):
    if not windows:
        return None
    usable = [w for w in windows if w["submission_fps"] >= UNWORN_FPS]
    stereo = [w for w in usable if w["distinct"] > 0]
    timed = [w for w in stereo if "loop_max_ms" in w]
    stats = {
        "windows": len(windows),
        "windows_below_20fps": len(windows) - len(usable),
        "windows_without_stereo_pairs": len(usable) - len(stereo),
        "stereo_windows": len(stereo),
        "new_pairs_fps": spread([w["new_fps"] for w in stereo]),
        "submission_fps": spread([w["submission_fps"] for w in stereo]),
        "repeats": sum(w["repeats"] for w in stereo),
        "resolution": "120-frame window (about 2 s) average",
        "late": None,
    }
    if timed:
        ratios = [w["loop_max_ms"] / w["period_ms"] for w in timed if w["period_ms"] > 0]
        stats["late"] = {
            "windows_timed": len(ratios),
            "windows_with_gap_over_1_5_periods": sum(r > 1.5 for r in ratios),
            "windows_with_gap_about_2_periods": sum(1.7 <= r <= 2.3 for r in ratios),
            "missed_submissions_estimate": round(sum(
                max(0.0, (1000 / w["period_ms"] - w["submission_fps"]) * (w["end"] - w["start"]))
                for w in timed if w["period_ms"] > 0)),
            "loop_window_mean_ms": spread([w["loop_mean_ms"] for w in timed], (50, 95, 99)),
            "loop_window_max_ms": spread([w["loop_max_ms"] for w in timed], (50, 95, 99)),
        }
    return stats


def thrown_stats(submitted, anchor, scenes):
    pairs = thrown = seconds = 0
    for (t0, n0, s0), (t1, n1, s1) in zip(submitted, submitted[1:]):
        # The first few lines are consecutive frames, too short to give a rate.
        if t1 - t0 <= 0 or n1 <= n0 or s1 - s0 < n1 - n0:
            continue
        if scenes is not None and not (inside(scenes, anchor + t0) and inside(scenes, anchor + t1)):
            continue
        pairs += s1 - s0
        thrown += (s1 - s0) - (n1 - n0)
        seconds += t1 - t0
    if not seconds:
        return None
    return {"per_second": round(thrown / seconds, 2), "fraction_of_made": round(thrown / pairs, 4),
            "pairs_thrown": thrown, "over_seconds": round(seconds, 1),
            "resolution": "one line per 600 submitted pairs"}


def pimax_stats(rows):
    if not rows:
        return None
    return {
        "lines": len(rows),
        "gpu_percent": spread([r[4] for r in rows if r[4] >= 0]),
        "cpu_percent": spread([r[5] for r in rows if r[5] >= 0]),
        "headset_hz": spread([r[3] for r in rows if r[3] > 0]),
        "app_fps": spread([r[2] for r in rows if r[2] > 0]),
        "resolution": "about 1 s average",
    }


def verdict(made, pimax, headset_hz):
    if not made:
        return "unknown", "no pairs-made data"
    median, low = made["p50"], made["p10"]
    gpu = ((pimax or {}).get("gpu_percent") or {}).get("p50")
    caps = sorted(set(CAPS) | ({float(round(headset_hz))} if headset_hz else set()))
    cap = next((c for c in caps if abs(median - c) <= c * 0.02 and low >= c * 0.95), None)
    flat = f"pairs made flat at {cap:g}/s" if cap else f"pairs made p10 {low:.1f}, median {median:.1f}/s"
    if gpu is None:
        return "unknown", f"{flat}; no GPU load data"
    if gpu >= 90:
        return "GPU-limited", f"GPU median {gpu:g}%; {flat}"
    if gpu > 85:
        return "unknown", f"GPU median {gpu:g}% is borderline; {flat}"
    if cap:
        return "capped", f"{flat} with GPU median {gpu:g}%"
    return ("not GPU-limited (CPU or wait, unproven)",
            f"GPU median {gpu:g}%, no flat frame cap; {flat}")


def summarise(folder, utc_offset_hours=None):
    folder = Path(folder)
    raw = {name: lines_of(folder / f"{name}.log") for name in ("console", "viewer", "pimax")}
    console = parse_console(raw["console"]) if raw["console"] else None
    if console and console["start"] is None:
        console = None
    viewer = parse_viewer(raw["viewer"]) if raw["viewer"] else None
    pimax = parse_pimax(raw["pimax"]) if raw["pimax"] else None
    if not (console or viewer or pimax):
        raise ValueError(f"no usable log in {folder}")
    notes = []
    matched = match_client(pimax, console, utc_offset_hours) if pimax and console else None
    if pimax and console and not matched:
        notes.append("pimax.log: no viewer connection matches this session; not used")
    anchor, method = viewer_anchor(console, viewer, matched)
    if viewer:
        notes.append(f"viewer.log has no timestamps: time is the summed interval_seconds, "
                     f"placed by {method}")

    rows = []
    if pimax and matched:
        client, shift = matched["client"], matched["shift"]
        rows = [r for r in pimax["status"] if client["start"] <= r[0] <= client["end"]]
        own = [r for r in rows if r[1] == client["pid"]]
        rows = [(r[0] - shift, *r[1:]) for r in (own or rows)]
    elif pimax and not console:
        notes.append("pimax.log: cannot be cut to the session without console.log; not used")

    worn = "unknown"
    if viewer and viewer["windows"]:
        median = statistics.median(w["submission_fps"] for w in viewer["windows"])
        worn = "unworn" if median < UNWORN_FPS else "worn"
    elif rows:
        worn = "unworn" if statistics.median(r[2] for r in rows) < UNWORN_FPS else "worn"

    scenes = console["scenes"] if console else []
    if not scenes:
        notes.append("no gameplay scene in console.log: viewer and Pimax totals include "
                     "whatever the logs hold")

    def section(name, chosen):
        windows = []
        if viewer:
            windows = [w for w in viewer["windows"]
                       if chosen is None or inside(chosen, anchor + w["start"], anchor + w["end"])]
        made = made_stats(console["boundaries"], chosen) if console and chosen else None
        load = pimax_stats([r for r in rows if chosen is None or inside(chosen, r[0])])
        shown = shown_stats(windows)
        headset = ((load or {}).get("headset_hz") or {}).get("p50")
        periods = [w["period_ms"] for w in windows if w.get("period_ms")]
        if headset is None and periods:
            headset = 1000 / statistics.median(periods)
        if shown:
            shown["valid"] = worn != "unworn"
        if worn == "unworn":
            word, why = "unknown", "headset not worn"
        else:
            word, why = verdict(made, load, headset)
        return {
            "name": name,
            "seconds": round(sum(s["end"] - s["start"] for s in chosen), 1) if chosen else None,
            "pairs_made_per_second": made,
            "shown": shown,
            "thrown_away": thrown_stats(viewer["submitted"], anchor, chosen) if viewer else None,
            "pimax": load,
            "verdict": word,
            "reason": why,
        }

    order = dict.fromkeys(s["name"] for s in scenes)
    sections = [section(name, [s for s in scenes if s["name"] == name]) for name in order]
    total = section("total", scenes or None)
    words = {s["verdict"] for s in sections}
    if len(words) > 1:
        total["verdict"], total["reason"] = "unknown", "scenes differ; read them separately"
    elif sections:
        total["verdict"], total["reason"] = sections[0]["verdict"], "every scene agrees"
    return {
        "session": worn,
        "inputs": {name: lines is not None for name, lines in raw.items()},
        "notes": notes,
        "scenes": sections,
        "total": total,
    }


def show(stats, keys=("p10", "p50", "p90")):
    return "no data" if not stats else " / ".join(f"{stats[k]:.1f}" for k in keys)


def report(result):
    text = [f"Session: {result['session']}"]
    if result["session"] == "unworn":
        text.append("HEADSET NOT WORN: viewer numbers are NOT VALID.")
    text.append("All values are averages over 1-2 s, not per-frame times. Rates: p10 / median / p90.")
    for part in result["scenes"] + [result["total"]]:
        length = f" ({part['seconds']:.0f} s, loading excluded)" if part["seconds"] else ""
        text += ["", f"[{part['name']}]{length}",
                 f"  pairs made /s       {show(part['pairs_made_per_second'])}"]
        shown = part["shown"]
        if shown:
            flag = "" if shown["valid"] else "  NOT VALID"
            text.append(f"  new pairs shown /s  {show(shown['new_pairs_fps'])}{flag}")
            text.append(f"  repeats             {shown['repeats']}  "
                        f"({shown['stereo_windows']} stereo windows, "
                        f"{shown['windows_without_stereo_pairs']} menu/flat, "
                        f"{shown['windows_below_20fps']} under 20 fps)")
            if late := shown["late"]:
                text.append(f"  late                {late['windows_with_gap_over_1_5_periods']} of "
                            f"{late['windows_timed']} windows had a gap over 1.5 periods "
                            f"({late['windows_with_gap_about_2_periods']} about 2); "
                            f"~{late['missed_submissions_estimate']} submissions missed")
                text.append(f"  viewer loop ms      window mean p50/p95/p99 "
                            f"{show(late['loop_window_mean_ms'], ('p50', 'p95', 'p99'))}; "
                            f"window max {show(late['loop_window_max_ms'], ('p50', 'p95', 'p99'))}")
        else:
            text.append("  new pairs shown /s  no data")
        thrown = part["thrown_away"]
        text.append("  thrown away /s      " + (
            f"{thrown['per_second']:.1f} ({thrown['fraction_of_made']:.0%} of made)"
            if thrown else "no data"))
        load = part["pimax"] or {}
        text.append(f"  GPU %               {show(load.get('gpu_percent'))}")
        text.append(f"  CPU % (all cores)   {show(load.get('cpu_percent'))}")
        text.append(f"  headset Hz          {show(load.get('headset_hz'))}")
        text.append(f"  verdict             {part['verdict']}: {part['reason']}")
    if result["notes"]:
        text += [""] + [f"note: {note}" for note in result["notes"]]
    return "\n".join(text) + "\n"


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("folder", type=Path)
    parser.add_argument("--out", type=Path, help="output folder (default: the input folder)")
    parser.add_argument("--utc-offset", type=float,
                        help="hours of pimax.log local time ahead of UTC (default: inferred)")
    args = parser.parse_args(argv)
    try:
        result = summarise(args.folder, args.utc_offset)
    except (OSError, ValueError) as error:
        print(f"summarize-session: {error}", file=sys.stderr)
        return 2
    out = args.out or args.folder
    out.mkdir(parents=True, exist_ok=True)
    text = report(result)
    (out / "performance.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    (out / "performance.txt").write_text(text, encoding="utf-8")
    print(text, end="")
    return 0


if __name__ == "__main__":
    sys.exit(main())
