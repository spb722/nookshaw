import Testing
@testable import NookshawKit

@Suite struct LocationTextTests {
    @Test func rootAndLastFolder() {
        #expect(LocationText.breadcrumb(path: "/work/files/old/2026/screenshots/shot.png", root: "/work/files")
                == "files › screenshots")
        #expect(LocationText.breadcrumb(path: "/work/files/shot.png", root: "/work/files/") == "files")
        #expect(LocationText.breadcrumb(path: "/work/files", root: "/work/files") == "files")
        #expect(LocationText.breadcrumb(path: "/work/files/old/../shot.png", root: "/work/files") == "files")
    }

    @Test func outsideRootDoesNotClaimTheSearchRoot() {
        #expect(LocationText.breadcrumb(path: "/other/docs/notes.txt", root: "/work/files") == "other › docs")
        #expect(LocationText.breadcrumb(path: "/work/files-other/notes.txt", root: "/work/files") == "work › files-other")
        #expect(LocationText.breadcrumb(path: "/notes.txt", root: "/work/files") == "/")
        #expect(LocationText.breadcrumb(path: "notes.txt", root: "") == "")
    }

    @Test func abbreviatesHomeAndKeepsShortPaths() {
        let home = "/Users/me"
        #expect(LocationText.abbreviated(path: home + "/Library/Application Support/Nookshaw/Index", home: home)
                == "~/Library/…/Nookshaw/Index")
        #expect(LocationText.abbreviated(path: home + "/Library/Nookshaw/Index", home: home)
                == "~/Library/Nookshaw/Index")
        #expect(LocationText.abbreviated(path: home + "/Documents", home: home) == "~/Documents")
        #expect(LocationText.abbreviated(path: home + "/", home: home) == "~")
        #expect(LocationText.abbreviated(path: "~/Library/Application Support/Nookshaw/Index", home: "~")
                == "~/Library/…/Nookshaw/Index")
    }

    @Test func pathsOutsideHomeKeepTheirAnchor() {
        #expect(LocationText.abbreviated(path: "/Volumes/Work/Projects/Nookshaw/Index", home: "/Users/me")
                == "/Volumes/…/Nookshaw/Index")
        #expect(LocationText.abbreviated(path: "/Users/me-too/Index", home: "/Users/me") == "/Users/me-too/Index")
        #expect(LocationText.abbreviated(path: "work/a/b/c", home: "/Users/me") == "work/…/b/c")
        #expect(LocationText.abbreviated(path: "", home: "") == "")
        #expect(LocationText.abbreviated(path: "/", home: "/Users/me") == "/")
    }

    @Test func unicodeNames() {
        #expect(LocationText.breadcrumb(path: "/家/資料/昔/写真🧑🏽‍💻/画像.png", root: "/家/資料") == "資料 › 写真🧑🏽‍💻")
        #expect(LocationText.abbreviated(path: "/家/資料/昔/写真🧑🏽‍💻/画像.png", home: "/家")
                == "~/資料/…/写真🧑🏽‍💻/画像.png")
    }

    @Test func driveLikeFoldersKeepTheirOriginalAnchor() {
        #expect(LocationText.abbreviated(path: "/C:/files/x.png", home: "") == "/C:/files/x.png")
        #expect(LocationText.abbreviated(path: "/ab:/files/x.png", home: "") == "/ab:/files/x.png")
        #expect(LocationText.abbreviated(path: "1:/a/b/c", home: "") == "1:/…/b/c")
        #expect(LocationText.abbreviated(path: "é:/a/b/c", home: "") == "é:/…/b/c")
        #expect(LocationText.abbreviated(path: "z:/a/b/c", home: "") == "z:/a/b/c")
        #expect(LocationText.breadcrumb(path: "/C:/x.png", root: "C:/") == "C:")
    }

    @Test func rootOnlyHomeIsNotAbbreviated() {
        #expect(LocationText.abbreviated(path: "/Users/me/a", home: "/") == "/Users/me/a")
        #expect(LocationText.abbreviated(path: "/", home: "/") == "/")
        #expect(LocationText.abbreviated(path: "C:/Users/me/a", home: "C:/") == "C:/Users/me/a")
        #expect(LocationText.abbreviated(path: "/Users/me/a", home: "/Users/..") == "/Users/me/a")
    }

    @Test func windowsSeparatorsOnAnyHost() {
        #expect(LocationText.breadcrumb(path: #"C:\Users\me\files\old\shots\shot.png"#,
                                        root: #"C:\Users\me\files"#) == "files › shots")
        #expect(LocationText.breadcrumb(path: #"C:\Users\me\files\shot.png"#,
                                        root: "C:/Users/me/files/") == "files")
        #expect(LocationText.abbreviated(path: #"C:\Users\me\Library\Application Support\Nookshaw\Index"#,
                                         home: #"C:\Users\me"#) == "~/Library/…/Nookshaw/Index")
        #expect(LocationText.abbreviated(path: #"D:\Work\a\Nookshaw\Index"#, home: #"C:\Users\me"#)
                == "D:/Work/…/Nookshaw/Index")
        #expect(LocationText.abbreviated(path: #"\\server\share\a\b\Index"#, home: #"C:\Users\me"#)
                == "//server/…/b/Index")
    }
}
