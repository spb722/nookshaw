import NookshawKit
import Foundation

/// `nook eval-llm <fixture> [model.gguf] [--fake] [--json]`: the AI model evaluation (`LLMEval`, evals/llm) on a
/// local model, run in this binary's own `generate-worker` helper as the app runs it (the model is the argument, else
/// $NOOKSHAW_LLM_MODEL). `--fake` runs it on the fake model that answers every case right, to check the run end to end
/// without one. Exits 1 when a case failed.
func evalLLM(_ args: Arguments) throws -> Int32 {
    guard let path = args.positional.first else {
        throw CLIError("which fixture? e.g. nook eval-llm evals/llm --fake")
    }
    let folder = Arguments.folderURL(path)
    let fixture = try LLMEval.load(folder)
    let provider: any LLMProvider
    var local: LocalLLM?
    if args.flags.contains("--fake") {
        provider = LLMEval.oracle(fixture, folder: folder)
    } else {
        guard let model = args.positional.dropFirst().first ?? ProcessInfo.processInfo.environment["NOOKSHAW_LLM_MODEL"],
              !model.isEmpty else {
            throw CLIError("which model? nook eval-llm \(path) <model.gguf>, or --fake")
        }
        let me = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        var config = LocalLLMConfig.helper(me, model: Arguments.folderURL(model))
        config.idleSeconds = 30
        let llm = LocalLLM(config, label: "Local · \((model as NSString).lastPathComponent)")
        local = llm
        provider = llm
    }
    defer { local?.stop() }
    let outcome = Outcome()
    let done = DispatchSemaphore(value: 0)
    Task {
        do { outcome.report = try await LLMEval.run(fixture, folder: folder, provider: provider) } catch { outcome.error = error }
        done.signal()
    }
    done.wait()
    if let error = outcome.error { throw error }
    guard let report = outcome.report else { return 1 }
    if args.flags.contains("--json") {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        print(String(decoding: try encoder.encode(report), as: UTF8.self))
    } else {
        for result in report.results {
            print("\(result.passed ? "ok  " : "FAIL") \(result.kind.padding(toLength: 10, withPad: " ", startingAt: 0)) "
                  + "\(result.id)" + (result.note.isEmpty ? "" : "  (\(result.note))"))
        }
        print("")
        print(report.summary)
    }
    return report.passed == report.results.count ? 0 : 1
}

private final class Outcome: @unchecked Sendable {
    var report: LLMEval.Report?
    var error: Error?
}
