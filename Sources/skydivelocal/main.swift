import AppKit
import SkydiveLocalCore

// Flush each line even when piped, so logs and recordings show real timing.
setvbuf(stdout, nil, _IOLBF, 0)

// skydivelocal: type or say what you want, and your Mac does it.

let version = "0.1.0"

let usage = """
skydivelocal \(version): tell your Mac what to do. It does it.

USAGE
  skydivelocal "open Notes and write a shopping list: milk, eggs"
  skydivelocal talk                  tap or hold an Option key and say it instead (macOS 26)
  skydivelocal doctor [--fix] [--ping]
                                     check permissions and the model, and fix what can be fixed
  skydivelocal screen [--json] [--app NAME] [--redact]
                                     print what SkydiveLocal sees in the front app, or in NAME;
                                     --redact hides personal text, for bug reports

MODEL SWITCH (local by default)
  --backend ollama|openai|anthropic  default: ollama (nothing leaves your Mac)
  --model NAME                       default qwen3-vl:8b; e.g. qwen2.5:7b, claude-sonnet-5-5
  --base-url URL                     e.g. http://127.0.0.1:1234/v1 for LM Studio
  env: SKYDIVELOCAL_BACKEND, SKYDIVELOCAL_MODEL, SKYDIVELOCAL_BASE_URL, SKYDIVELOCAL_API_KEY,
       OPENAI_API_KEY, ANTHROPIC_API_KEY, OLLAMA_HOST

RUN OPTIONS
  --vision auto|always|never         screenshots: only when needed (default), every step, or never
  --max-steps N                      default 25
  --dry-run                          plan and show actions, touch nothing
  --approve-after S                  high-impact actions go ahead after S seconds unless you stop them
                                     (default: they wait for you to type y)
  --hide                             hide this terminal while SkydiveLocal works, bring it back after
  --hide-others                      also hide every other open app (for recordings)
  --json                             print the result as JSON

STOP ANYTIME
  Move the mouse, click, type, or press Escape twice. Your input always wins.
"""

// MARK: - Tiny argument parser

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    if let i = args.firstIndex(of: name) { args.remove(at: i); return true }
    return false
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}

let color = isatty(STDOUT_FILENO) != 0
func paint(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
func dim(_ s: String) -> String { paint(s, "2") }
func bold(_ s: String) -> String { paint(s, "1") }
func green(_ s: String) -> String { paint(s, "32") }
func yellow(_ s: String) -> String { paint(s, "33") }
func red(_ s: String) -> String { paint(s, "31") }
func cyan(_ s: String) -> String { paint(s, "36") }
func fmt(_ s: Double) -> String { String(format: "%.2fs", s) }

if flag("--help") || flag("-h") || args.isEmpty { print(usage); exit(0) }
if flag("--version") { print(version); exit(0) }

var config = BackendConfig.fromEnvironment()
if let b = option("--backend") {
    guard let k = BackendConfig.Kind(rawValue: b.lowercased()) else {
        print(red("Unknown backend \"\(b)\". Use ollama, openai or anthropic.")); exit(2)
    }
    config.kind = k
}
if let m = option("--model") { config.model = m }
if let u = option("--base-url") { config.baseURL = u }
let asJSON = flag("--json")
let visionArg = option("--vision")
let maxStepsArg = option("--max-steps").flatMap(Int.init)
let approveAfterArg = option("--approve-after").flatMap(Double.init)
let dryRunArg = flag("--dry-run")
let hideOthersArg = flag("--hide-others")
let hideArg = flag("--hide") || hideOthersArg
let fixArg = flag("--fix")
let pingArg = flag("--ping")
let appArg = option("--app")
let redactArg = flag("--redact")
let checkArg = flag("--check")
let fileArg = option("--file")

// MARK: - Commands

@MainActor func doctor(fix: Bool, ping: Bool) async -> Int32 {
    var problems = 0
    func ok(_ s: String) { print("  \(green("✓")) \(s)") }
    func bad(_ s: String, _ hint: String) { problems += 1; print("  \(red("✗")) \(s)\n    \(dim(hint))") }

    let launcher = Launcher.app()?.localizedName ?? "your terminal app"
    print(bold("SkydiveLocal doctor"))
    print("  macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")

    if AXReader.isTrusted { ok("Accessibility permission (read the screen, press, type)") }
    else {
        if fix { AXReader.requestTrust() }
        bad("Accessibility permission is off",
            "System Settings → Privacy & Security → Accessibility → turn on \(launcher). Then restart \(launcher).")
    }
    if ScreenCapture.hasPermission { ok("Screen Recording permission (screenshots for the vision fallback)") }
    else {
        if fix { ScreenCapture.requestPermission() }
        bad("Screen Recording permission is off (only needed for apps without accessibility data)",
            "System Settings → Privacy & Security → Screen & System Audio Recording → turn on \(launcher).")
    }

    do {
        let backend = try config.makeBackend()
        print("  Model: \(bold(backend.name)) \(backend.isLocal ? green("(local: nothing leaves this Mac)") : yellow("(cloud: screen text is sent to the provider)"))")
        if config.kind == .ollama {
            let base = config.baseURL ?? "http://127.0.0.1:11434"
            if let models = await OllamaBackend.installedModels(baseURL: base) {
                ok("Ollama is running (\(models.count) models)")
                let want = config.model ?? OllamaBackend.defaultModel
                if models.contains(where: { $0 == want || $0.hasPrefix(want + ":") }) { ok("Model \(want) is installed") }
                else { bad("Model \(want) is not installed", "Run: ollama pull \(want)") }
            } else {
                bad("Ollama is not reachable at \(base)", "Install from https://ollama.com and start it.")
            }
        }
        if await backend.supportsImages() { ok("Model can read screenshots (used when an app has no readable elements)") }
        else { print(dim("  · Model reads the element list only, not screenshots. Canvas apps won't work with it.")) }
        if ping {
            let r = try await backend.complete(ModelRequest(
                system: "Reply with JSON only.",
                messages: [ChatMessage(role: .user, text: "Reply with {\"ok\":true}")], maxTokens: 20))
            ok("Model replied in \(fmt(r.seconds)): \(r.text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))")
        }
    } catch {
        bad("Model setup: \(error)", "See --backend / --model, or the README's model switch section.")
    }
    print(problems == 0 ? green("\nAll good. Try: skydivelocal \"open Notes and write hello\"") : yellow("\n\(problems) thing(s) to fix."))
    return problems == 0 ? 0 : 1
}

@MainActor func printScreen() -> Int32 {
    guard AXReader.isTrusted else {
        print(red("Accessibility permission is off. Run: skydivelocal doctor --fix")); return 1
    }
    var app: NSRunningApplication?
    if let name = appArg {
        app = NSWorkspace.shared.runningApplications.first {
            $0.activationPolicy == .regular && $0.localizedName?.caseInsensitiveCompare(name) == .orderedSame
        }
        guard app != nil else { print(red("\(name) is not running.")); return 1 }
    }
    let live = AXReader().read(app: app)
    AXReader.restoreBrowsers()
    if checkArg {   // used by scripts/record-demo.sh before a public recording
        let problems = Secrets.problemsForRecording(live.snapshot, window: live.windowFrame)
        guard problems.isEmpty else {
            problems.forEach { print(red("✗ \($0)")) }
            let count = live.snapshot.elements.filter { $0.role == "row" }.count
            print(dim("  (\(count) list items found in this \(live.snapshot.app) window)"))
            return 1
        }
        let rows = live.snapshot.elements.filter {
            $0.role == "row" && (live.windowFrame == nil || $0.frame.intersects(live.windowFrame!))
        }.map(\.label)
        print("These \(rows.count) list items can be seen in \(live.snapshot.app):")
        rows.prefix(40).forEach { print("  • \($0.prefix(60))") }
        return 0
    }
    let snapshot = redactArg ? live.snapshot.redacted() : live.snapshot
    if asJSON {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(snapshot) { print(String(data: d, encoding: .utf8)!) }
    } else {
        print(snapshot.render())
    }
    return 0
}

// MARK: - Live output and confirmation

final class Console: AgentObserver, Confirmer {
    let approveAfter: Double?
    init(approveAfter: Double?) { self.approveAfter = approveAfter }

    func stepStarted(_ step: Int) { if !asJSON { print(dim("── step \(step)")) } }

    func perceived(_ screen: ScreenSnapshot, seconds: Double, screenshot: Bool) {
        guard !asJSON else { return }
        let shot = screenshot ? " + screenshot" : ""
        print(dim("   see   \(fmt(seconds))  \(screen.app): \(screen.elements.count) elements\(shot)"))
    }

    func planned(_ plan: Plan, response: ModelResponse) {
        guard !asJSON else { return }
        var t = "   think \(fmt(response.seconds))"
        if let p = response.promptTokens, let o = response.outputTokens { t += dim("  \(p)→\(o) tokens") }
        print(dim(t))
        if !plan.thought.isEmpty { print("   \(cyan("›")) \(plan.thought)") }
    }

    func acted(_ action: Action, target: ElementInfo?, note: String, seconds: Double, check: TypingCheck) {
        guard !asJSON else { return }
        var checked = ""
        if check == .present { checked = green("  ✓ checked") }
        if check == .missing { checked = yellow("  ✗ the text did not land in a text field") }
        print("   \(green("▸")) \(action.summary(naming: target))" + dim("  \(fmt(seconds))") + checked)
    }

    func info(_ text: String) { if !asJSON { print("   \(yellow("!")) \(text)") } }

    func confirm(_ action: Action, reason: String) async -> Bool {
        print("\n   \(yellow("⚠ Needs your OK:")) \(reason)")
        if let s = approveAfter {
            print("   Going ahead in \(Int(s))s. Move the mouse or press Escape twice to stop.")
            KillSwitch.shared.arm()
            let end = Date().addingTimeInterval(s)
            while Date() < end {
                if KillSwitch.shared.isTripped { return false }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return !KillSwitch.shared.isTripped
        }
        print("   Proceed? [y/N] ", terminator: "")
        fflush(stdout)
        let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased()
        return answer == "y" || answer == "yes"
    }
}

@MainActor func run(task: String) async -> Int32 {
    guard AXReader.isTrusted else {
        print(red("SkydiveLocal needs Accessibility permission to see and use apps."))
        print("Run: skydivelocal doctor --fix"); return 1
    }
    let backend: ModelBackend
    do { backend = try config.makeBackend() } catch { print(red("\(error)")); return 2 }

    var opts = AgentOptions()
    if let v = visionArg { opts.vision = VisionMode(rawValue: v) ?? .auto }
    if let n = maxStepsArg { opts.maxSteps = n }
    opts.dryRun = dryRunArg
    let approveAfter = approveAfterArg
    let hide = hideArg
    let launcherApp = Launcher.app() ?? AXReader.frontmostApp()
    opts.launcher = launcherApp?.localizedName

    let console = Console(approveAfter: approveAfter)
    let agent = Agent(backend: backend, options: opts)
    agent.observer = console
    agent.confirmer = console

    if !asJSON {
        let where_ = backend.isLocal ? green("local") : yellow("cloud")
        print("\(bold("skydivelocal")) \(dim("·")) \(backend.name) \(dim("·")) \(where_)\(opts.dryRun ? yellow(" · dry run") : "")")
        print(dim("Move the mouse or press Escape twice to stop.\n"))
    }
    var othersHidden: [NSRunningApplication] = []
    if hideOthersArg {
        othersHidden = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isHidden && $0 != launcherApp && $0.bundleIdentifier != "com.apple.finder"
        }
        othersHidden.forEach { $0.hide() }
    }
    if hide, let launcherApp {
        launcherApp.hide()
        try? await Task.sleep(nanoseconds: 400_000_000)
    }

    let result = await agent.run(task: task)
    AXReader.restoreBrowsers()

    if hideOthersArg { try? await Task.sleep(nanoseconds: 2_500_000_000) }   // let a recording show the result
    othersHidden.forEach { $0.unhide() }
    if hide, let launcherApp {
        launcherApp.unhide()
        launcherApp.activate()
    }

    let s = result.stats
    if asJSON {
        let out: [String: Any] = [
            "outcome": "\(result.outcome)", "succeeded": result.outcome.succeeded, "model": backend.name,
            "steps": s.steps, "actions": s.actions, "seconds": s.seconds,
            "perceive_seconds": s.perceiveSeconds, "model_seconds": s.modelSeconds, "act_seconds": s.actSeconds,
            "actions_per_minute": s.actionsPerMinute, "screenshots": s.screenshots,
            "answer": result.answer ?? "",
        ]
        if let d = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            print(String(data: d, encoding: .utf8)!)
        }
    } else {
        print("")
        switch result.outcome {
        case .done(let m): print(green("✓ Done: ") + m)
        case .asked(let q): print(cyan("? SkydiveLocal asks: ") + q)
        case .stopped(let r): print(yellow("■ Stopped: ") + r)
        case .declined(let r): print(yellow("■ You said no: ") + r)
        case .gaveUp(let r): print(red("✗ Gave up: ") + r)
        case .failed(let r): print(red("✗ Error: ") + r)
        }
        if let answer = result.answer { print("\n" + answer + "\n") }
        print(dim(String(format: "%d actions in %d steps · %.1fs total (see %.1fs · think %.1fs · act %.1fs) · %.0f actions/min",
                         s.actions, s.steps, s.seconds, s.perceiveSeconds, s.modelSeconds, s.actSeconds, s.actionsPerMinute)))
    }
    return result.outcome.succeeded ? 0 : 1
}

/// A plain sheet over the desktop, under every app window, so icons and widgets don't end up in
/// a recording. Runs until it is stopped, or 3 minutes at most.
@MainActor func showBackdrop() -> Never {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    var windows: [NSWindow] = []
    for screen in NSScreen.screens {
        let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.level = NSWindow.Level(rawValue: -1)
        w.backgroundColor = NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.18, alpha: 1)
        w.ignoresMouseEvents = true
        w.collectionBehavior = [.canJoinAllSpaces, .stationary]
        w.orderFrontRegardless()
        windows.append(w)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 180) { exit(0) }
    withExtendedLifetime(windows) { app.run() }
    exit(0)
}

// MARK: - Dispatch

@MainActor func dispatch() async -> Int32 {
    switch args.first {
    case "doctor": return await doctor(fix: fixArg, ping: pingArg)
    case "screen": return printScreen()
    default:
        // Every option has been taken out above, so what is left is the task.
        if let unknown = args.first(where: { $0.hasPrefix("--") }) {
            print(red("Unknown option \(unknown). See skydivelocal --help."))
            return 2
        }
        let task = args.joined(separator: " ")
        return task.isEmpty ? 2 : await run(task: task)
    }
}

// These two run as small apps, so they start before anything asynchronous does.
MainActor.assumeIsolated {
    if args.first == "backdrop" { showBackdrop() }
    if args.first == "talk" { startTalking(file: fileArg) }
}

Task { @MainActor in exit(await dispatch()) }
RunLoop.main.run()
