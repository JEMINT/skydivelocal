# Contributing to SkydiveLocal

Thanks for helping. SkydiveLocal gets better in three ways: faster, safer, and able to drive more apps. Every pull request should make one of those measurably better.

## Get set up (5 minutes)

```bash
git clone https://github.com/JEMINT/skydivelocal.git && cd skydivelocal
swift build
./scripts/test.sh
swift run skydivelocal doctor
```

`test.sh` runs the unit tests and needs no permissions. `doctor` checks your permissions and your model.

You need macOS 14 or later and Swift 5.10 or later. Voice needs macOS 26. The Command Line Tools are enough; you don't need full Xcode. For a local model, install [Ollama](https://ollama.com) and run `ollama pull qwen3-vl:8b`.

## Easy ways to help

- **Add a benchmark result.** Run `swift run -c release skydivelocal-bench --model <name>` and add your row to [docs/BENCHMARKS.md](docs/BENCHMARKS.md). Include your Mac (chip and memory).
- **Add a benchmark screen.** Open an app, run `swift run skydivelocal screen --app <App> --json > bench/fixtures/<app>-<task>.json`, then edit the file to add `name`, `task` and `accept`. Remove anything personal from the screen first.
- **Report an app SkydiveLocal can't read.** Run `swift run skydivelocal screen --app <App> --redact` and open an issue with the output. Check it for personal data first.
- **Add a shortcut line for an app.** One engine drives every app, so please don't add app-specific code. If an app has standard shortcuts worth knowing, add one line to [AppHints.swift](Sources/SkydiveLocalCore/Agent/AppHints.swift).
- **Add a safety rule.** Rules live in [Sources/SkydiveLocalCore/Safety/Policy.swift](Sources/SkydiveLocalCore/Safety/Policy.swift). Add a test in [Tests/SkydiveLocalCoreTests/CoreTests.swift](Tests/SkydiveLocalCoreTests/CoreTests.swift).

Issues labelled `good first issue` are a good place to start.

## Rules for changes

1. **Measured numbers only.** Any claim about speed or accuracy in the docs must come from `skydivelocal-bench` or a timed run you can repeat.
2. **Safety rules stay on the Mac.** Safety must never depend on the model behaving well. Rules run after the model and before every action.
3. **Nothing leaves the Mac in local mode.** No telemetry, no analytics, and no screenshots written to disk.
4. **Keep the docs current.** If a change alters behaviour, update the README, [docs/DESIGN_FLOW.md](docs/DESIGN_FLOW.md) and the tests in the same pull request.
5. **No new dependencies** without discussion. SkydiveLocal builds with Apple's SDK alone, and that is a feature.

## Code map

| Folder | What it does |
|---|---|
| `Sources/SkydiveLocalCore/Perception` | Reads the screen: the accessibility tree as text, and screenshots as a fallback |
| `Sources/SkydiveLocalCore/Actions` | Parses the model's actions and carries them out (press, type, keys, apps, URLs) |
| `Sources/SkydiveLocalCore/Models` | The model switch: Ollama, OpenAI-compatible APIs, Anthropic |
| `Sources/SkydiveLocalCore/Safety` | Safety rules and the kill switch |
| `Sources/SkydiveLocalCore/Agent` | The see → think → act loop and the prompts |
| `Sources/SkydiveLocalCore/Voice` | Speech to text on the Mac, the talk key, and fixing misheard app names |
| `Sources/SkydiveLocalCore/Bench` | Benchmark screens and grading |
| `Sources/skydivelocal` | The command-line app, including `skydivelocal talk` and its on-screen bar |
| `Sources/skydivelocal-bench` | The benchmark tool |
