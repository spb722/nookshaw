#if os(macOS)
import Foundation

/// `~/.local/bin/nook`, a link to the `nook` inside Nookshaw.app: putting the command on PATH without an admin
/// password. Only a link into a Nookshaw app counts as ours; anything else with that name is someone else's and is left
/// alone. The home folder is a parameter so tests use a temporary one.
public struct CommandLineTool: Sendable {
    public enum State: Equatable, Sendable {
        case notInstalled
        /// Ours, pointing at this app's `nook`.
        case installed
        /// Ours, pointing at another Nookshaw that still exists (a dev build, or a copy elsewhere).
        case otherCopy(target: String)
        /// Ours, but the app it points into is gone (moved or deleted).
        case broken(target: String)
        /// A file, folder or link that isn't Nookshaw's.
        case inTheWay
    }

    public enum Problem: Error, Equatable, LocalizedError {
        case inTheWay(String)
        /// App Translocation runs a quarantined app from a random temporary path, which is gone once it quits.
        case translocated
        case failed(String)
        public var errorDescription: String? {
            switch self {
            case .inTheWay(let path): "Another nook is in the way at \(path); Nookshaw leaves it alone."
            case .translocated: "macOS is running Nookshaw from a temporary copy, so the link would break. Move Nookshaw to "
                + "Applications, open it from there, then install."
            case .failed(let why): why
            }
        }
    }

    public let home: URL
    public var folder: URL { home.appendingPathComponent(".local/bin") }
    public var link: URL { folder.appendingPathComponent("nook") }
    /// For the PATH note: `$HOME/.local/bin` as the shell writes it.
    public static let pathLine = #"export PATH="$HOME/.local/bin:$PATH""#

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// Whether `target` is the `nook` of a Nookshaw app: `…/Nookshaw.app/Contents/Helpers/nook` (a dev build's
    /// `build.noindex/Nookshaw.app/…` too).
    public static func isOurs(_ target: String) -> Bool {
        target.hasSuffix("/Nookshaw.app/Contents/Helpers/nook")
    }

    /// Whether `path` is inside a translocated app (`/private/var/folders/…/AppTranslocation/…`).
    public static func isTranslocated(_ path: String) -> Bool { path.contains("/AppTranslocation/") }

    /// The line Settings offers for /usr/local/bin: the path single-quoted for the shell (a `'` in it written as
    /// `'\''`), and no `-f`, so it never replaces another `nook` there. The user runs it with sudo, so it must be exact.
    public static func sudoLine(helper: URL) -> String {
        "sudo ln -s '\(helper.path.replacingOccurrences(of: "'", with: #"'\''"#))' /usr/local/bin/nook"
    }

    /// The link's state, next to `helper` (the running app's `nook`).
    public func state(helper: URL) -> State {
        let manager = FileManager.default
        guard let type = (try? manager.attributesOfItem(atPath: link.path))?[.type] as? FileAttributeType else {
            return .notInstalled
        }
        guard type == .typeSymbolicLink, let target = try? manager.destinationOfSymbolicLink(atPath: link.path) else {
            return .inTheWay
        }
        let resolved = absolute(target)
        guard Self.isOurs(resolved) else { return .inTheWay }
        if !manager.fileExists(atPath: resolved) { return .broken(target: resolved) }
        return Self.samePath(resolved, helper.path) ? .installed : .otherCopy(target: resolved)
    }

    /// Makes the link to `helper`, creating `~/.local/bin` if needed. An existing link of ours (broken, or to another
    /// copy) is pointed at `helper` instead: that's Repair.
    public func install(helper: URL) throws {
        let manager = FileManager.default
        guard !Self.isTranslocated(helper.path) else { throw Problem.translocated }
        switch state(helper: helper) {
        case .installed: return
        case .inTheWay: throw Problem.inTheWay(link.path)
        case .broken, .otherCopy:
            do { try manager.removeItem(at: link) }
            catch { throw Problem.failed("Can't replace the old link: \(error.localizedDescription)") }
        case .notInstalled: break
        }
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            try manager.createSymbolicLink(atPath: link.path, withDestinationPath: helper.path)
        } catch {
            throw Problem.failed("Can't create \(link.path): \(error.localizedDescription)")
        }
    }

    /// Removes the link, only if it's ours; nothing else in `~/.local/bin` changes.
    public func uninstall(helper: URL) throws {
        switch state(helper: helper) {
        case .notInstalled: return
        case .inTheWay: throw Problem.inTheWay(link.path)
        case .installed, .otherCopy, .broken:
            do { try FileManager.default.removeItem(at: link) }
            catch { throw Problem.failed("Can't remove \(link.path): \(error.localizedDescription)") }
        }
    }

    private func absolute(_ target: String) -> String {
        target.hasPrefix("/") ? target : folder.appendingPathComponent(target).standardizedFileURL.path
    }

    private static func samePath(_ a: String, _ b: String) -> Bool {
        URL(fileURLWithPath: a).standardizedFileURL.resolvingSymlinksInPath().path
            == URL(fileURLWithPath: b).standardizedFileURL.resolvingSymlinksInPath().path
    }

    // MARK: PATH

    /// Whether `folder` is one of PATH's entries (`~` and `$HOME` spelled out, a trailing slash ignored).
    public static func path(_ path: String, contains folder: URL, home: URL) -> Bool {
        let wanted = folder.standardizedFileURL.path
        return path.split(separator: ":").contains { entry in
            var entry = String(entry)
            for prefix in ["$HOME", "${HOME}", "~"] where entry == prefix || entry.hasPrefix(prefix + "/") {
                entry = home.path + entry.dropFirst(prefix.count)
            }
            return URL(fileURLWithPath: entry).standardizedFileURL.path == wanted
        }
    }

    /// The login shell's PATH: a GUI app's own PATH is the bare minimum, so the shell is asked, once, with
    /// `$SHELL -l -c 'printf %s "$PATH"'`, no terminal and a time limit. Nil when it fails or takes too long; the caller
    /// then shows the PATH note, the safe default. This runs the user's shell startup files, so call it off the main
    /// thread and only when the Settings row needs it.
    public static func loginShellPath(shell: String, timeout: TimeInterval = 3) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-c", #"printf %s "$PATH""#]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch { return nil }
        // Read while it runs, so a long PATH can't fill the pipe and stall the shell.
        let data = LockedData()
        let reader = Thread { data.set(output.fileHandleForReading.readDataToEndOfFile()) }
        reader.start()
        guard done.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            kill(process.processIdentifier, SIGKILL)
            return nil
        }
        guard process.terminationStatus == 0 else { return nil }
        for _ in 0..<100 where data.get() == nil { Thread.sleep(forTimeInterval: 0.01) }
        guard let bytes = data.get(), let path = String(data: bytes, encoding: .utf8), !path.isEmpty else { return nil }
        return path
    }

    /// The user's login shell: `$SHELL`, else the account's, else zsh (macOS's default).
    public static var loginShell: String {
        if let shell = ProcessInfo.processInfo.environment["SHELL"], !shell.isEmpty { return shell }
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell { return String(cString: shell) }
        return "/bin/zsh"
    }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data?
    func set(_ value: Data) { lock.lock(); data = value; lock.unlock() }
    func get() -> Data? { lock.lock(); defer { lock.unlock() }; return data }
}
#endif
