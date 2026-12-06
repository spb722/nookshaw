#if os(macOS)
import Foundation
import Testing
@testable import NookshawKit

/// Install, uninstall and repair against a temporary home folder: never the real `~/.local/bin`.
@Suite struct CommandLineToolTests {
    private final class Home {
        let url: URL
        let app: URL
        var helper: URL { app.appendingPathComponent("Contents/Helpers/nook") }
        init() throws {
            url = FileManager.default.temporaryDirectory.appendingPathComponent("clt-" + UUID().uuidString)
            app = url.appendingPathComponent("Apps/Nookshaw.app")
            try FileManager.default.createDirectory(at: app.appendingPathComponent("Contents/Helpers"),
                                                    withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: app.appendingPathComponent("Contents/Helpers/nook").path, contents: Data())
        }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    @Test func freshInstallCreatesFolderAndLink() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        #expect(tool.link.path.hasPrefix(home.url.path))
        #expect(tool.state(helper: home.helper) == .notInstalled)
        try tool.install(helper: home.helper)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: tool.link.path) == home.helper.path)
        #expect(tool.state(helper: home.helper) == .installed)
        try tool.install(helper: home.helper)   // again: nothing to do
        #expect(tool.state(helper: home.helper) == .installed)
    }

    @Test func translocatedAppRefused() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        let helper = URL(fileURLWithPath: "/private/var/folders/xy/T/AppTranslocation/1234/d/Nookshaw.app/Contents/Helpers/nook")
        #expect(throws: CommandLineTool.Problem.translocated) { try tool.install(helper: helper) }
        #expect(tool.state(helper: helper) == .notInstalled)
        #expect(!CommandLineTool.isTranslocated(home.helper.path))
    }

    @Test func sudoLineQuotesThePath() {
        let helper = URL(fileURLWithPath: "/Users/bob/Bob's Apps/Nookshaw.app/Contents/Helpers/nook")
        #expect(CommandLineTool.sudoLine(helper: helper)
                == #"sudo ln -s '/Users/bob/Bob'\''s Apps/Nookshaw.app/Contents/Helpers/nook' /usr/local/bin/nook"#)
    }

    @Test func foreignFileLeftAlone() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        try FileManager.default.createDirectory(at: tool.folder, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho mine\n".utf8).write(to: tool.link)
        #expect(tool.state(helper: home.helper) == .inTheWay)
        #expect(throws: CommandLineTool.Problem.inTheWay(tool.link.path)) { try tool.install(helper: home.helper) }
        #expect(throws: CommandLineTool.Problem.inTheWay(tool.link.path)) { try tool.uninstall(helper: home.helper) }
        #expect(try String(contentsOf: tool.link, encoding: .utf8) == "#!/bin/sh\necho mine\n")
    }

    @Test func foreignLinkLeftAlone() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        try FileManager.default.createDirectory(at: tool.folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: tool.link.path, withDestinationPath: "/opt/other/bin/nook")
        #expect(tool.state(helper: home.helper) == .inTheWay)
        #expect(throws: CommandLineTool.Problem.self) { try tool.uninstall(helper: home.helper) }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: tool.link.path) == "/opt/other/bin/nook")
    }

    @Test func uninstallRemovesOnlyTheLink() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        try tool.install(helper: home.helper)
        let neighbour = tool.folder.appendingPathComponent("other-tool")
        try Data("x".utf8).write(to: neighbour)
        try tool.uninstall(helper: home.helper)
        #expect(tool.state(helper: home.helper) == .notInstalled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: tool.folder.path) == ["other-tool"])
        try tool.uninstall(helper: home.helper)   // nothing there: fine
    }

    @Test func brokenLinkReportedAndRepaired() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        let moved = home.url.appendingPathComponent("Old/Nookshaw.app/Contents/Helpers/nook")
        try FileManager.default.createDirectory(at: tool.folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: tool.link.path, withDestinationPath: moved.path)
        #expect(tool.state(helper: home.helper) == .broken(target: moved.path))
        try tool.install(helper: home.helper)   // Repair
        #expect(tool.state(helper: home.helper) == .installed)
    }

    @Test func linkToAnotherCopyIsOurs() throws {
        let home = try Home()
        let tool = CommandLineTool(home: home.url)
        let other = try Home()
        try tool.install(helper: other.helper)
        #expect(tool.state(helper: home.helper) == .otherCopy(target: other.helper.path))
        try tool.install(helper: home.helper)
        #expect(tool.state(helper: home.helper) == .installed)
    }

    @Test func pathEntries() {
        let home = URL(fileURLWithPath: "/Users/someone")
        let folder = home.appendingPathComponent(".local/bin")
        #expect(CommandLineTool.path("/usr/bin:/Users/someone/.local/bin:/bin", contains: folder, home: home))
        #expect(CommandLineTool.path("/usr/bin:/Users/someone/.local/bin/", contains: folder, home: home))
        #expect(CommandLineTool.path("$HOME/.local/bin:/usr/bin", contains: folder, home: home))
        #expect(CommandLineTool.path("~/.local/bin", contains: folder, home: home))
        #expect(!CommandLineTool.path("/usr/bin:/bin:/usr/local/bin", contains: folder, home: home))
        #expect(!CommandLineTool.path("/Users/someone/.local/bin2", contains: folder, home: home))
        #expect(!CommandLineTool.path("", contains: folder, home: home))
    }

    @Test func loginShellPathAndTimeout() throws {
        let home = try Home()
        let shell = home.url.appendingPathComponent("fake-shell")
        try Data("#!/bin/sh\nprintf %s /opt/x/bin:/usr/bin\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)
        #expect(CommandLineTool.loginShellPath(shell: shell.path) == "/opt/x/bin:/usr/bin")
        let slow = home.url.appendingPathComponent("slow-shell")
        try Data("#!/bin/sh\nsleep 10\n".utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        let started = Date()
        #expect(CommandLineTool.loginShellPath(shell: slow.path, timeout: 0.5) == nil)
        #expect(Date().timeIntervalSince(started) < 3)
        #expect(CommandLineTool.loginShellPath(shell: home.url.appendingPathComponent("missing").path) == nil)
    }
}
#endif
