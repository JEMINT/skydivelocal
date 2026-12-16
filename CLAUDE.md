# SkydiveLocal: notes for Claude

An open-source, local-first agent that operates a Mac. It runs on Swift, has no dependencies, and uses Ollama by default. The plan and its reasoning are in docs/DESIGN_FLOW.md.

## Build and test

- `swift build` (or `-c release` for timing runs).
- `./scripts/test.sh` runs the unit tests. Use the script, not `swift test`: with only the Command Line Tools, Swift Testing needs extra flags.
- `.build/release/skydivelocal-bench --model <m>` runs the offline benchmark. It needs no permissions.
- Live runs (`skydivelocal "…"`, `skydivelocal screen`) need Accessibility permission for the launching app. If `AXIsProcessTrusted()` is false, say so; don't pretend a live run happened.
- `skydivelocal talk` also needs macOS 26 and the Microphone. `skydivelocal talk --file <audio>` tests speech to text without a microphone.

## Rules

1. **Measured numbers only** in the README, BENCHMARKS and LAUNCH. No invented timings, no placeholder demo output presented as real, and no GIFs that weren't recorded from a real run.
2. **Keep the docs current.** Every change updates, in the same session, whichever of README.md, docs/DESIGN_FLOW.md, docs/DEMO.md, docs/BENCHMARKS.md and CONTRIBUTING.md it affects.
3. **Safety lives in local code** (Safety/Policy.swift, Safety/KillSwitch.swift) and must never depend on the model behaving well. Every new action type needs a policy rule and a test.
4. **Nothing leaves the Mac in local mode.** No telemetry, and no screenshots or screen text written to disk.
5. **Never post or publish** (GitHub, HN, X) without the owner's explicit OK. docs/LAUNCH.md holds drafts only.
6. **Fix the general engine, not one app.** No app-specific code. Agent/AppHints.swift allows one optional line of shortcuts per app.
7. **Check recordings for private data** before they leave docs/media/raw/, which git ignores and which must never be committed.
8. The repo is github.com/JEMINT/skydivelocal, and it is public. Check every push for private data. docs/LAUNCH.md is kept out of git.
