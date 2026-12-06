import NookshawKit
import Foundation

// The user commands: they talk to the running Nookshaw app over its control socket (`ControlClient`), and never open
// the index or the model themselves. They're dispatched before the developer commands, whose names they don't share.

let userUsage = """
    Commands (they use the running Nookshaw app; --json prints JSON for scripts, --launch starts Nookshaw first):

      nook open [words...]                    show the search panel, with the words typed in
      nook find <words>... [-n 10] [--code]   print the best matches from Nookshaw's index; --code searches code
      nook clip [list|search <words>|copy <n>|clear]
                                              clipboard history (careful: clips can hold passwords)
      nook lock                               lock the keyboard for cleaning
      nook next | meetings | join [n]         your next meeting, today's meetings, join one
      nook shelf [add <paths>...|list|clear] the drop shelf
      nook dupes [folder]                     find duplicate files (never deletes)
      nook ask "<question>"                   ask about your files (local AI)
      nook completion zsh                     print a zsh completion script
      nook help [command]                     this, or one command's usage

    Exit codes: 0 done, 1 error, 2 wrong usage, 3 Nookshaw not running, 4 not in this version, 5 turned off or
    missing permission, 6 Nookshaw and nook don't match (update one), 7 nothing found.
    """

/// `nook help <command>`.
let commandHelp: [String: String] = [
    "open": """
        usage: nook open [words...] [--launch]
          Shows Nookshaw's search panel, as the shortcut does, with the words typed in.
        """,
    "find": """
        usage: nook find <words>... [-n 10] [--code] [--json] [--launch]
          Prints the best matches from the running Nookshaw's index, best first, with the page, time or lines where
          known. -n: how many (default 10). --code: search the code index. --json: the rows of `nook search --json`.
          Exits 7 when nothing matches.
        """,
    "clip": """
        usage: nook clip [list|search <words>|copy <n>|copy id:<id>|clear] [--full] [--json] [--yes]
          Clipboard history, newest first. list shows the latest 20, and search the clips that match, each with its
          number and its first line, cut to 80 characters (--full: all of it); copy puts clip n (its number in list)
          back on the clipboard without printing it, and says which clip that was (a copy since list shifts the
          numbers; scripts use the id from --json instead); clear empties the history but keeps pinned clips (it asks
          first; scripts add --yes). Exits 5 when clipboard history is off, 7 when nothing is there or matches.
          Note: clips can contain sensitive text such as passwords, and what this prints stays in your terminal's
          scrollback and in any shell log.
        """,
    "lock": """
        usage: nook lock [--json]
          Locks the keyboard for cleaning, as the menu item does: press Esc 5 times within 3 seconds to unlock, or
          wait for it to end by itself (Settings → Keyboard Lock). Needs Nookshaw to have Accessibility permission;
          exits 5 and says how to grant it when it hasn't.
        """,
    "next": """
        usage: nook next [--json]
          Your next meeting (or the one on now), with its time and link. Exits 5 when Meetings is off or Nookshaw
          can't read your calendars, and 7 when there's no meeting left today or tomorrow.
        """,
    "meetings": """
        usage: nook meetings [--json]
          The rest of today's meetings, numbered for `nook join n`; all-day events first. Exits 5 like next,
          and 7 when there are none.
        """,
    "join": """
        usage: nook join [n] [--json]
          Opens a meeting's link as the menu's Join does (Zoom in its app when it's there, others in the browser):
          meeting n of `nook meetings`, or the next one. Exits 1 when it has no link, 7 when there's no meeting.
        """,
    "shelf": """
        usage: nook shelf [add <paths>...|list|clear] [--json]
          The drop shelf. With no action it shows the shelf. add puts files or folders on it (paths are relative to
          where you are and must exist; they're only referenced, never opened or run); list prints what's on it
          (exits 7 when it's empty); clear empties it (your files aren't touched).
        """,
    "dupes": """
        usage: nook dupes [folder] [--json]
          Looks for duplicate files in Nookshaw's folders (or in one of them) with the Duplicates window's own scan:
          it follows the same power rules, so it may say "waiting: on battery" and go on when it may. Prints the
          groups, the suggested copy to keep first. It never deletes anything: review and move copies to the Trash
          in Nookshaw's Duplicates window. Exits 7 when there are no duplicates.
        """,
    "ask": """
        usage: nook ask "<question>" [--json]
          Asks about your files with Nookshaw's local AI model, as the Ask window does, and prints the answer as it
          comes, then its sources. The model runs only for this question and is unloaded when idle, as in the app.
          Exits 5 when AI is off, the local model isn't there, or the Mac is too warm or on battery for it. With a
          cloud provider it also exits 5: Nookshaw asks before sending your files to one, so ask in Nookshaw's Ask window.
          Exits 7 when the answer isn't in your files.
        """,
    "completion": """
        usage: nook completion zsh
          Prints a zsh completion script. To use it:
            mkdir -p ~/.zfunc && nook completion zsh > ~/.zfunc/_nook
          and in ~/.zshrc, before compinit: fpath=(~/.zfunc $fpath)
        """,
    "help": "usage: nook help [command]",
]

/// Runs a user command and gives its exit code; nil when `command` isn't one (a developer command, or a bare `help`).
func userCommand(_ command: String, _ rest: [String]) -> Int32? {
    switch command {
    case "help":
        guard let topic = rest.first else { return nil }
        guard let text = commandHelp[topic] else {
            stderr("nook: no command \(topic); `nook help` lists them")
            return 2
        }
        print(text)
        return 0
    case "completion":
        guard rest == ["zsh"] else {
            stderr(commandHelp["completion"]!)
            return 2
        }
        print(zshCompletion, terminator: "")
        return 0
    case _ where ControlCommands.names.contains(command):
        #if os(macOS)
        return runControl(command, rest)
        #else
        stderr("nook \(command): only on the Mac for now")
        return 4
        #endif
    default:
        return nil
    }
}

func stderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

#if os(macOS)

/// A user command's request from its arguments. Throws a `usage` failure when they don't fit (the command's usage is
/// printed, exit 2), or another failure (a path that isn't there).
private func controlRequest(_ command: String, _ args: Arguments) throws -> ControlRequest {
    let words = args.positional.joined(separator: " ")
    switch command {
    case "open":
        return ControlRequest(cmd: "open", args: words.isEmpty ? [:] : ["q": .string(words)])
    case "find":
        let limit = args.values["-n"].map { Int($0) ?? 0 } ?? 10
        guard !words.trimmingCharacters(in: .whitespaces).isEmpty, limit > 0 else {
            throw ControlFailure(.usage, "Find what? nook find <words>")
        }
        var fields: [String: ControlValue] = ["q": .string(words), "limit": .integer(Int64(limit))]
        if args.code { fields["code"] = .bool(true) }
        return ControlRequest(cmd: "find", args: fields)
    case "clip" where args.positional.first == "clear" && !args.flags.contains("--yes"):
        // Clearing deletes the history: a person at the terminal is asked, a script must say --yes.
        guard isatty(STDIN_FILENO) != 0 else {
            throw ControlFailure(.usage, "nook clip clear deletes the clipboard history; add --yes to go ahead.")
        }
        FileHandle.standardError.write(Data("Clear Nookshaw's clipboard history? Pinned clips stay. [y/N] ".utf8))
        guard let answer = readLine(), ["y", "yes"].contains(answer.lowercased()) else {
            throw ControlFailure(.usage, "Nothing cleared.")
        }
        return ControlRequest(cmd: "clip", args: ["argv": .array([.string("clear")]), "yes": .bool(true)])
    case "clip":
        // Its words and flags as given; clipboard history checks its own (`5.1` in the change).
        var fields: [String: ControlValue] = ["argv": .array(args.positional.map(ControlValue.string))]
        for flag in ["--full", "--yes"] where args.flags.contains(flag) { fields[String(flag.dropFirst(2))] = .bool(true) }
        return ControlRequest(cmd: command, args: fields)
    default:
        // Paths are made absolute here, where the working folder is known, and must exist.
        return try FeatureCommands.request(command, words: args.positional,
                                           workingDirectory: FileManager.default.currentDirectoryPath)
    }
}

private func runControl(_ command: String, _ rest: [String]) -> Int32 {
    let args: Arguments
    do { args = try Arguments(rest[...]) } catch {
        stderr("nook \(command): \(error)")
        return 2
    }
    if args.flags.contains("-h") || args.flags.contains("--help") {
        print(commandHelp[command] ?? userUsage)
        return 0
    }
    let request: ControlRequest
    do { request = try controlRequest(command, args) } catch let failure as ControlFailure {
        stderr(failure.code == .usage ? failure.message + "\n" + (commandHelp[command] ?? "") : failure.message)
        return failure.exitCode
    } catch {
        stderr("nook \(command): \(error)")
        return 1
    }
    let json = args.flags.contains("--json")
    let client = ControlClient(path: controlSocketPath)
    do {
        if args.flags.contains("--launch") { try launchIfNeeded(client) }
        let final = try client.send(request, idleTimeout: ControlCommands.idleTimeout(for: command)) { event in
            if !json { printEvent(event) }
        }
        guard final.ok, let result = final.result else {
            let failure = final.error ?? ControlFailure(.failed, "Nookshaw gave no answer.")
            stderr(failure.code == .empty && command == "find" ? "No matches." : failure.message)
            return failure.exitCode
        }
        if json { printJSON(result) } else { printResult(command, result) }
        return 0
    } catch let failure as ControlFailure {
        stderr(failure.message)
        return failure.exitCode
    } catch {
        stderr("nook \(command): \(error)")
        return 1
    }
}

/// `NOOKSHAW_CONTROL_SOCKET` (tests and dev builds), else the app's own.
private var controlSocketPath: String {
    if let path = ProcessInfo.processInfo.environment["NOOKSHAW_CONTROL_SOCKET"], !path.isEmpty {
        return (path as NSString).expandingTildeInPath
    }
    return ControlCommands.defaultSocket.path
}

// MARK: --launch

/// Starts Nookshaw when nothing answers, then asks `hello` every 250 ms for up to 10 s (`ControlClient.helloOrLaunch`).
private func launchIfNeeded(_ client: ControlClient) throws {
    try client.helloOrLaunch {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = launchArguments()
        open.standardOutput = FileHandle.nullDevice
        open.standardError = FileHandle.nullDevice
        try open.run()
        open.waitUntilExit()
    }
}

/// `open <the .app this nook is in>`, through the ~/.local/bin link; else the app by its bundle id. With
/// NOOKSHAW_CONTROL_SOCKET set (a dev run), the app gets it as -controlSocket, plus $NOOKSHAW_LAUNCH_ARGS, so it never takes
/// the real socket.
private func launchArguments() -> [String] {
    var arguments: [String]
    if let app = enclosingApp() { arguments = ["-n", app.path] } else { arguments = ["-b", "com.spb722.Nookshaw"] }
    if let socket = ProcessInfo.processInfo.environment["NOOKSHAW_CONTROL_SOCKET"], !socket.isEmpty {
        arguments += ["--args", "-controlSocket", (socket as NSString).expandingTildeInPath]
        arguments += (ProcessInfo.processInfo.environment["NOOKSHAW_LAUNCH_ARGS"] ?? "")
            .split(separator: " ").map(String.init)
    } else if arguments.first == "-n" {
        arguments.removeFirst()   // the real app: open it as usual, never a second copy
    }
    return arguments
}

private func enclosingApp() -> URL? {
    guard var url = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
    while url.path != "/" {
        url.deleteLastPathComponent()
        if url.pathExtension == "app" { return url }
    }
    return nil
}

// MARK: Output

private func printJSON(_ value: ControlValue) {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    guard let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) else { return }
    print(text)
}

/// Streamed text (an answer) goes to standard output as it comes; progress to standard error.
private func printEvent(_ event: ControlEvent) {
    if case .string(let text) = event.fields["text"] {
        FileHandle.standardOutput.write(Data(text.utf8))
    } else if case .string(let message) = event.fields["message"] {
        stderr(message)
    }
}

private func printResult(_ command: String, _ result: ControlValue) {
    switch (command, result) {
    case ("find", .array(let rows)):
        for (rank, row) in rows.enumerated() {
            guard case .object(let fields) = row, case .string(let path) = fields["path"] else { continue }
            let place = placeText(fields)
            print("\(rank + 1). \(tilde(path))" + (place.isEmpty ? "" : "  (\(place))"))
        }
    case ("open", _):
        break
    case ("clip", .array(let rows)):
        printClips(rows)
    case (_, _) where FeatureCommands.text(command, result) != nil:
        print(FeatureCommands.text(command, result)!)
    case (_, .string(let text)):
        print(text)
    case (_, .object(let fields)) where fields["message"] != nil:
        if case .string(let message) = fields["message"] { print(message) }
    default:
        printJSON(result)
    }
}

/// `clip list` and `clip search`: "3. [text] preview" (a * for pinned), or with --full each clip's whole text under
/// its number.
private func printClips(_ rows: [ControlValue]) {
    for row in rows {
        guard case .object(let fields) = row else { continue }
        let number = if case .integer(let n) = fields["n"] { "\(n)." } else { "-." }
        let kind = if case .string(let kind) = fields["kind"] { kind } else { "?" }
        let pinned = fields["pinned"] == .bool(true) ? "*" : ""
        if case .string(let text) = fields["text"] {
            print("\(number) [\(kind)]\(pinned)")
            print(text)
            print("")
        } else if case .string(let preview) = fields["preview"] {
            print("\(number) [\(kind)]\(pinned) \(preview)")
        }
    }
}

/// Where in the file a `find` row points, as `location` words it for `nook search`.
private func placeText(_ fields: [String: ControlValue]) -> String {
    func number(_ key: String) -> Double? {
        switch fields[key] {
        case .integer(let value): Double(value)
        case .number(let value): value
        default: nil
        }
    }
    guard case .string(let raw) = fields["segment"], let segment = SegmentKind(rawValue: raw) else { return "" }
    let loc = number("loc"), end = number("loc_end")
    switch segment {
    case .page, .pageImage: return loc.map { "p. \(Int($0))" } ?? ""
    case .audio, .frame: return loc.map { "at \(clock($0))" + (segment == .audio ? " (sound)" : "") } ?? ""
    case .chunk: return loc.map { "part \(Int($0))" } ?? ""
    case .lines: return loc.map { "lines \(Int($0))–\(Int(end ?? $0))" } ?? ""
    case .cells: return loc.map { $0 == end ? "cell \(Int($0))" : "cells \(Int($0))–\(Int(end ?? $0))" } ?? ""
    case .ocr: return "text in image"
    default: return ""
    }
}

#endif

// MARK: Completion

let zshCompletion = #"""
    #compdef nook
    # nook's zsh completion: nook completion zsh > ~/.zfunc/_nook

    _nook() {
      local -a commands developer
      commands=(
        'open:show the search panel'
        'find:print the best matches from Nookshaw'"'"'s index'
        'clip:clipboard history'
        'lock:lock the keyboard for cleaning'
        'next:your next meeting'
        'meetings:today'"'"'s meetings'
        'join:join a meeting'
        'shelf:the drop shelf'
        'dupes:find duplicate files'
        'ask:ask about your files'
        'completion:print a completion script'
        'help:show help'
      )
      developer=(estimate index search status speed eval)
      if (( CURRENT == 2 )); then
        _describe -t commands 'nook command' commands
        _describe -t developer 'developer command' developer
        return
      fi
      local -a common=('--json[print JSON]' '--launch[start Nookshaw first]' '(-h --help)'{-h,--help}'[show usage]')
      case $words[2] in
        open) _arguments -s $common '*:words: ' ;;
        find) _arguments -s $common '-n[how many results]:count:' '--code[search the code index]' '*:words: ' ;;
        clip)
          if (( CURRENT == 3 )); then
            local -a subs=('list:recent clips' 'search:search the clips' 'copy:put clip n on the clipboard' 'clear:empty the history')
            _describe -t subcommands 'clip command' subs
          else
            _arguments -s $common '--full[whole clips]' '--yes[no question]' '*: : '
          fi ;;
        shelf)
          if (( CURRENT == 3 )); then
            local -a subs=('add:put files on the shelf' 'list:what is on the shelf' 'clear:empty the shelf')
            _describe -t subcommands 'shelf command' subs
          elif [[ $words[3] == add ]]; then
            _files
          else
            _arguments -s $common
          fi ;;
        join) _arguments -s $common '1:meeting number: ' ;;
        lock|next|meetings) _arguments -s $common ;;
        dupes) _arguments -s $common '1:folder:_files -/' ;;
        ask) _arguments -s $common '1:question: ' ;;
        completion) _values 'shell' zsh ;;
        help) _describe -t commands 'command' commands ;;
        *) _files ;;
      esac
    }

    _nook "$@"

    """#
