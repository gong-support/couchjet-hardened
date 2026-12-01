import SwiftUI
#if os(macOS)
import AppKit
#endif

/// The last picture each console showed, kept between launches so its page can open on the game
/// you left instead of an empty backdrop. One JPEG per console in Application Support; the
/// file's modification date is when you last played.
@MainActor
@Observable
final class LastFrames {
    struct Frame {
        var image: Image
        var playedAt: Date
    }

    /// Filled lazily while views read, so it stays out of observation; `saves` is what views watch.
    @ObservationIgnored private var frames: [Console.ID: Frame] = [:]
    /// Consoles with no picture on disk, so their pages don't ask the disk on every redraw.
    @ObservationIgnored private var missing: Set<Console.ID> = []
    private var saves = 0
    private let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? URL.applicationSupportDirectory.appending(path: "Couchjet/LastFrames", directoryHint: .isDirectory)
    }

    /// Reads from disk the first time a console is asked for.
    func frame(for id: Console.ID) -> Frame? {
        _ = saves
        if let known = frames[id] { return known }
        if missing.contains(id) { return nil }
        let url = file(id)
        guard let bytes = try? Data(contentsOf: url), let image = PlatformImage(data: bytes),
              let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else {
            missing.insert(id)
            return nil
        }
        let frame = Frame(image: Image(platformImage: image), playedAt: date)
        frames[id] = frame
        return frame
    }

    /// `jpeg` is an SDR picture from the engine. Bytes that aren't an image are dropped.
    func save(jpeg: Data, for id: Console.ID) {
        guard let image = PlatformImage(data: jpeg) else { return }
        frames[id] = Frame(image: Image(platformImage: image), playedAt: .now)
        missing.remove(id)
        saves += 1
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? jpeg.write(to: file(id), options: .atomic)
    }

    func remove(for id: Console.ID) {
        frames[id] = nil
        saves += 1
        try? FileManager.default.removeItem(at: file(id))
    }

    private func file(_ id: Console.ID) -> URL {
        let safe = id.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." ? $0 : "_" }
        return folder.appending(path: String(safe) + ".jpg")
    }
}
