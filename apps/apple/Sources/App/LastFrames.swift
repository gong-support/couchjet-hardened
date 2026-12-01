import SwiftUI

/// Privacy policy: do not capture, read or persist gameplay thumbnails. The placeholder API is
/// kept for views that can display an optional preview.
@MainActor
@Observable
final class LastFrames {
    struct Frame {
        var image: Image
        var playedAt: Date
    }

    init(folder: URL? = nil) {}
    func frame(for id: Console.ID) -> Frame? { nil }
    func save(jpeg: Data, for id: Console.ID) {}
    func remove(for id: Console.ID) {}
}
