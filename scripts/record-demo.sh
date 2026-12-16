#!/usr/bin/env bash
# Records one SkydiveLocal demo as an MP4 and a README-ready GIF.
#
#   scripts/record-demo.sh --test          3-second check that recording works
#   scripts/record-demo.sh <name> <seconds> [--app NAME] -- <skydivelocal arguments…>
#   scripts/record-demo.sh notes 40 --app Notes -- "open Notes, make a new note and write a shopping list: milk, eggs, coffee"
#
# <seconds> is how long the recorder runs. It always runs that long, then the clip is cut to
# the demo. Every other app is hidden, a plain sheet covers the desktop, and the menu bar and
# Dock are cropped out. With --app, it first lists what can be seen in that app and refuses if
# there is a key or an email address. Still watch the result before you publish it.
#
# Needs Screen Recording permission for your terminal (System Settings → Privacy &
# Security → Screen & System Audio Recording) and ffmpeg (brew install ffmpeg).
# Output: docs/media/<name>.mp4 and docs/media/<name>.gif. The raw .mov is kept in
# docs/media/raw/, which git ignores.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p docs/media/raw

now() { perl -MTime::HiRes=time -e 'printf "%.2f", time'; }

# record <seconds> <file>: starts the recorder in the background as $rec. It stops by itself at
# the time limit. Interrupting it can lose the video, so nothing here does. It would also stop
# on a key press, so its input is kept open and quiet.
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkfifo "$tmp/keys"; exec 3<>"$tmp/keys"
record() {
  rm -f "$2"
  screencapture -v -k -x -V"$1" "$2" <"$tmp/keys" >"$tmp/log" 2>&1 &
  rec=$!
}
check() {
  [[ -s "$1" ]] && return
  echo "✗ No video was saved. The recorder said: $(tr '\n' ' ' <"$tmp/log")" >&2
  echo "  Check that Screen Recording is on for this terminal: .build/release/skydivelocal doctor" >&2
  exit 1
}

if [[ "${1:-}" == "--test" ]]; then
  echo "Recording 3 seconds…"
  record 3 docs/media/raw/test.mov; wait "$rec" || true
  check docs/media/raw/test.mov
  echo "✓ Recording works ($(du -h docs/media/raw/test.mov | cut -f1 | tr -d ' '))."
  rm -f docs/media/raw/test.mov
  exit 0
fi

name="${1:?name}"; secs="${2:?seconds}"; shift 2
show=""
if [[ "${1:-}" == "--app" ]]; then show="${2:?app name}"; shift 2; fi
[[ "${1:-}" == "--" ]] && shift
raw="docs/media/raw/$name.mov"

swift build -c release -q
if [[ -n "$show" ]]; then
  open -g -a "$show"; sleep 1.5
  if ! .build/release/skydivelocal screen --app "$show" --check; then
    echo "Not recording. Hide those in $show first (in Notes: pick an empty folder), then run this again." >&2
    exit 1
  fi
  read -r -p "OK for everyone to see these? [y/N] " answer </dev/tty
  [[ "$answer" == [yY]* ]] || { echo "Not recording."; exit 1; }
fi
{ printf '\033[2J\033[3J\033[H' >/dev/tty; } 2>/dev/null || true   # clear the prompt: it shows your user name
.build/release/skydivelocal backdrop & sheet=$!
disown "$sheet"
trap 'kill "$sheet" 2>/dev/null || true; rm -rf "$tmp"' EXIT
sleep 0.5
t0=$(now)
record "$secs" "$raw"
sleep 1.5
t1=$(now)
set +e
.build/release/skydivelocal --hide-others "$@"
status=$?
set -e
t2=$(now)
kill "$sheet" 2>/dev/null || true
echo "Saving the recording (the recorder runs for $secs s in all)…"
wait "$rec" || true
check "$raw"

# Cut to the demo: from just after the other apps are hidden until SkydiveLocal brings them back.
from=$(perl -e "printf '%.2f', $t1 - $t0 + 0.9"); len=$(perl -e "printf '%.2f', $t2 - $t1 - 1.3")
hold="tpad=stop_mode=clone:stop_duration=2"   # hold the last frame, so a looping GIF can be read

crop="crop=iw:ih*0.86:0:ih*0.042"   # without the menu bar and the Dock

# MP4 for docs and posts; GIF (960 px, 12 fps, shared palette) for the README.
ffmpeg -y -loglevel error -ss "$from" -t "$len" -i "$raw" -vf "$crop,scale=1440:-2,$hold" -c:v libx264 -pix_fmt yuv420p -crf 24 "docs/media/$name.mp4"
ffmpeg -y -loglevel error -ss "$from" -t "$len" -i "$raw" -vf "$crop,fps=12,scale=960:-1:flags=lanczos,$hold,split[a][b];[a]palettegen=max_colors=128[p];[b][p]paletteuse=dither=none" "docs/media/$name.gif"

[[ $status -eq 0 ]] && echo "✓ SkydiveLocal finished the task." || echo "✗ SkydiveLocal did not finish the task. Don't publish this clip."
ls -lh "docs/media/$name.mp4" "docs/media/$name.gif"
