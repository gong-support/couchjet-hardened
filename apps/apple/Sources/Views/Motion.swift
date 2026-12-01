import SwiftUI

/// Couchjet's motion vocabulary: springs for things that settle, fades for things that toggle or leave.
enum Motion {
    /// Decelerates to rest with no overshoot, the way the system’s own panels arrive.
    static let settle = Animation.smooth(duration: 0.45)
    /// The same settle, quicker, for content swapped in place.
    static let swap = Animation.smooth(duration: 0.25)
    /// A brief fade for an overlay that opens and closes on demand.
    static let toggle = Animation.easeOut(duration: 0.15)
    /// Short, so a page on its way out never sits as a ghost behind the one arriving.
    static let leave = Animation.easeOut(duration: 0.12)
}

extension AnyTransition {
    /// New content rises a little and comes into focus; old content just fades.
    /// Reduce Motion keeps the fade only.
    static func rise(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .modifier(active: Rise(progress: 0), identity: Rise(progress: 1)),
            removal: .opacity.animation(Motion.leave))
    }
}

private struct Rise: ViewModifier {
    var progress: Double

    func body(content: Content) -> some View {
        content
            .offset(y: (1 - progress) * 14)
            .blur(radius: (1 - progress) * 6)
            .opacity(0.2 + 0.8 * progress)
    }
}
