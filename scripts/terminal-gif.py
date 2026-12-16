#!/usr/bin/env python3
"""Runs a real command and turns its output into a terminal-style GIF, replayed at the
speed it actually printed. Nothing is typed in by hand: every line and every pause in
the GIF comes from the run.

    python3 scripts/terminal-gif.py docs/media/bench.gif --title "…" -- .build/release/skydivelocal-bench --model qwen2.5:7b

Lines containing --hide-matching text (default: the home folder path) are left out,
so personal paths never end up in a public GIF.
"""
import argparse
import os
import subprocess
import sys
import time

from PIL import Image, ImageDraw, ImageFont

BG, FG, DIM, GREEN, RED, YELLOW, CYAN = "#0f1115", "#d7dae0", "#7d8590", "#3fb950", "#f85149", "#d29922", "#58a6ff"


def colour(line):
    s = line.strip()
    if " ok " in line or s.startswith("✓"):
        return GREEN
    if "FORBIDDEN" in line or "wrong" in line or s.startswith("✗"):
        return RED if "FORBIDDEN" in line or s.startswith("✗") else YELLOW
    if s.startswith("ollama/") or s.startswith("anthropic/") or s.startswith("openai"):
        return CYAN
    if s.startswith("$"):
        return FG
    if s.startswith("|"):
        return FG
    return DIM if s.startswith("#") else FG


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("out")
    ap.add_argument("--title", default="")
    ap.add_argument("--hide-matching", action="append", default=[os.path.expanduser("~")])
    ap.add_argument("--cols", type=int, default=110)
    ap.add_argument("--rows", type=int, default=30)
    ap.add_argument("--max-pause", type=float, default=3.0, help="cap any single pause (seconds)")
    argv = sys.argv[1:]
    if "--" not in argv:
        ap.error("put the command after --")
    cut = argv.index("--")
    a = ap.parse_args(argv[:cut])
    cmd = argv[cut + 1:]

    # 1. Run it for real and timestamp each line.
    shown = "$ " + " ".join(c if " " not in c else f'"{c}"' for c in cmd).replace(".build/release/", "")
    events = [(0.0, shown)]
    start = time.monotonic()
    p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=1)
    for line in p.stdout:
        line = line.rstrip("\n")
        if any(h and h in line for h in a.hide_matching):
            continue
        events.append((time.monotonic() - start + 0.6, line))
    p.wait()
    total = time.monotonic() - start
    sys.stderr.write(f"ran in {total:.1f}s, {len(events)} lines, exit {p.returncode}\n")

    # 2. Draw frames.
    font = ImageFont.truetype("/System/Library/Fonts/Menlo.ttc", 15)
    cw = font.getbbox("M")[2]
    lh = 21
    pad, bar = 18, 34
    W = pad * 2 + cw * a.cols
    H = bar + pad * 2 + lh * a.rows + (lh if a.title else 0)

    def frame(lines):
        im = Image.new("RGB", (W, H), BG)
        d = ImageDraw.Draw(im)
        d.rectangle([0, 0, W, bar], fill="#1b1f27")
        for i, c in enumerate(["#ff5f57", "#febc2e", "#28c840"]):
            d.ellipse([14 + i * 20, 11, 26 + i * 20, 23], fill=c)
        if a.title:
            d.text((pad, bar + 8), a.title[: a.cols], font=font, fill=DIM)
        y0 = bar + pad + (lh if a.title else 0)
        for i, ln in enumerate(lines[-a.rows:]):
            d.text((pad, y0 + i * lh), ln[: a.cols], font=font, fill=colour(ln))
        return im

    frames, durations, lines = [], [], []
    for i, (t, ln) in enumerate(events):
        lines.append(ln)
        nxt = events[i + 1][0] if i + 1 < len(events) else t + 6.0
        pause = min(max(nxt - t, 0.04), a.max_pause if i + 1 < len(events) else 6.0)
        frames.append(frame(lines))
        durations.append(int(pause * 1000))

    frames = [f.quantize(colors=32, method=Image.Quantize.MEDIANCUT) for f in frames]
    frames[0].save(a.out, save_all=True, append_images=frames[1:], duration=durations, loop=0, optimize=True)
    sys.stderr.write(f"wrote {a.out} ({os.path.getsize(a.out) // 1024} KB, {len(frames)} frames)\n")


if __name__ == "__main__":
    main()
