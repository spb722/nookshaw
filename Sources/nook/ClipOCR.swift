import NookshawKit
import Foundation

/// `nook clip-ocr <image>...`: the text in copied images, for the app's clipboard history. One shot, so the ~100 MB
/// Vision keeps cached leaves with the process. One JSON line per image, in order:
///   {"path":…,"text":…}                          what was read ("" for none)
///   {"path":…,"skipped":"size|unreadable|unavailable"}   over 20 megapixels, not an image, or no OCR here
func clipOCR(_ args: Arguments) -> Int32 {
    for path in args.positional {
        let result = ClipOCR.read(URL(fileURLWithPath: path))
        var fields: [String: Any] = ["path": result.path]
        if let text = result.text { fields["text"] = text }
        if let skipped = result.skipped { fields["skipped"] = skipped }
        emit(fields)
    }
    return 0
}
