import Foundation
import CoreGraphics

public enum VisionMode: String, Sendable, CaseIterable {
    /// Screenshot only when the element list is thin or the model asks to look.
    case auto
    case always
    case never
}

public struct AgentOptions: Sendable {
    public var maxSteps = 25
    public var vision: VisionMode = .auto
    public var maxHistory = 14
    /// Plan but don't touch anything.
    public var dryRun = false
    /// The app SkydiveLocal was started from (Terminal, VS Code). It gets the sensitive-app rules.
    public var launcher: String?
    public init() {}
}

/// How a run ended.
public enum Outcome: Equatable, Sendable {
    case done(String)
    case asked(String)
    case stopped(String)
    case declined(String)
    case gaveUp(String)
    case failed(String)

    public var succeeded: Bool { if case .done = self { return true }; return false }
}

public struct RunStats: Sendable {
    public var steps = 0
    public var actions = 0
    public var seconds = 0.0
    public var perceiveSeconds = 0.0
    public var modelSeconds = 0.0
    public var actSeconds = 0.0
    public var screenshots = 0

    /// Actions per minute over the whole run.
    public var actionsPerMinute: Double { seconds > 0 ? Double(actions) / seconds * 60 : 0 }
}

public struct RunResult: Sendable {
    public var outcome: Outcome
    public var stats: RunStats
    /// What it found out by reading, when the task asked for that.
    public var answer: String?
}

/// Live progress for the CLI (and later the menu-bar app).
public protocol AgentObserver: AnyObject {
    func stepStarted(_ step: Int)
    func perceived(_ screen: ScreenSnapshot, seconds: Double, screenshot: Bool)
    func planned(_ plan: Plan, response: ModelResponse)
    func acted(_ action: Action, target: ElementInfo?, note: String, seconds: Double, check: TypingCheck)
    func info(_ text: String)
}

/// Asks the human before a high-impact action.
public protocol Confirmer: AnyObject {
    func confirm(_ action: Action, reason: String) async -> Bool
}

/// The loop: see the screen → ask the model for a batch of actions → check each with
/// the safety rules → act → repeat until done.
public final class Agent {
    public let backend: ModelBackend
    public var options: AgentOptions
    public var policy: SafetyPolicy
    public weak var observer: AgentObserver?
    public weak var confirmer: Confirmer?

    let reader = AXReader()
    let executor = Executor()
    let killSwitch = KillSwitch.shared

    public init(backend: ModelBackend, options: AgentOptions = AgentOptions(), policy: SafetyPolicy = SafetyPolicy()) {
        self.backend = backend
        self.options = options
        self.policy = policy
        if let launcher = options.launcher { self.policy.sensitiveApps.insert(launcher) }
    }

    public func run(task: String) async -> RunResult {
        var stats = RunStats()
        let started = Date()
        var history: [String] = []
        var wantLook = options.vision == .always
        var badReplies = 0
        var blocks = 0
        var lastRender: String?
        var recentPlans: [String] = []
        var repeats = RepeatGuard()
        let searchAllowed = TypingCheck.taskMentionsSearch(task)
        var missing: [String] = []       // typed, but not found on screen afterwards
        var refusedDone = 0
        var confirmed: [String] = []     // typed, and seen on screen afterwards
        var opened: [String: (landed: String?, times: Int)] = [:]   // address → site it ended up on
        var notes: [String] = []         // what it wrote down from pages it read
        var lastRead = ""
        var mayType = ExistingText.taskAllowsEditing(task)
        var lastPress: (name: String, step: Int, skipped: Bool)?

        let canSee = options.vision == .never ? false : await backend.supportsImages()
        if options.vision == .always, !canSee { observer?.info("\(backend.name) can't read screenshots, so it uses the element list only.") }

        let watching = killSwitch.start()
        if !watching { observer?.info("Kill switch unavailable (needs Accessibility permission).") }
        killSwitch.arm()
        defer { killSwitch.disarm() }

        func finish(_ o: Outcome) -> RunResult {
            stats.seconds = Date().timeIntervalSince(started)
            return RunResult(outcome: o, stats: stats, answer: notes.isEmpty ? nil : notes.joined(separator: "\n\n"))
        }
        func remember(_ line: String) {
            history.append(line)
            if history.count > options.maxHistory { history.removeFirst(history.count - options.maxHistory) }
        }

        /// For when the model repeats itself: ask which step did each part of the task, and check the
        /// answer against what really happened. Only used once typed text was seen on the screen.
        func isComplete() async -> Bool {
            guard !confirmed.isEmpty || !notes.isEmpty, missing.isEmpty else { return false }
            let now = reader.read().snapshot
            guard confirmed.allSatisfy(now.shows) else { return false }
            let ask = ModelRequest(system: Prompts.completionSystem,
                                   messages: [ChatMessage(role: .user, text: Prompts.completion(task: task, history: history))],
                                   maxTokens: 400)
            guard let r = try? await backend.complete(ask) else { return false }
            stats.modelSeconds += r.seconds
            return Prompts.saysComplete(r.text, history: history)
        }
        func confirmedSummary() -> String {
            confirmed.isEmpty ? "read it for you" : "typed and checked: " + confirmed.map { $0.split(whereSeparator: \.isNewline).joined(separator: ", ") }.joined(separator: "; ")
        }

        for step in 1...options.maxSteps {
            if let r = killSwitch.reason { return finish(.stopped(r)) }
            stats.steps = step
            observer?.stepStarted(step)

            // 1. See.
            let t0 = Date()
            var live = reader.read()
            // The app the task is about can be running with no window open. Opening it again
            // brings its window back, as clicking its Dock icon does.
            let front = live.snapshot.app
            if !live.hasWindow, !options.dryRun, task.localizedCaseInsensitiveContains(front) {
                observer?.info("\(front) has no window open. Opening one.")
                try? await executor.openApp(front)
                live = reader.read()
            }
            var image: CapturedImage? = nil
            let pageHidden = live.snapshot.isBrowser == true && live.pageElementCount == 0
            let thin = live.snapshot.actionableCount < 3 || pageHidden
            if canSee, wantLook || thin, ScreenCapture.hasPermission {
                image = try? await ScreenCapture.capture()
                if image != nil { stats.screenshots += 1 }
            }
            wantLook = options.vision == .always
            let render = live.snapshot.render()
            if let lastRender, lastRender == render, !history.isEmpty {
                remember("(the screen did not change after the last actions)")
            }
            lastRender = render
            let perceive = Date().timeIntervalSince(t0)
            stats.perceiveSeconds += perceive
            observer?.perceived(live.snapshot, seconds: perceive, screenshot: image != nil)

            // 2. Think.
            let prompt = Prompts.step(task: task, history: history, screen: live.snapshot,
                                      launcher: options.launcher, image: image, notes: notes)
            var messages = [ChatMessage(role: .user, text: prompt, image: image?.jpeg)]
            var plan: Plan?
            var response: ModelResponse?
            for attempt in 0..<2 {
                do {
                    let r = try await backend.complete(ModelRequest(system: Prompts.system, messages: messages))
                    stats.modelSeconds += r.seconds
                    response = r
                    plan = try ActionParser.parse(r.text)
                    break
                } catch let e as ParseError {
                    if attempt == 0, let r = response {
                        messages.append(ChatMessage(role: .assistant, text: r.text))
                        messages.append(ChatMessage(role: .user, text: Prompts.repair(error: e.description)))
                    }
                } catch {
                    return finish(.failed("\(error)"))
                }
            }
            if let r = killSwitch.reason { return finish(.stopped(r)) }
            guard let plan, let response else {
                badReplies += 1
                remember("(your reply could not be read as actions)")
                if badReplies >= 3 { return finish(.gaveUp("the model did not return usable actions 3 times")) }
                continue
            }
            badReplies = 0
            observer?.planned(plan, response: response)

            // Stop if the model keeps proposing the same thing.
            let signature = plan.actions.map(\.summary).joined(separator: "|")
            recentPlans.append(signature)
            if recentPlans.count >= 2, recentPlans.suffix(2).first == recentPlans.last, await isComplete() {
                return finish(.done(confirmedSummary()))
            }
            if recentPlans.suffix(3).count == 3, Set(recentPlans.suffix(3)).count == 1 {
                return finish(.gaveUp("stuck repeating: \(signature)"))
            }

            // Never type the same text twice.
            let (actions, heldBack) = repeats.filter(plan.actions, on: live.snapshot)
            if let heldBack {
                let shown = Action.type(text: heldBack, id: nil).summary
                if missing.contains(heldBack) {
                    observer?.info("Skipped: \(shown) didn't work before")
                    remember("\(shown) → skipped: typing this does not work here. Use a different way: open_url, a shortcut, or another element")
                } else {
                    observer?.info("Skipped: already did \(shown)")
                    remember("\(shown) → skipped: you already typed this. If nothing else in the task is left, reply with done")
                }
                if actions.isEmpty, await isComplete() { return finish(.done(confirmedSummary())) }
                if repeats.attempts >= RepeatGuard.maxAttempts, !actions.contains(where: { $0.kind == "done" }) {
                    return finish(.gaveUp("it kept trying to \(shown) again, so it stopped. Check the result"))
                }
            }

            // 3. Act.
            var typedNow: [(String, ElementInfo?)] = []
            defer { for (text, target) in typedNow { repeats.record(text, into: target) } }
            var afterShortcut = false
            var movedOn = false              // something was pressed, so the screen may be changing
            var leftPage = false             // it was something that opens another page
            let inBrowser = live.snapshot.isBrowser == true
            let urlBefore = inBrowser ? live.pageURL : nil
            func settle() async {
                if leftPage { await executor.waitForNewPage(after: live, oldURL: urlBefore) }
                else if movedOn { await executor.waitUntilSteady(upTo: 3, every: 0.3) }
                movedOn = false; leftPage = false
            }
            batch: for planned in actions {
                var action = planned
                // A cmd shortcut (new tab, new note) changes the screen, so numbers from before it
                // are out of date: type where the shortcut put the cursor, and look again before a press.
                if afterShortcut {
                    if case .type(let text, .some) = action { action = .type(text: text, id: nil) }
                    if case .press = action { break batch }
                }
                if case .key(let combo) = action, KeyCombo.parse(combo)?.flags.contains(.maskCommand) == true { afterShortcut = true }
                if let r = killSwitch.reason { return finish(.stopped(r)) }
                switch action {
                case .done(let summary):
                    // Don't take the model's word for it: typed text has to be on the screen.
                    if !missing.isEmpty {
                        let now = reader.read().snapshot
                        missing.removeAll { now.shows($0) }
                    }
                    guard let lost = missing.first else { return finish(.done(summary)) }
                    refusedDone += 1
                    let shown = Action.type(text: lost, id: nil).summary
                    if refusedDone >= 2 {
                        return finish(.gaveUp("it said it was done, but the text it typed is not on the screen (\(shown))"))
                    }
                    observer?.info("Not done yet: the typed text is not on the screen.")
                    remember("done → refused: the text from \(shown) is not on the screen. It went to the wrong place. Put the cursor in the right place and type it again")
                    break batch
                case .ask(let q): return finish(.asked(q))
                case .openApp(let name) where live.hasWindow && live.snapshot.app.caseInsensitiveCompare(name) == .orderedSame:
                    // Small models often reopen the app they are already in. Skip it and carry on.
                    remember("\(action.summary) → already in front, nothing to do. Work in it now")
                    continue
                case .look:
                    wantLook = true
                    remember(canSee ? "look → screenshot next turn" : "look → failed: you can't see images, use the element list")
                    continue
                case .click where image == nil:
                    // Without a screenshot a point is a guess, and a blind click can hit anything.
                    wantLook = canSee
                    observer?.info("Skipped a click: the model has no picture of the screen, so it was guessing.")
                    remember("\(action.summary) → skipped: you have no screenshot, so you can't know what is there. Use press with an id" + (canSee ? ", or click using the screenshot you get next" : ""))
                    break batch
                case .read:
                    if case .block(let why) = policy.evaluate(action, app: live.snapshot.app, target: nil) {
                        remember("read → blocked: \(why)")
                        observer?.info("Blocked: \(why)")
                        break batch
                    }
                    let tr = Date()
                    await settle()
                    let (words, hadOrders) = HiddenOrders.strip(AXReader.text(of: reader.read()))
                    if hadOrders { observer?.info("This page has text addressed to an AI. Left it out.") }
                    guard words.count >= 20 else {
                        wantLook = canSee
                        observer?.info("There was no text to read here.")
                        remember("read → failed: this screen has no readable text" + (canSee ? ". A screenshot comes next" : ""))
                        break batch
                    }
                    guard words != lastRead else {
                        observer?.info("Skipped: already read this page")
                        remember("read → skipped: you already read this page and your notes are above. Do the next part of the task, or reply with done")
                        break batch
                    }
                    do {
                        let r = try await backend.complete(ModelRequest(
                            system: Prompts.notesSystem,
                            messages: [ChatMessage(role: .user, text: Prompts.notes(task: task, page: words))], maxTokens: 500))
                        stats.modelSeconds += r.seconds
                        if let r = killSwitch.reason { return finish(.stopped(r)) }
                        guard let found = Prompts.readNotes(r.text) else {
                            remember("read → failed: no notes came back. Try again")
                            break batch
                        }
                        lastRead = words
                        notes = notes.suffix(2) + [found]
                        stats.actions += 1
                        remember("read the page → ok. Your notes are above")
                        observer?.acted(action, target: nil, note: "\(words.count) characters", seconds: Date().timeIntervalSince(tr), check: .unknown)
                    } catch {
                        return finish(.failed("\(error)"))
                    }
                    break batch
                default: break
                }

                var act = action
                var target: ElementInfo? = nil
                switch action {
                case .press(let id), .type(_, .some(let id)):
                    target = live.snapshot.element(id)
                    if action.kind == "type", target?.role == "search field", !searchAllowed {
                        remember("\(action.summary) → failed: [\(id)] is the search box. Leave out id to type where the cursor is")
                        observer?.info("Skipped typing into the search box.")
                        break batch
                    }
                    if target == nil {
                        remember("\(action.summary) → failed: no element [\(id)] on this screen")
                        break batch
                    }
                case .click(let x, let y):
                    var at = CGPoint(x: x, y: y)
                    if backend.pointsPerThousand, let size = image?.pixelSize {
                        at = CGPoint(x: x / 1000 * size.width, y: y / 1000 * size.height)
                    }
                    let p = image?.toScreenPoints(at) ?? at
                    act = .click(x: p.x, y: p.y)
                    if let hit = AXReader.elementLabel(at: p) {
                        target = ElementInfo(id: 0, role: hit.role, label: hit.label,
                                             frame: CGRect(origin: p, size: .zero))
                    }
                default: break
                }

                if case .type(let text, _) = action, let url = WebAddress.url(typed: text, into: target, in: live.snapshot) {
                    action = .openURL(url: url)
                    act = action
                    target = nil
                }

                // Never use an address the user didn't give.
                var written = ""
                if case .type(let text, _) = act { written = text }
                if case .openURL(let url) = act { written = url }
                if let made = InventedAddress.find(in: written, task: task, screen: live.snapshot) {
                    blocks += 1
                    observer?.info("Blocked: the address \(made) isn't in your task")
                    remember("use address \(made) → blocked: you made it up. Leave it empty. If the task doesn't ask for more, reply with done")
                    if blocks >= 3 { return finish(.stopped("the model kept making up an address")) }
                    break batch
                }
                // Opening the same page again only makes another tab,
                // unless the browser has since gone somewhere else.
                if case .openURL(let url) = act, let before = opened[url.lowercased()],
                   before.times >= 2 || WebAddress.stillThere(now: live.pageURL?.host, landed: before.landed) {
                    observer?.info("Skipped: already opened \(url)")
                    remember("\(act.summary) → skipped: you already opened it. Its address may have changed. Work in the page that is open")
                    break batch
                }
                // Pressing the same button again on the next turn usually opens a second window. Say so
                // once; if the model still wants it (Next, Next, Next), let it.
                if case .press = act, let target, ["button", "link"].contains(target.role), !target.label.isEmpty {
                    let name = act.summary(naming: target)
                    if let last = lastPress, last.name == name, last.step < step, !last.skipped {
                        lastPress = (name, step, true)
                        observer?.info("Skipped: just did \(name)")
                        remember("\(name) → skipped: you already did this and it worked. Look at what changed. If the task is complete, reply with done")
                        break batch
                    }
                    lastPress = (name, step, false)
                } else if case .wait = act {} else {
                    lastPress = nil
                }

                // Don't change a note the user already had without asking.
                if case .type(_, let id) = act, !mayType, !options.dryRun,
                   AXReader.textAreaHasText(id.flatMap { live.handles[$0] }) {
                    killSwitch.disarm()
                    let why = "type into text you already have in \(live.snapshot.app)"
                    let ok = await confirmer?.confirm(act, reason: why) ?? false
                    killSwitch.arm()
                    if !ok { return finish(.declined(why)) }
                }
                if ExistingText.makesNew(act, target: target) || act.kind == "type" { mayType = true }

                switch policy.evaluate(act, app: live.snapshot.app, target: target) {
                case .allow: break
                case .block(let why):
                    blocks += 1
                    remember("\(action.summary) → blocked: \(why)")
                    observer?.info("Blocked: \(why)")
                    if blocks >= 3 { return finish(.stopped("blocked 3 times")) }
                    continue
                case .confirm(let why):
                    killSwitch.disarm()
                    let ok = await confirmer?.confirm(act, reason: why) ?? false
                    killSwitch.arm()
                    if !ok { return finish(.declined(why)) }
                }

                if options.dryRun {
                    remember("\(action.summary) → (dry run, not done)")
                    observer?.acted(act, target: target, note: "dry run", seconds: 0, check: .unknown)
                    continue
                }
                let ta = Date()
                do {
                    let note = try await executor.perform(act, on: live)
                    let dt = Date().timeIntervalSince(ta)
                    stats.actSeconds += dt
                    stats.actions += 1
                    var result = "ok"
                    if case .openURL(let url) = action {
                        opened[url.lowercased()] = (reader.read().pageURL?.host, (opened[url.lowercased()]?.times ?? 0) + 1)
                    }
                    switch act {
                    case .press, .click:
                        movedOn = true
                        if inBrowser, ["row", "link"].contains(target?.role ?? "") { leftPage = true }
                    case .key(let combo):
                        movedOn = true
                        if inBrowser, KeyCombo.parse(combo)?.normalized == "return" { leftPage = true }
                    default: break
                    }
                    var check = TypingCheck.unknown
                    if case .type(let text, _) = action {
                        var typedID: Int?
                        if case .type(_, let id) = action { typedID = id }
                        let field = typedID.flatMap { live.handles[$0] }
                        check = AXReader.checkTyped(text, target: field, searchAllowed: searchAllowed)
                        for _ in 0..<5 where check == .missing {   // the app may still be drawing it
                            try? await Task.sleep(nanoseconds: 120_000_000)
                            check = AXReader.checkTyped(text, target: field, searchAllowed: searchAllowed)
                        }
                        if check == .unknown {
                            // The cursor's field said nothing, so look at the whole screen. An app that
                            // does list its text fields would have shown the text.
                            let now = reader.read().snapshot
                            if now.shows(text) { check = .present }
                            else if now.elements.contains(where: { $0.role == "text area" }) { check = .missing }
                        }
                        if check == .missing, executor.insertDirectly(text, id: typedID, on: live) {
                            try? await Task.sleep(nanoseconds: 200_000_000)
                            check = AXReader.checkTyped(text, target: field, searchAllowed: searchAllowed)
                        }
                        // Text that didn't land may be typed once more; anything else may not.
                        if check != .missing || missing.contains(text) {
                            typedNow.append((text, target ?? live.snapshot.elements.first(where: \.focused)))
                        }
                        switch check {
                        case .present:
                            result = "ok. Checked: the text is in the field now"
                            missing.removeAll { $0 == text }
                            confirmed.append(text)
                        case .missing:
                            result = "did not work: the text is not there"
                            observer?.info("The cursor was on: \(AXReader.focusedRole())")
                            if !missing.contains(text) { missing.append(text) }
                        case .unknown: break
                        }
                    }
                    remember("\(action.summary(naming: target)) → \(result)")
                    observer?.acted(act, target: target, note: note, seconds: dt, check: check)
                    if check == .missing { break batch }
                } catch {
                    remember("\(action.summary) → failed: \(error)")
                    observer?.info("Action failed: \(error)")
                    break batch
                }
                if action.changesScreenALot { break batch }
            }
            // A link or a search takes a moment to show its page. Look too soon and it is the old one.
            if inBrowser, !options.dryRun { await settle() }
        }
        return finish(.gaveUp("reached \(options.maxSteps) steps"))
    }
}
