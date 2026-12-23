import AppKit
import ImageIO
import SwiftUI

/// What the user is typing in one conversation. It outlives the view: going to another conversation or page threw the
/// text and the pictures away. The input field watches it, the chat does not, so a letter no longer draws the whole
/// conversation again.
@MainActor
final class ChatDraft: ObservableObject {
    @Published var text = ""
    @Published var attachments: [Attachment] = []
    /// A question sent while the model is not loaded: it loads first, and the question goes when it is there.
    @Published var waitingForModel = false
    /// Why something that was dropped or pasted did not come in.
    @Published var notice: String?

    var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty }

    private static var all: [Conversation.ID: ChatDraft] = [:]
    static func of(_ id: Conversation.ID) -> ChatDraft {
        if let d = all[id] { return d }
        let d = ChatDraft()
        all[id] = d
        return d
    }
    static func forget(_ id: Conversation.ID) { all[id] = nil }
}

/// The text of the other input fields, kept while the app is open.
@MainActor
enum Unsent {
    static var image = "", studio = "", document = ""
}

/// A question the user has to answer before something is lost.
@MainActor
enum Confirm {
    /// Tests answer here.
    static var answer: ((String) -> Bool)?

    static func ask(_ title: String, _ text: String, yes: String, destructive: Bool = true) -> Bool {
        if let answer { return answer(title) }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: yes).hasDestructiveAction = destructive
        a.addButton(withTitle: L("Annuleer"))
        return a.runModal() == .alertFirstButtonReturn
    }

    static func tell(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}

/// Small pictures, decoded once at the size they are shown (a view's body runs many times a second).
enum Thumbnail {
    private static let cache: NSCache<NSString, NSImage> = { let c = NSCache<NSString, NSImage>(); c.countLimit = 300; return c }()

    private static func make(_ key: String, _ side: Int, _ source: () -> CGImageSource?) -> NSImage? {
        let key = "\(key) \(side)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: side]
        guard let s = source(), let cg = CGImageSourceCreateThumbnailAtIndex(s, 0, options as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        cache.setObject(image, forKey: key)
        return image
    }

    /// `side`: the longest side in pixels; a smaller picture keeps its size.
    static func of(_ a: Attachment, side: Int = 1100) -> NSImage? {
        make(a.id.uuidString, side) { CGImageSourceCreateWithData(a.jpeg as CFData, nil) }
    }

    static func of(file: URL, side: Int) -> NSImage? {
        let v = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return make("\(file.path) \(v?.contentModificationDate?.timeIntervalSince1970 ?? 0) \(v?.fileSize ?? 0)", side) {
            CGImageSourceCreateWithURL(file as CFURL, nil)
        }
    }
}

/// A picture of a file, read away from the main thread.
struct FileThumbnail: View {
    let path: String
    let side: Int
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image { Image(nsImage: image).resizable().scaledToFill() } else { Color.white.opacity(0.05) }
        }
        .task(id: path) {
            let (url, side) = (URL(fileURLWithPath: path), side)
            image = await Task.detached { Thumbnail.of(file: url, side: side) }.value
        }
    }
}
