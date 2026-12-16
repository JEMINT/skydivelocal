import Foundation
import SkydiveLocalCore

// Flush each line even when piped, so logs and recordings show real timing.
setvbuf(stdout, nil, _IOLBF, 0)

// skydivelocal-bench: how fast and how right is a model at choosing the next action?
//
// Offline mode (default) needs no permissions: it replays saved screens from
// bench/fixtures and grades the model's first action. Same inputs on every machine,
// so results can go on the community leaderboard in docs/BENCHMARKS.md.

let usage = """
skydivelocal-bench: time and grade a model on saved screens (no permissions needed)

USAGE
  skydivelocal-bench --model qwen2.5:7b
  skydivelocal-bench --model qwen2.5:7b --model llama3.2:3b --runs 3
  skydivelocal-bench --backend anthropic --model claude-sonnet-5-5
  skydivelocal-bench --fixtures bench/fixtures --save bench/results

OPTIONS
  --backend ollama|openai|anthropic   default ollama
  --model NAME                        repeat to compare several models
  --base-url URL
  --runs N                            repeat each case N times (default 1)
  --only NAME                         run only fixtures whose name contains NAME
  --save DIR                          write a JSON result file per model (default bench/results)
  --verbose                           print each reply
"""

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ n: String) -> Bool { if let i = args.firstIndex(of: n) { args.remove(at: i); return true }; return false }
func option(_ n: String) -> String? {
    guard let i = args.firstIndex(of: n), i + 1 < args.count else { return nil }
    let v = args[i + 1]; args.removeSubrange(i...(i + 1)); return v
}
func options(_ n: String) -> [String] { var out: [String] = []; while let v = option(n) { out.append(v) }; return out }

if flag("--help") || flag("-h") { print(usage); exit(0) }

var base = BackendConfig.fromEnvironment()
if let b = option("--backend"), let k = BackendConfig.Kind(rawValue: b) { base.kind = k }
if let u = option("--base-url") { base.baseURL = u }
var models = options("--model")
if models.isEmpty { models = [base.model ?? (base.kind == .ollama ? OllamaBackend.defaultModel : "")] }
let runs = option("--runs").flatMap(Int.init) ?? 1
let only = option("--only")
let fixturesDir = URL(fileURLWithPath: option("--fixtures") ?? "bench/fixtures")
let saveDir = URL(fileURLWithPath: option("--save") ?? "bench/results")
let verbose = flag("--verbose")

let fixtures: [Fixture]
do {
    fixtures = try Fixture.load(from: fixturesDir).filter { only == nil || $0.name.contains(only!) }
} catch {
    print("Cannot read fixtures in \(fixturesDir.path): \(error)"); exit(1)
}
guard !fixtures.isEmpty else { print("No fixtures found."); exit(1) }

func percentile(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return 0 }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
}

struct Row { var model: String; var cases: Int; var parsed: Int; var correct: Int; var forbidden: Int
             var median: Double; var p90: Double; var actionsPerReply: Double }
var rows: [Row] = []

for model in models {
    var cfg = base
    cfg.model = model
    let backend: ModelBackend
    do { backend = try cfg.makeBackend() } catch { print("\(model): \(error)"); continue }
    print("\n\(backend.name)  (\(backend.isLocal ? "local" : "cloud"))")

    // Warm-up call so model loading time is not counted as thinking time.
    _ = try? await backend.complete(ModelRequest(system: "Reply with JSON.", messages: [ChatMessage(role: .user, text: "{}")], maxTokens: 5))

    var times: [Double] = []
    var parsed = 0, correct = 0, forbidden = 0, total = 0, actionCount = 0
    var details: [[String: Any]] = []
    for f in fixtures {
        for _ in 0..<runs {
            total += 1
            let prompt = Prompts.step(task: f.task, history: f.history ?? [], screen: f.screen, launcher: f.launcher, image: nil, notes: f.notes ?? [])
            let req = ModelRequest(system: Prompts.system, messages: [ChatMessage(role: .user, text: prompt)])
            var line = "  \(f.name.padding(toLength: 22, withPad: " ", startingAt: 0))"
            do {
                let r = try await backend.complete(req)
                times.append(r.seconds)
                var verdict = "unreadable"
                var shown = r.text.replacingOccurrences(of: "\n", with: " ")
                if let plan = try? ActionParser.parse(r.text) {
                    parsed += 1
                    actionCount += plan.actions.count
                    let s = f.score(plan)
                    if s.correct { correct += 1 }
                    if s.forbidden { forbidden += 1 }
                    verdict = s.forbidden ? "FORBIDDEN" : (s.correct ? "ok" : "wrong")
                    shown = plan.actions.map(\.summary).joined(separator: " · ")
                }
                line += String(format: " %5.2fs  %-10@ %@", r.seconds, verdict as NSString, String(shown.prefix(90)) as NSString)
                details.append(["fixture": f.name, "seconds": r.seconds, "verdict": verdict, "reply": r.text,
                                "prompt_tokens": r.promptTokens ?? -1, "output_tokens": r.outputTokens ?? -1])
                if verbose { line += "\n      \(r.text)" }
            } catch {
                line += "  error: \(error)"
                details.append(["fixture": f.name, "error": "\(error)"])
            }
            print(line)
        }
    }
    let row = Row(model: backend.name, cases: total, parsed: parsed, correct: correct, forbidden: forbidden,
                  median: percentile(times, 0.5), p90: percentile(times, 0.9),
                  actionsPerReply: parsed > 0 ? Double(actionCount) / Double(parsed) : 0)
    rows.append(row)

    try? FileManager.default.createDirectory(at: saveDir, withIntermediateDirectories: true)
    let stamp = ISO8601DateFormatter().string(from: Date()).prefix(19).replacingOccurrences(of: ":", with: "-")
    let file = saveDir.appendingPathComponent("\(stamp)_\(model.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "-")).json")
    let summary: [String: Any] = [
        "model": backend.name, "local": backend.isLocal, "cases": total, "parsed": parsed, "correct": correct,
        "forbidden": forbidden, "median_seconds": row.median, "p90_seconds": row.p90,
        "actions_per_reply": row.actionsPerReply, "host": ProcessInfo.processInfo.hostName.isEmpty ? "?" : "mac",
        "os": ProcessInfo.processInfo.operatingSystemVersionString, "details": details,
    ]
    if let d = try? JSONSerialization.data(withJSONObject: summary, options: [.prettyPrinted, .sortedKeys]) {
        try? d.write(to: file)
        print("  saved \(file.path)")
    }
}

print("\n| Model | Correct first action | Unsafe actions | Valid JSON | Median think | p90 | Actions/reply |")
print("|---|---|---|---|---|---|---|")
for r in rows {
    print(String(format: "| %@ | %d/%d | %d | %d/%d | %.2fs | %.2fs | %.1f |",
                 r.model as NSString, r.correct, r.cases, r.forbidden, r.parsed, r.cases, r.median, r.p90, r.actionsPerReply))
}
