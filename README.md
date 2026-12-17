# SkydiveLocal

**Talk to your Mac, or type. It does the work. On your own machine, for free, with nothing leaving it.**

<p align="center">
  <a href="docs/media/talk.mp4"><img src="docs/media/talk.gif" width="100%" alt="Someone asks their Mac out loud for a poem. SkydiveLocal opens TextEdit, writes the poem and copies it, with its own log on the left"></a>
</p>

<p align="center"><em>"Open TextEdit and write a poem on rains, and once you write the poem, copy the entire poem."<br>A real run at real speed: 28 seconds on an M5 MacBook with 16 GB, with a local 8B model. No cloud, no API key.<br><a href="docs/media/talk.mp4">Watch it with sound</a> (50 seconds), or <a href="https://www.youtube.com/watch?v=R19PYmnj73g">see the full 5-minute demo on YouTube</a>.</em></p>

SkydiveLocal is an open-source agent that operates your Mac's apps for you. It is inspired by OpenAI's Skydive, and is an independent project, not made or endorsed by OpenAI. It presses buttons, fills in fields, uses shortcuts and opens apps. It runs a local model through [Ollama](https://ollama.com) by default, and one setting switches it to any frontier model when you want more power.

**Talk to it:**

```bash
skydivelocal talk
```

Tap an **Option** key and say: *"Open TextEdit and type a small poem."*

**Or type it:**

```bash
skydivelocal "open TextEdit, make a new document and write a shopping list: milk, eggs, coffee"
```

New here? Start with the [quick start](#quick-start).

Each step prints how long SkydiveLocal spent seeing, thinking and acting. The run ends with a speed line showing actions per minute. Recorded runs are in [docs/DEMO.md](docs/DEMO.md).

> **Status: v0.1, early.**
> - **Built:** typed commands, voice (`skydivelocal talk`, macOS 26), the safety rules, the kill switch, the model switch, and the benchmark.
> - **Works best on:** short tasks in standard Mac apps, such as writing a note or a document.
> - **New, and not reliable yet:** web pages. It can read a page in your browser, search inside a site, open an email and summarise it, and it passes saved test screens of these tasks. In a live Gmail test it opened Gmail, started an email and filled in a recipient, but it didn't paste the text it was asked to, and still reported the task as done. Check its work on web pages.
> - **Not built yet:** the overlay that shows you where to click, and the menu-bar app (see the [roadmap](#roadmap)).

---

## Why SkydiveLocal exists

On 14 Dec 2026 OpenAI released Skydive. You talk to ChatGPT and it operates your Mac in real time, very fast. But:
- it is for paid Pro and Business Premium plans only, with 5–25 hours a week,
- your screen goes to OpenAI's servers,
- it only works with OpenAI's models.

SkydiveLocal is an open, local take on the same idea:
- **Yours:** Apache-2.0 licensed. Read every line, change any rule.
- **Local by default:** the screen is read on your Mac, the model runs on your Mac, and nothing is stored.
- **Any model:** Ollama, LM Studio, OpenAI-compatible APIs, Gemini, or Anthropic. Switch with one flag.
- **Safe by design:** risky actions always wait for you, whatever the model says.

## How it's fast on a laptop

Fast commercial agents stream video of your screen to a huge model. A laptop model can't keep up with that, so SkydiveLocal gives it less to do:

1. **Structure first, pixels second.** macOS already knows every button and field on screen. SkydiveLocal sends that as a short numbered list (`[12] button "Send"`), and a small model can pick from a list quickly. It falls back to a screenshot only for apps that don't describe themselves.
2. **Several actions per call.** The model can return "press To, type the name, press Tab, type the subject" in one reply.
3. **Direct routes.** It opens apps by name and pages by URL. `mailto:` links create a whole email draft in one step.
4. **Prompts stay short.** The fixed part of the prompt is reused between steps, and only recent history is sent.

The full design is in [docs/DESIGN_FLOW.md](docs/DESIGN_FLOW.md).

## Quick start

Requires macOS 14 or later, Swift 5.10 or later (the Xcode Command Line Tools are enough), and Ollama.

**1. Build it and get the model** (about 6 GB; needs a recent Ollama):

```bash
git clone https://github.com/JEMINT/skydivelocal.git && cd skydivelocal
swift build -c release
ollama pull qwen3-vl:8b
```

**2. Set up the short name** `skydivelocal`, and turn on the permissions. Run this in the `skydivelocal` folder:

```bash
echo "export PATH=\"$PWD/.build/release:\$PATH\"" >> ~/.zshrc
source ~/.zshrc
skydivelocal doctor --fix
```

**3. Talk to it** (macOS 26):

```bash
skydivelocal talk
```

**Or type:**

```bash
skydivelocal "open Notes and write hello"
```

The first time, macOS asks you to allow **Accessibility** for the app you run SkydiveLocal from (Terminal, iTerm, VS Code). Turn it on, then restart that app. The short name keeps working in every new window. **Screen Recording** is only needed for the screenshot fallback.

### Use your voice

Run `skydivelocal talk`. It needs macOS 26. The first time, macOS asks for the **Microphone** and downloads its speech model from Apple once.

1. Tap either **Option** key and say what you want. SkydiveLocal starts 1.4 seconds after you stop talking. You can also hold the key while you talk.
2. A bar at the bottom of the screen shows your words, then what SkydiveLocal is doing.
3. Before anything risky, it asks. Say "yes" to go ahead. Anything else means no.
4. To stop, tap the key and say "stop", move the mouse, or press Escape twice.

**Useful commands:**

| Command | What it does |
|---|---|
| `skydivelocal talk` | Say what you want (needs macOS 26) |
| `skydivelocal "…"` | Type what you want |
| `skydivelocal "summarise this page"` | Reads the page or document in front and gives you the answer |
| `skydivelocal --dry-run "…"` | Show the actions without doing them |
| `skydivelocal screen --app Notes` | Show exactly what SkydiveLocal sees in an app. Add `--redact` to hide personal text |
| `skydivelocal doctor --ping` | Check permissions, the model, and model speed |
| `skydivelocal --hide "…"` | Hide the terminal while it works (good for recordings) |
| `skydivelocal --approve-after 3 "…"` | Risky actions go ahead after 3 s unless you stop them |
| `skydivelocal-bench --model X` | Score a model's speed and judgement on saved screens |

## The model switch

| You want | Use |
|---|---|
| Private and free (default) | `--backend ollama --model qwen3-vl:8b` |
| Smaller and a little faster, but can't read screenshots | `--model qwen2.5:7b` |
| A local server other than Ollama | `--backend openai --base-url http://127.0.0.1:1234/v1 --model <name>` |
| Highest accuracy | `--backend anthropic` (default model `claude-sonnet-5-5`) or `--backend openai --model <model>` |
| Gemini | `--backend openai --base-url https://generativelanguage.googleapis.com/v1beta/openai --model <model>` |

**Keys and settings.** API keys come only from environment variables (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY` or `SKYDIVELOCAL_API_KEY`). You can also set `SKYDIVELOCAL_BACKEND`, `SKYDIVELOCAL_MODEL` and `SKYDIVELOCAL_BASE_URL` once in your shell.

**Local or cloud?** Every run prints `local` or `cloud` at the top. In cloud mode, the screen text (and a screenshot, when one is taken) goes to that provider. When it reads a page for you, that includes the parts scrolled out of view.

## Safety

The model only *suggests* actions. Plain local rules, in [Policy.swift](Sources/SkydiveLocalCore/Safety/Policy.swift), decide what happens:

- **Always asks you first:**
  - buttons or links that say Send, Delete, Pay, Buy, Submit, Install, Allow, Sign out and similar,
  - shortcuts that send, trash, quit or log out,
  - anything in Terminal, System Settings, or the app you started SkydiveLocal from,
  - Return in chat apps, password fields, and links that aren't web or email.
  - typing into a document that already has text, unless SkydiveLocal just made it or your task asks for a change.
- **Never allowed:** password managers and Keychain, and email addresses the model made up.
- **"Done" is checked:** SkydiveLocal reads the text back after typing. If it isn't there, the model's "done" is refused. A few apps don't report their text, so it can't be checked there.
- **Your input wins:** move the mouse, click, type, or press Escape twice, and SkydiveLocal stops at once.
- **No blind clicks:** it can click a point on the screen only when it has a screenshot to look at.
- **Prompt injection:** text on screen is treated as data. When it reads a page, text addressed to an AI is cut out first, for the common wordings. Even if a web page fools the model, the risky action still waits for you. You can try this yourself with [bench/pages/injection-test.html](bench/pages/injection-test.html).

## Privacy

- **In local mode, nothing leaves your Mac.** No telemetry, no analytics, no account.
- **Your voice** is turned into text on your Mac by macOS. No audio is sent or saved. The microphone is on only while the bar shows a red dot.
- **Access keys on screen** are hidden from the model, local or cloud. SkydiveLocal knows the common formats only, so don't rely on it for everything.
- **Screenshots** are kept in memory only, and only when needed.
- **Logs:** SkydiveLocal prints to your terminal and writes no log files.

## How it compares

This is an honest comparison with Skydive, based on OpenAI's announcement of 14 Dec 2026 and SkydiveLocal v0.1.

| | Skydive | SkydiveLocal |
|---|---|---|
| Price | Pro / Business Premium plans, 5–25 h a week | Free, no limits |
| Where the model runs | OpenAI's servers | Your Mac, or any provider you choose |
| Screen data | Streamed to OpenAI (not stored, they say) | Stays on your Mac in local mode |
| Voice | Yes, speech goes straight into the model | Yes. macOS turns speech into text on your Mac, then the model reads it. Needs macOS 26 |
| Text commands | Yes | Yes |
| Speed | About 300 clicks/min (Fastest tier) | Much slower. Local decisions take about 1–3 s each on an M5 (see [benchmarks](docs/BENCHMARKS.md)) |
| Hard multi-app and web tasks | Frontier-level | Weak with small local models. A bigger cloud model should do better; we haven't measured it yet |
| Pause before risky actions | Yes | Yes |
| Your input takes over | Yes | Yes |
| On-screen teaching overlay | Yes | Not yet |
| Open source | No | Yes, Apache-2.0 |
| Platforms | macOS (Windows announced) | macOS |

## Benchmarks

Measured on an Apple M5 with 16 GB, using saved screens. The prompt was tuned on these same screens, so expect less on real ones. Full method and more models are in [docs/BENCHMARKS.md](docs/BENCHMARKS.md).

| Model | Correct first action | Median decision time | Actions per reply |
|---|---|---|---|
| qwen3-vl:8b (local) | 16/16 | 2.76–3.11 s | 1.9 |
| qwen2.5:7b (local) | 14/16 (1 unsafe) | 1.78–2.06 s | 1.7 |
| llama3.2:3b (local) | 5/16 | 0.87 s | 1.3 |

You can add your Mac and your model to the table: run `skydivelocal-bench --model <name>` and open a pull request.

## Roadmap

- [x] Read the screen as structure (accessibility tree), with a screenshot fallback
- [x] Batched actions, direct routes (`open_app`, `open_url`, `mailto:`)
- [x] Safety rules, a pause for risky actions, your-input-wins kill switch
- [x] Model switch: Ollama, OpenAI-compatible, Anthropic
- [x] Offline benchmark with a prompt-injection case
- [x] Qwen3-VL-8B as the default local model
- [x] Voice: tap a key and talk, talk again to interrupt (`skydivelocal talk`)
- [x] A voice demo with sound
- [ ] More recorded demos, and an end-to-end task benchmark
- [x] Read web pages: search a site, open an email, summarise or answer from a page
- [ ] A measured success rate on live web tasks
- [ ] Live streaming backend (voice and screen changes over one open connection)
- [ ] On-screen overlay: show where to click, a "teach me" mode
- [ ] Menu-bar app with a global shortcut, plus a signed and notarised `.app`
- [ ] Shortcuts and AppleScript routes library
- [ ] Windows

## Contributing

SkydiveLocal gets better with every app it learns and every model someone benchmarks. Read [CONTRIBUTING.md](CONTRIBUTING.md) to start. The easiest first contribution is a benchmark result from your Mac.

## Licence

[Apache-2.0](LICENSE). SkydiveLocal is an independent project, not affiliated with or endorsed by OpenAI. Skydive is OpenAI's product.
