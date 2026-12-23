#!/usr/bin/env python3
"""Record the fictional scenes of both languages as continuous video and convert them to GIFs.

usage: python3 scripts/media/render.py [--publish] [file ...]     (files as listed in shots.json)
       python3 scripts/media/render.py --publish-only
Uses part of the built-in display, but neither the mouse nor the keyboard.
"""
import argparse
import datetime
import hashlib
import json
import os
import shutil
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

import media as m

WORK = m.WORK / "render"
STAGE_DELAY = 0.6
# USR1 expands the panel; the reply opens one second later.
EXPAND_AT = 0.9
OPEN_AT = EXPAND_AT + 1.0
AUTO_RETURN = 1.2
# One turn of the light around the pill's border, so looping clips do not jump.
SWEEP = 2.6
REPLY_TEXT = {"ko": "네, 서버 설정값으로 분리해 주세요.", "en": "Yes, move it to server configuration."}
BOARD_ITEMS = {
    "ko": ("리뷰 요청 3건", [("ready", "머지 가능 · 검색 입력 개선", "web-app #101 · 승인 2명", 12), ("failed", "체크 실패 · 결제 재시도", "sample-app #87 · 단위 테스트", 34), ("attention", "답장 도착 · 배포 일정 확인", "#release", 58)]),
    "en": ("3 review requests", [("ready", "Mergeable · Improve search input", "web-app #101 · 2 approvals", 12), ("failed", "Checks failed · Checkout retry", "sample-app #87 · unit tests", 34), ("attention", "Reply arrived · Confirm release date", "#release", 58)]),
}
# The media app reads its saved position at launch, so only one launch at a time may set it.
launch_lock = threading.Lock()
print_lock = threading.Lock()


class Lane:
    """A strip of the display with its own backdrop. `right` is where every panel's right edge sits."""

    def __init__(self, display, left, width, right):
        self.display, self.left, self.width, self.right = display, left, width, right
        self.top = display["y"] + 100
        self.backdrop_top = display["y"] + 40
        self.backdrop = None

    def show(self, mode):
        self.hide()
        args = [m.WORK / "background", mode, self.left, self.backdrop_top, self.width, self.display["height"] - 40]
        self.backdrop = subprocess.Popen([str(a) for a in args], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(0.5)

    def hide(self):
        if self.backdrop and self.backdrop.poll() is None:
            self.backdrop.terminate()
            self.backdrop.wait(timeout=8)


class Recorder:
    """Client of recorder.swift, shared by both lanes."""

    def __init__(self):
        self.process = subprocess.Popen([str(m.WORK / "recorder")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True, bufsize=1)
        self.replies, self.changed = {}, threading.Condition()
        threading.Thread(target=self.listen, daemon=True).start()

    def listen(self):
        for line in self.process.stdout:
            kind, name, *rest = line.rstrip("\n").split(" ", 2)
            with self.changed:
                self.replies.setdefault(name, []).append((kind, rest[0] if rest else ""))
                self.changed.notify_all()

    def send(self, *fields):
        with self.changed:
            self.process.stdin.write("\t".join(str(f) for f in fields) + "\n")

    def wait(self, name, kind, seconds):
        def failed():
            return next((text for k, text in self.replies.get(name, []) if k == "failed"), None)
        with self.changed:
            self.changed.wait_for(lambda: failed() is not None or any(k == kind for k, _ in self.replies.get(name, [])), seconds)
            if failed() is not None:
                raise RuntimeError(f"recorder: {failed()}")
            found = next((text for k, text in self.replies.get(name, []) if k == kind), None)
            if found is None:
                raise RuntimeError(f"recorder: no '{kind}' in {seconds}s")
            return found

    def close(self):
        self.process.stdin.close()
        self.process.wait(timeout=8)


def backdrop_mode(shot):
    stem = Path(shot["file"]).stem
    if not stem.startswith("bg-"):
        return shot["theme"]
    mode = stem.removeprefix("bg-")
    return "doc-ko" if mode == "doc" and shot["language"] == "ko" else mode


def is_pill_only(shot):
    return shot["scene"] in ("ask", "running", "unknown", "new") or Path(shot["file"]).stem.startswith("bg-")


def plan(shot, folder):
    """Environment for the app, the moment to collapse the panel, and the clip length, in seconds from its start."""
    env = m.environment(shot) | {"AGENT_FLOAT_FAKE_REPLY_STAGE_DELAY": str(STAGE_DELAY), "AGENT_FLOAT_DEBUG_POINTER": "1"}
    scene, language = shot["scene"], shot["language"]
    if Path(shot["file"]).stem.startswith("bg-"):
        # Every status at once shows the most colors against the background.
        env |= {"AGENT_FLOAT_FAKE_SESSIONS": "7"}
        del env["AGENT_FLOAT_MEDIA_SCENE"]
        return env, None, SWEEP * 2
    if scene in ("running", "unknown"):
        return env, None, SWEEP
    if scene in ("ask", "new"):
        return env, None, SWEEP * 2
    if shot.get("board"):
        footnote, items = BOARD_ITEMS[language]
        now = datetime.datetime.now(datetime.timezone.utc)
        stamp = lambda minutes: (now - datetime.timedelta(minutes=minutes)).isoformat(timespec="milliseconds").replace("+00:00", "Z")
        (folder / "board.json").write_text(json.dumps({
            "version": 1, "generatedAt": stamp(0), "footnote": footnote,
            "items": [{"id": str(i), "level": level, "title": title, "detail": detail, "url": "https://example.com", "at": stamp(age)}
                      for i, (level, title, detail, age) in enumerate(items)],
        }, ensure_ascii=False))
        env["AGENT_FLOAT_STATUS_COMMAND"] = f"/bin/cat '{folder / 'board.json'}'"
    if scene == "mixed":
        return env, EXPAND_AT + 4.6, EXPAND_AT + 6.0

    env |= {"AGENT_FLOAT_OPEN_REPLY": "0", "AGENT_FLOAT_OPEN_REPLY_SESSION": "fake-media-target", "AGENT_FLOAT_OPEN_REPLY_NO_KEY": "1"}
    if scene == "permission":
        env["AGENT_FLOAT_OPEN_REPLY_CLOSE_AFTER"] = "3.2"
        return env, OPEN_AT + 4.6, OPEN_AT + 5.8
    pace = 0.9 if scene == "multi" else 1.0
    env |= {"AGENT_FLOAT_OPEN_REPLY_PACE": str(pace), "AGENT_FLOAT_OPEN_REPLY_SEND": "1"}
    if scene == "choice":
        env["AGENT_FLOAT_OPEN_REPLY_SELECT"] = "0"
        sent = OPEN_AT + pace * 2
    elif scene == "multi":
        env |= {"AGENT_FLOAT_OPEN_REPLY_STEPS": "0;1", "AGENT_FLOAT_OPEN_REPLY_EDIT": "0:1"}
        sent = OPEN_AT + pace * 8
    else:
        env["AGENT_FLOAT_OPEN_REPLY_TEXT"] = REPLY_TEXT[language]
        sent = OPEN_AT + pace * 2 + len(REPLY_TEXT[language]) * 0.065
    if shot["result"] == "delivered":
        collapse = sent + STAGE_DELAY * 4 + AUTO_RETURN + 1.4
    else:
        # Failures stay open; hold them long enough to read, then show what remains on the pill.
        collapse = sent + STAGE_DELAY * (2 if shot["result"] == "draft" else 4) + 3.0
    return env, collapse, collapse + (1.8 if shot["result"] == "mismatch" else 1.2)


def wait_for(log, text, seconds, process):
    deadline = time.monotonic() + seconds
    while text not in log.read_text():
        if process.poll() is not None:
            raise RuntimeError(f"app exited: {process.returncode}")
        if time.monotonic() > deadline:
            raise RuntimeError(f"not seen in time: {text}")
        time.sleep(0.02)
    return time.time()


def record(shot, lane, recorder):
    folder = WORK / shot["language"] / Path(shot["file"]).stem
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    # Clips of one set may come from different builds when only some are recorded again.
    shutil.copyfile(m.WORK / "prepared.json", folder / "prepared.json")
    lane.show(backdrop_mode(shot))
    env, collapse_at, length = plan(shot, folder)
    width, height = shot["size"]
    pill_only, on_background = is_pill_only(shot), Path(shot["file"]).stem.startswith("bg-")
    # State clips show the most room above the pill; hang it lower so the backdrop fills that room.
    top = lane.top + (20 if pill_only and not on_background else 0)
    if pill_only:
        # Record around the pill's right edge and crop once its final width is known.
        region = [lane.right - 340, top - 72, 450, 172]
    else:
        panel = 608 if shot["placement"] == "card" else 280 if shot["scene"] == "mixed" else 320
        region = [lane.right + (width - panel) // 2 - width, top - 40, width, height]
    assert lane.left <= region[0] and region[0] + region[2] <= lane.left + lane.width, f"outside the backdrop: {region}"
    # Pill clips are cropped further, so their upper limit is checked with the final crop.
    assert pill_only or region[1] >= lane.backdrop_top, f"above the backdrop: {region}"
    assert region[1] + region[3] <= lane.display["y"] + lane.display["height"], f"below the display: {region}"

    log = folder / "app.log"
    clean = {k: v for k, v in os.environ.items() if not k.startswith("AGENT_FLOAT_")}
    with launch_lock, log.open("w") as stream:
        subprocess.run([str(m.WORK / "geometry"), "anchor", str(lane.right), str(top)], check=True)
        app = subprocess.Popen([str(m.EXECUTABLE)], env=clean | env, stdout=stream, stderr=stream)
        try:
            wait_for(log, "refresh sessions=", 25, app)
        except BaseException:
            app.terminate()
            raise
    # Names are single use, so a retry never reads replies of the attempt before it.
    name, recording = f"{folder.name}-{time.monotonic_ns()}", False
    try:
        if on_background:
            wait_for(log, "new=true", 25, app)
        if shot.get("board"):
            time.sleep(1.0)
        time.sleep(0.6)
        recorder.send("start", name, folder / "raw.mov", lane.display["id"], *region, f"{app.pid},{lane.backdrop.pid}")
        recording = True
        started, begin = float(recorder.wait(name, "started", 10)), 0.0
        if shot["scene"] == "new":
            begin = max(0, wait_for(log, "new=true", 15, app) - started - 1.8)
        elif not pill_only:
            time.sleep(max(0, started + EXPAND_AT - time.time()))
            os.kill(app.pid, signal.SIGUSR1)
            time.sleep(max(0, started + collapse_at - time.time()))
            os.kill(app.pid, signal.SIGUSR2)
        time.sleep(max(0, started + begin + length + 0.3 - time.time()))
        recorder.send("stop", name)
        recording = False
        recorder.wait(name, "stopped", 15)
        expected = {"delivered": "outcome=delivered(", "draft": "terminalDraft", "mismatch": "outcome=mismatched("}[shot["result"]]
        if shot["scene"] in ("choice", "multi", "body") and expected not in log.read_text():
            raise RuntimeError(f"the simulated result never appeared: {expected}")
        crop = None
        if pill_only:
            pill = json.loads(m.output([m.WORK / "geometry", "windows", app.pid]))[0]
            zoom = 2 if on_background else 1.6
            w, h = width / zoom, height / zoom
            x = pill["X"] + pill["Width"] / 2 - w / 2 - region[0]
            y = pill["Y"] + pill["Height"] / 2 - h / 2 - region[1]
            assert 0 <= x <= region[2] - w and 0 <= y <= region[3] - h, f"pill outside the recording: {pill}"
            assert region[1] + y >= lane.backdrop_top, f"above the backdrop: {pill}"
            crop = [round(v * 2) for v in (w, h, x, y)]
    finally:
        if recording:
            recorder.send("stop", name)
        if app.poll() is None:
            app.terminate()
            app.wait(timeout=8)
    convert(shot, folder, begin, length, crop)


def convert(shot, folder, begin, length, crop):
    width, height = shot["size"]
    steps = ([f"crop={crop[0]}:{crop[1]}:{crop[2]}:{crop[3]}"] if crop else []) + [
        # A still picture has no frames of its own: fill them in before cutting, and hold the last one to the end.
        "fps=15", f"tpad=stop_mode=clone:stop_duration={length:.3f}", f"trim={begin:.3f}:{begin + length:.3f}", "setpts=PTS-STARTPTS", "fps=15", f"scale={width}:{height}:flags=lanczos"]
    chain = ",".join(steps) + ",split[a][b];[a]palettegen=stats_mode=diff[p];[b][p]paletteuse=dither=sierra2_4a:diff_mode=rectangle"
    gif = folder / Path(shot["file"]).name
    m.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", "-i", folder / "raw.mov", "-filter_complex", chain, "-loop", "0", gif])
    seconds = float(m.output(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", gif]))
    if abs(seconds - length) > 0.1:
        raise RuntimeError(f"the clip lasts {seconds}s instead of {length:.1f}s")
    # Nothing is recorded where the backdrop ends, which leaves pure black; the darkest backdrop is brighter.
    levels = m.output(["ffmpeg", "-hide_banner", "-loglevel", "error", "-i", gif, "-vf", "split=4[t][b][l][r];[t]crop=iw:2:0:0,scale=1:1[t];[b]crop=iw:2:0:ih-2,scale=1:1[b];[l]crop=2:ih:0:0,scale=1:1[l];[r]crop=2:ih:iw-2:0,scale=1:1[r];[t][b][l][r]hstack=4,signalstats,metadata=print:key=lavfi.signalstats.YMIN:file=-", "-f", "null", "-"])
    darkest = min(float(line.split("=")[1]) for line in levels.splitlines() if "YMIN" in line)
    if darkest < 24:
        raise RuntimeError(f"an edge is not covered by the backdrop: luma {darkest}")
    with print_lock:
        print(f"{shot['file']}  {length:.1f}s  {gif.stat().st_size // 1024}KB", flush=True)


def run_lane(lane, shots, recorder, failures):
    try:
        for shot in shots:
            for attempt in (1, 2):
                try:
                    record(shot, lane, recorder)
                    break
                except (RuntimeError, AssertionError, subprocess.SubprocessError) as error:
                    with print_lock:
                        print(f"{shot['file']} attempt {attempt}: {error}", file=sys.stderr, flush=True)
                    if attempt == 2:
                        failures.append(shot["file"])
    finally:
        lane.hide()


def publish():
    """Copy every recorded GIF into docs/media and describe each language's set in its manifest."""
    for language, target in (("ko", m.ROOT / "docs/media"), ("en", m.ROOT / "docs/media/en")):
        captures = []
        for shot in [s for s in m.SHOTS if s["language"] == language]:
            name = Path(shot["file"]).name
            gif = WORK / language / Path(name).stem / name
            if not gif.is_file():
                raise RuntimeError(f"not recorded yet: {shot['file']}")
            prepared = json.loads((gif.parent / "prepared.json").read_text())
            shutil.copyfile(gif, target / name)
            probe = json.loads(m.output(["ffprobe", "-v", "error", "-count_frames", "-select_streams", "v", "-show_entries", "stream=width,height,nb_read_frames:format=duration", "-of", "json", gif]))
            stream = probe["streams"][0]
            captures.append({
                "file": name, **{k: shot[k] for k in ("scene", "agent", "theme", "placement", "result")}, "board": shot.get("board", False),
                "width": stream["width"], "height": stream["height"], "fps": 15, "frames": int(stream["nb_read_frames"]),
                "duration_seconds": round(float(probe["format"]["duration"]), 2), "bytes": gif.stat().st_size,
                "sha256": hashlib.sha256(gif.read_bytes()).hexdigest(),
                "source_commit": prepared["source_commit"], "source_working_tree_modified": bool(prepared["working_tree_changes"]),
            })
        (target / "capture-manifest.json").write_text(json.dumps({
            "recorded_on": datetime.date.today().isoformat(), "language": language, "method": "continuous recording of the native app's windows",
            "content": "Native Agent Float UI with fictional sessions, simulated delivery results, and a synthetic backdrop",
            "macos": m.output(["sw_vers", "-productVersion"]), "display": "MacBook built-in display", "backing_scale": 2, "captures": captures,
        }, ensure_ascii=False, indent=2) + "\n")
        print(f"published {len(captures)} clips to {target.relative_to(m.ROOT)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("files", nargs="*")
    parser.add_argument("--publish", action="store_true")
    parser.add_argument("--publish-only", action="store_true")
    args = parser.parse_args()
    if args.publish_only:
        return publish()
    unknown = set(args.files) - {s["file"] for s in m.SHOTS}
    if unknown:
        parser.error(f"not in shots.json: {sorted(unknown)}")
    shots = [s for s in m.SHOTS if not args.files or s["file"] in args.files]
    if not m.EXECUTABLE.exists():
        raise RuntimeError("Run media.py prepare first.")
    for name in ("geometry", "recorder", "backdrop"):
        m.run(["swiftc", "-O", m.ROOT / f"scripts/media/{name}.swift", "-o", m.WORK / ("background" if name == "backdrop" else name)])
    display = json.loads(m.output([m.WORK / "geometry", "display"]))
    edge = display["x"] + display["width"]
    # Panels hang from their right corner only in the right half of the display, so both lanes stay there.
    lanes = [Lane(display, edge - 660, 660, edge - 150), Lane(display, edge - 1300, 640, edge - 790)]
    cards = [s for s in shots if s["placement"] == "card"]
    others = [s for s in shots if s["placement"] != "card"]
    failures, recorder = [], Recorder()
    threads = [threading.Thread(target=run_lane, args=(lane, [s for s in others if s["language"] == language], recorder, failures)) for lane, language in zip(lanes, ("ko", "en"))]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    # A card needs the width of both lanes.
    run_lane(Lane(display, edge - 800, 800, edge - 80), cards, recorder, failures)
    recorder.close()
    if failures:
        raise RuntimeError(f"failed: {failures}")
    if args.publish:
        publish()


if __name__ == "__main__":
    try:
        main()
    except (RuntimeError, OSError, subprocess.CalledProcessError) as error:
        print(f"render: {error}", file=sys.stderr)
        sys.exit(1)
