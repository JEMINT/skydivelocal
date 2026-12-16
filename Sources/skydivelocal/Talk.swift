import AVFoundation
import AppKit
import SkydiveLocalCore

/// `skydivelocal talk`: hold or tap a key and say what you want. A bar at the bottom of the screen shows
/// your words as you say them and then what SkydiveLocal is doing.

// MARK: - The bar

@MainActor final class TalkBar {
    private let panel: NSPanel
    private let label = NSTextField(wrappingLabelWithString: "")
    private let dot = NSView()
    private var hideTimer: Timer?

    enum Mood { case listening, working, done, problem
        var color: NSColor {
            switch self {
            case .listening: return .systemRed
            case .working: return .systemBlue
            case .done: return .systemGreen
            case .problem: return .systemOrange
            }
        }
    }

    init() {
        // A panel that never takes the keyboard, so the app you are using stays in front.
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 60),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let back = NSVisualEffectView()
        back.material = .hudWindow
        back.state = .active
        back.appearance = NSAppearance(named: .darkAqua)
        back.wantsLayer = true
        back.layer?.cornerRadius = 18
        back.layer?.masksToBounds = true
        panel.contentView = back

        label.font = .systemFont(ofSize: 18, weight: .medium)
        label.textColor = .white
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 6
        back.addSubview(dot)
        back.addSubview(label)
    }

    /// `tall` is for answers: it gives them room to be read in full.
    func show(_ text: String, _ mood: Mood, hideAfter: TimeInterval? = nil, tall: Bool = false) {
        hideTimer?.invalidate()
        label.maximumNumberOfLines = tall ? 16 : 3
        label.lineBreakMode = tall ? .byWordWrapping : .byTruncatingHead      // else keep the newest words in view
        label.font = .systemFont(ofSize: tall ? 16 : 18, weight: .medium)
        let most: CGFloat = tall ? 330 : 72
        let width: CGFloat = 640, side: CGFloat = 22, gap: CGFloat = 26
        label.stringValue = text
        let room = NSSize(width: width - side * 2 - gap, height: most)
        let height = min(most, max(24, label.sizeThatFits(room).height))
        let screen = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrame(NSRect(x: screen.midX - width / 2, y: screen.minY + 28, width: width, height: height + 32), display: true)
        label.frame = NSRect(x: side + gap, y: 16, width: room.width, height: height)
        dot.frame = NSRect(x: side, y: 16 + height / 2 - 6, width: 12, height: 12)
        dot.layer?.backgroundColor = mood.color.cgColor
        panel.orderFrontRegardless()
        if let hideAfter {
            hideTimer = Timer.scheduledTimer(withTimeInterval: hideAfter, repeats: false) { [panel] _ in
                MainActor.assumeIsolated { panel.orderOut(nil) }
            }
        }
    }
}

// MARK: - The session

@available(macOS 26.0, *)
@MainActor final class TalkSession: AgentObserver, Confirmer {
    private let backend: ModelBackend
    private let locale: Locale
    private let apps = InstalledApps.names()
    private let bar = TalkBar()
    private let console = Console(approveAfter: nil)
    private let launcher = Launcher.app()?.localizedName

    private var listening: Task<Transcriber?, Never>?
    private var pressed = Date.distantPast
    private var openedEarly: String?
    private var running: Task<Void, Never>?
    private var answer: CheckedContinuation<Bool, Never>?
    /// After a tap: listen until the talking stops, instead of until the key is let go.
    private var handsFree = false
    private var ignoreNextUp = false
    private var silence: Task<Void, Never>?

    init(backend: ModelBackend, locale: Locale) { self.backend = backend; self.locale = locale }

    func hello() { bar.show("Tap ⌥ Option and talk, or hold it while you talk", .working, hideAfter: 8) }

    func key(_ event: TalkKey.Event) {
        switch event {
        case .down:
            if handsFree { ignoreNextUp = true; stopListening() } else { startListening() }
        case .up:
            if ignoreNextUp { ignoreNextUp = false; return }
            if Date().timeIntervalSince(pressed) < 0.35 {
                handsFree = true
                stopAfterSilence(8)          // nothing said at all
            } else { stopListening() }
        case .shortcut:
            ignoreNextUp = false
            if !handsFree { cancelListening() }
        }
    }

    private func stopAfterSilence(_ seconds: Double) {
        silence?.cancel()
        silence = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled, handsFree { stopListening() }
        }
    }

    private func cancelListening() {
        guard let session = listening else { return }
        listening = nil
        bar.show("", .done, hideAfter: 0.01)
        Task { _ = try? await session.value?.finish() }
    }

    private func startListening() {
        // Talking takes over from whatever is running, unless it is the answer to a question.
        if answer == nil, running != nil { KillSwitch.shared.trip("you started talking") }
        pressed = Date()
        openedEarly = nil
        print(dim("● listening"))
        bar.show("…", .listening)
        let locale = self.locale
        listening = Task {
            do {
                let t = try await Transcriber.listen(locale: locale) { [weak self] text in
                    Task { @MainActor in self?.heardSoFar(text) }
                }
                if answer == nil { bar.show("Listening…", .listening) }
                return t
            } catch {
                bar.show("\(error)", .problem, hideAfter: 6)
                print(red("✗ \(error)"))
                return nil
            }
        }
    }

    private func heardSoFar(_ text: String) {
        guard listening != nil, !text.isEmpty else { return }
        bar.show(text, .listening)
        if handsFree { stopAfterSilence(1.4) }
        // "Open Chrome and…": bring Chrome up while you are still talking.
        if openedEarly == nil, answer == nil, running == nil, let app = SpokenCommand.earlyApp(in: text, apps: apps),
           SafetyPolicy().evaluate(.openApp(name: app), app: "", target: nil) == .allow {
            openedEarly = app
            Task.detached { try? await Executor().bringUp(app) }
        }
    }

    private func stopListening() {
        guard let session = listening else { return }
        listening = nil
        handsFree = false
        silence?.cancel()
        Task {
            guard let t = await session.value else { return }
            let text = (try? await t.finish()) ?? ""
            if text.isEmpty {
                bar.show("I didn't catch that", .problem, hideAfter: 3)
                print(dim("  (nothing heard)"))
                return
            }
            if let answer {
                let yes = SpokenCommand.yesOrNo(text)
                print(dim("   you said: \(text)"))
                if yes == nil { bar.show("Please say yes or no", .problem); return }
                self.answer = nil
                answer.resume(returning: yes == true)
                return
            }
            await running?.value
            if SpokenCommand.isStop(text) {
                bar.show("Stopped", .done, hideAfter: 2)
                print(yellow("■ Stopped"))
                return
            }
            running = Task { await carryOut(text); running = nil }
        }
    }

    private func carryOut(_ heard: String) async {
        let task = await Self.understand(heard, apps: apps, backend: backend)
        print("\n" + bold("🎙  \(task)") + (task == heard ? "" : dim("   (heard: \(heard))")))
        bar.show(task, .working)

        var opts = AgentOptions()
        if let v = visionArg { opts.vision = VisionMode(rawValue: v) ?? .auto }
        if let n = maxStepsArg { opts.maxSteps = n }
        opts.dryRun = dryRunArg
        opts.launcher = launcher
        let agent = Agent(backend: backend, options: opts)
        agent.observer = self
        agent.confirmer = self
        let result = await agent.run(task: task)

        let time = String(format: "%.0f s", result.stats.seconds)
        if let answer = result.answer, result.outcome.succeeded {
            bar.show(answer, .done, hideAfter: 30, tall: true)
            print(green("✓ Done") + dim("  \(time)") + "\n\n\(answer)\n")
            return
        }
        switch result.outcome {
        case .done(let m): bar.show("✓ \(m)", .done, hideAfter: 5); print(green("✓ Done: ") + m + dim("  \(time)"))
        case .asked(let q): bar.show(q, .problem, hideAfter: 12); print(cyan("? ") + q)
        case .stopped(let r): bar.show("Stopped: \(r)", .problem, hideAfter: 3); print(yellow("■ Stopped: ") + r)
        case .declined: bar.show("OK, I won't", .done, hideAfter: 3); print(yellow("■ You said no"))
        case .gaveUp(let r), .failed(let r): bar.show("✗ \(r)", .problem, hideAfter: 8); print(red("✗ ") + r)
        }
    }

    /// Joins spoken email addresses, and asks the model to fix a misheard app name. The second part
    /// takes about half a second, so it is skipped when the app name was heard correctly.
    static func understand(_ heard: String, apps: [String], backend: ModelBackend) async -> String {
        let text = SpokenCommand.joinAddresses(heard)
        guard SpokenCommand.mayHaveMisheardApp(text, apps: apps) else { return text }
        let ask = ModelRequest(system: SpokenCommand.fixPrompt(apps: apps), messages: [ChatMessage(role: .user, text: text)], maxTokens: 200)
        guard let r = try? await backend.complete(ask) else { return text }
        return SpokenCommand.accept(r.text, heard: text)
    }

    // MARK: What the agent reports

    nonisolated func stepStarted(_ step: Int) {}
    nonisolated func perceived(_ screen: ScreenSnapshot, seconds: Double, screenshot: Bool) {}
    nonisolated func planned(_ plan: Plan, response: ModelResponse) {
        Task { @MainActor in
            console.planned(plan, response: response)
            if listening == nil, !plan.thought.isEmpty { bar.show(plan.thought, .working) }
        }
    }
    nonisolated func acted(_ action: Action, target: ElementInfo?, note: String, seconds: Double, check: TypingCheck) {
        Task { @MainActor in
            console.acted(action, target: target, note: note, seconds: seconds, check: check)
            if listening == nil { bar.show("▸ " + action.summary(naming: target), .working) }
        }
    }
    nonisolated func info(_ text: String) { Task { @MainActor in console.info(text) } }

    /// Risky actions wait for a spoken yes. Anything else, or 30 seconds of silence, is a no.
    func confirm(_ action: Action, reason: String) async -> Bool {
        print("   \(yellow("⚠ Needs your OK:")) \(reason)")
        NSSound(named: "Ping")?.play()
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 30_000_000_000)
            if !Task.isCancelled, let a = answer { answer = nil; a.resume(returning: false) }
        }
        let ok = await withCheckedContinuation { c in
            answer = c
            bar.show("⚠ OK to \(reason)? Tap ⌥ Option and say yes or no", .problem)
        }
        timeout.cancel()
        print(ok ? green("   you said yes") : yellow("   not done"))
        return ok
    }
}

// MARK: - Starting it

/// Holds the session, the key watcher and the menu bar icon for as long as the app runs.
@MainActor private var keepAlive: [Any] = []

@MainActor func startTalking(file: String?) -> Never {
    setbuf(stdout, nil)
    guard #available(macOS 26.0, *) else { print(red("Voice needs macOS 26 or later.")); exit(1) }
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)

    Task { @MainActor in
        do {
            let backend = try config.makeBackend()
            let locale = try await Transcriber.prepare()
            if let file {   // try voice on a sound file: shows what was understood, does nothing
                let apps = InstalledApps.names()
                let heard = try await Transcriber.transcribe(file: URL(fileURLWithPath: file), locale: locale)
                print("heard:   \(heard)")
                print("command: \(await TalkSession.understand(heard, apps: apps, backend: backend))")
                exit(0)
            }
            guard AXReader.isTrusted else { print(red("Accessibility permission is off. Run: skydivelocal doctor --fix")); exit(1) }
            guard await AVCaptureDevice.requestAccess(for: .audio) else { throw VoiceError.microphoneOff }

            print("\(bold("skydivelocal talk")) \(dim("·")) \(backend.name) \(dim("·")) \(backend.isLocal ? green("local") : yellow("cloud"))")
            print(dim("Your voice is turned into text on this Mac. Loading the model…"))
            _ = try? await backend.complete(ModelRequest(system: Prompts.system, messages: [ChatMessage(role: .user, text: "{}")], maxTokens: 1))

            let session = TalkSession(backend: backend, locale: locale)
            let key = TalkKey { event in MainActor.assumeIsolated { session.key(event) } }
            keepAlive = [session, key]
            guard key.start() else { print(red("macOS would not let SkydiveLocal watch the talk key. Run: skydivelocal doctor --fix")); exit(1) }

            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "SkydiveLocal")
            let menu = NSMenu()
            menu.addItem(withTitle: "Tap ⌥ Option and talk, or hold it while you talk", action: nil, keyEquivalent: "")
            menu.addItem(.separator())
            menu.addItem(withTitle: "Quit SkydiveLocal", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
            item.menu = menu
            keepAlive.append(item)

            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
                AXReader.restoreBrowsers()
            }
            session.hello()
            print(bold("Ready.") + " Tap an ⌥ Option key and say what you want. Or hold it while you talk.")
            print(dim("Say \"stop\", move the mouse or press Escape twice to stop. Control-C quits.\n"))
        } catch {
            print(red("✗ \(error)")); exit(1)
        }
    }
    app.run()
    exit(0)
}
