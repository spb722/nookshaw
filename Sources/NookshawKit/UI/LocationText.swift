/// Short locations for display only; callers keep the original path for revealing and tooltips.
public enum LocationText {
    /// `path` is a file. Inside `root`, show the root's name and the last containing folder.
    /// Outside it, fall back to the last two containing folders.
    public static func breadcrumb(path: String, root: String) -> String {
        let path = Path(path), root = Path(root)
        let rootName = root.components.last ?? root.anchor
        if path.isInside(root) {
            guard path.components.count > root.components.count + 1,
                  let folder = path.components.dropLast().last else { return rootName }
            return [rootName, folder].filter { !$0.isEmpty }.joined(separator: " › ")
        }
        let folders = path.components.dropLast().suffix(2)
        return folders.isEmpty ? path.anchor : folders.joined(separator: " › ")
    }

    /// Keep `~` inside the supplied home, then the first component and the last two.
    /// Paths outside home retain their own anchor instead of being presented as home-relative.
    public static func abbreviated(path: String, home: String) -> String {
        let path = Path(path), home = Path(home)
        let insideHome = !home.components.isEmpty && path.isInside(home)
        let components = insideHome ? Array(path.components.dropFirst(home.components.count)) : path.components
        let prefix = insideHome ? "~/" : path.anchor
        let shortened = components.count > 3
            ? [components[0], "…"] + components.suffix(2) : components
        if shortened.isEmpty { return insideHome ? "~" : path.anchor }
        return prefix + shortened.joined(separator: "/")
    }

    // Parse either platform's separators without consulting the host's file system or URL rules.
    private struct Path {
        let anchor: String
        let components: [String]

        init(_ path: String) {
            let normalized = String(path.map { $0 == "\\" ? "/" : $0 })
            var parts = normalized.split(separator: "/").map(String.init)
            if !normalized.hasPrefix("/"), let drive = parts.first,
               drive.utf8.count == 2, drive.last == ":",
               let letter = drive.utf8.first, (65...90).contains(letter) || (97...122).contains(letter) {
                anchor = drive + "/"
                parts.removeFirst()
            } else {
                anchor = normalized.hasPrefix("//") ? "//" : normalized.hasPrefix("/") ? "/" : ""
            }
            var resolved: [String] = []
            for part in parts where part != "." {
                if part == "..", let last = resolved.last, last != ".." {
                    resolved.removeLast()
                } else if part != ".." || anchor.isEmpty {
                    resolved.append(part)
                }
            }
            components = resolved
        }

        func isInside(_ root: Path) -> Bool {
            guard !root.anchor.isEmpty || !root.components.isEmpty else { return false }
            return anchor == root.anchor && components.starts(with: root.components)
        }
    }
}
