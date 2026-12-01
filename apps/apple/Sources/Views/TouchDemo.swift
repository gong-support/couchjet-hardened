#if os(iOS) && DEBUG
import SwiftUI

/// COUCHJET_TOUCH_DEMO: the on-screen controls on a landscape stand-in for a game, some of them
/// held, for screenshots without a console or a finger. "xbox" as its value shows the Xbox symbols.
struct TouchDemo: View {
    static var isOn: Bool { ProcessInfo.processInfo.environment["COUCHJET_TOUCH_DEMO"] != nil }

    @State private var pad = TouchPadModel()

    var body: some View {
        GeometryReader { geo in
            // The simulator runs headless in portrait: draw a landscape iPad turned on its side.
            let size = CGSize(width: max(geo.size.width, geo.size.height), height: min(geo.size.width, geo.size.height))
            let layout = TouchLayout(size: size, insets: EdgeInsets())
            ZStack {
                LinearGradient(colors: [Color(red: 0.55, green: 0.74, blue: 0.93), Color(red: 0.98, green: 0.86, blue: 0.70)],
                               startPoint: .top, endPoint: .center)
                VStack(spacing: 0) {
                    Spacer()
                    LinearGradient(colors: [Color(red: 0.30, green: 0.42, blue: 0.22), Color(red: 0.10, green: 0.13, blue: 0.08)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: size.height * 0.45)
                }
                TouchDrawing(pad: pad, layout: layout,
                             glyphs: ProcessInfo.processInfo.environment["COUCHJET_TOUCH_DEMO"] == "xbox" ? .xbox : .playStation,
                             reduceMotion: false)
                EndButton(layout: layout, idle: false) {}
            }
            .frame(width: size.width, height: size.height)
            .rotationEffect(geo.size.width < geo.size.height ? .degrees(90) : .zero)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
            .onAppear {
                pad.layout = layout
                pad.demo()
            }
        }
        .ignoresSafeArea()
        .statusBarHidden()
    }
}
#endif
