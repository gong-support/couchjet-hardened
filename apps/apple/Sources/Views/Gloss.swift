#if os(iOS)
import CoreMotion
#endif
import MetalKit
import OSLog
import SwiftUI

/// The backdrop's moving part: a glossy blue surface drawn by a shader, never the same twice.
/// Each console draws one of two looks from a random seed (thick liquid or a fan of soft-lit
/// blades, behind a pane of reeded glass) and the seed also sets its shape, so every console opens on its own picture, new each launch, and
/// then keeps moving. On the Mac it drifts slowly and the light follows the pointer while it is
/// over the window. On an iPhone or iPad it moves only as the device is tilted: the folds and the
/// light answer the way it leans, and hold still when it does, when nothing is drawn at all (a
/// device with no motion sensor drifts like the Mac). The lower left always falls to near-black for the text. The shader is compiled at launch from
/// the source below, so building needs no Metal toolchain.
struct Gloss: PlatformViewWrapper {
    /// Warms the brightest highlights toward the console's state light, by `warmth` (0...1).
    var tint: Color
    var warmth: Float
    /// 0...1, the room's lights.
    var lit: Float
    var paused: Bool
    var seed: SIMD4<Float>

    func makeCoordinator() -> Renderer { Renderer() }

    func make(_ context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = .bgra8Unorm
        view.preferredFramesPerSecond = 30
        view.clearColor = MTLClearColor(red: 0.012, green: 0.020, blue: 0.035, alpha: 1)
        view.delegate = context.coordinator
        context.coordinator.build(for: view)
        return view
    }

    func update(_ view: MTKView, _ context: Context) {
        #if os(macOS)
        let c = NSColor(tint).usingColorSpace(.sRGB) ?? .black
        context.coordinator.uniforms.tint = [Float(c.redComponent), Float(c.greenComponent), Float(c.blueComponent), warmth]
        #else
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
        UIColor(tint).getRed(&r, green: &g, blue: &b, alpha: nil)
        context.coordinator.uniforms.tint = [Float(r), Float(g), Float(b), warmth]
        #endif
        context.coordinator.uniforms.lit = lit
        context.coordinator.uniforms.seed = seed
        // Whatever changed here, the next frame is drawn even if the picture works out the same.
        context.coordinator.shown = nil
        view.isPaused = paused
        // Paused views still redraw when asked, so a held frame follows resizes and new colors.
        view.enableSetNeedsDisplay = paused
        if paused { view.requestRedraw() }
    }

    struct Uniforms: Equatable {
        var size: SIMD2<Float> = .zero
        var time: Float = 0
        var lit: Float = 1
        var tint: SIMD4<Float> = .zero
        var seed: SIMD4<Float> = .zero
        /// Where the light is, in drawable pixels, and how much of it the pointer holds (0...1).
        var pointer: SIMD2<Float> = .zero
        var hold: Float = 0
        var scale: Float = 2
        /// The last press on the backdrop, in drawable pixels, and seconds since it.
        var press: SIMD2<Float> = .zero
        var pressAge: Float = 9
        /// Which way is down across the screen (x right, y down), each -1...1; zero on the Mac.
        var tilt: SIMD2<Float> = .zero
    }

    /// Which look (`x`) and how it is shaped, drawn from `key`: each console gets its own picture,
    /// and a new one every launch, because Swift salts its hashes per process. `COUCHJET_BACKDROP`
    /// (0...1) pins the look for UI work: under 0.8 liquid, then blades.
    static func seed(for key: String) -> SIMD4<Float> {
        var seed = SIMD4<Float>(repeating: 0)
        for i in 0..<4 {
            var hasher = Hasher()
            hasher.combine(key)
            hasher.combine(i)
            seed[i] = Float(UInt32(truncatingIfNeeded: hasher.finalize())) / Float(UInt32.max)
        }
        if let pinned = ProcessInfo.processInfo.environment["COUCHJET_BACKDROP"].flatMap(Float.init) { seed.x = pinned }
        return seed
    }

    @MainActor
    final class Renderer: NSObject, MTKViewDelegate {
        var uniforms = Uniforms()
        private var pipeline: MTLRenderPipelineState?
        private var queue: MTLCommandQueue?
        private var last = CACurrentMediaTime()
        /// The press already shown (or that came before this view), and when its ripple began.
        private var seenPress = CACurrentMediaTime()
        private var pressStart: CFTimeInterval = 0
        /// The device has told us how it leans, so tilt moves the picture and the drift stops.
        private var leaning = false
        /// What the frame on screen was drawn from; nil when the next one must be drawn regardless.
        var shown: Uniforms?

        /// Compiled once: every console switch makes a new view, and compiling inside that
        /// animation would stall it.
        private static var compiled: MTLRenderPipelineState?

        /// Without a pipeline nothing is drawn and the ink under the view shows.
        func build(for view: MTKView) {
            guard let device = view.device else { return }
            if Self.compiled == nil {
                do {
                    let library = try device.makeLibrary(source: Gloss.source, options: nil)
                    let descriptor = MTLRenderPipelineDescriptor()
                    descriptor.vertexFunction = library.makeFunction(name: "corner")
                    descriptor.fragmentFunction = library.makeFunction(name: "backdrop")
                    descriptor.colorAttachments[0].pixelFormat = view.colorPixelFormat
                    Self.compiled = try device.makeRenderPipelineState(descriptor: descriptor)
                } catch {
                    Logger(subsystem: "dev.couchjet.app", category: "backdrop")
                        .error("backdrop shader: \(error.localizedDescription, privacy: .public)")
                }
            }
            pipeline = Self.compiled
            queue = device.makeCommandQueue()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        /// The light eases after the pointer while it is over the window, and lets go when it leaves.
        /// Read once a frame, so nothing above the backdrop has to pass mouse events down.
        private func follow(in view: MTKView) {
            #if os(macOS)
            guard let window = view.window else { return }
            let at = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let inside = view.bounds.contains(at) && window.isKeyWindow
            let target = SIMD2<Float>(Float(at.x), Float(view.bounds.height - at.y)) * uniforms.scale
            if inside { uniforms.pointer += (target - uniforms.pointer) * (uniforms.hold < 0.02 ? 1 : 0.10) }
            uniforms.hold += ((inside ? 1 : 0) - uniforms.hold) * 0.05
            #endif
        }

        /// On a device that knows how it leans, the picture eases after the tilt; false means no
        /// reading (the Mac, the simulator, the first frames) and the caller drifts instead.
        private func lean(in view: MTKView) -> Bool {
            #if os(iOS)
            guard let down = Tilt.shared.down(in: view.window?.windowScene) else {
                // The sensor rested with the backdrop; its next reading lands at once too.
                leaning = false
                return false
            }
            // The first reading lands at once, so the picture doesn't swing in from flat.
            uniforms.tilt += (down - uniforms.tilt) * (leaning ? 0.06 : 1)
            leaning = true
            return true
            #else
            return false
            #endif
        }

        /// A click or tap on the backdrop, or on anything over it, starts a ripple there.
        /// Only while it moves: Reduce Motion and a held frame show none.
        private func ripple(in view: MTKView, now: CFTimeInterval) {
            guard let window = view.window else { return }
            let press = Press.shared
            press.watch(window)
            guard press.when > seenPress, press.window === window else { return }
            seenPress = press.when
            // A press made while the backdrop was held still (another app in front, Reduce
            // Motion) is old news by the time it moves again; only the click that woke it counts.
            guard now - press.when < 0.25 else { return }
            let at = view.convert(press.at, from: nil)
            guard view.bounds.contains(at) else { return }
            #if os(macOS)
            uniforms.press = SIMD2<Float>(Float(at.x), Float(view.bounds.height - at.y)) * uniforms.scale
            #else
            uniforms.press = SIMD2<Float>(Float(at.x), Float(at.y)) * uniforms.scale
            #endif
            pressStart = now
        }

        /// The frame on screen already shows this picture: nothing changed but a tilt too small to
        /// see. True for a tilted device that has come to rest; the drift never settles.
        private var settled: Bool {
            guard var same = shown else { return false }
            let moved = uniforms.tilt - same.tilt
            guard (moved * moved).sum() < 1e-6 else { return false }
            same.tilt = uniforms.tilt
            return same == uniforms
        }

        func draw(in view: MTKView) {
            guard let pipeline else { return }
            uniforms.size = [Float(view.drawableSize.width), Float(view.drawableSize.height)]
            uniforms.scale = Float(view.pixelScale)
            // Time advances only while drawing, so the picture resumes where it paused instead of
            // jumping ahead by however long the window was inactive.
            let now = CACurrentMediaTime()
            if !view.isPaused {
                let tilted = lean(in: view) // eases uniforms.tilt
                if !tilted { uniforms.time += Float(min(now - last, 1 / 15)) * 0.7 }
                follow(in: view)
                ripple(in: view, now: now)
            }
            // The ring is gone by 1.6 s; holding the age past it lets a resting frame compare equal.
            uniforms.pressAge = Float(min(now - pressStart, 9))
            last = now
            // A held frame is drawn only when asked for, so that one always is.
            if !view.isPaused, settled { return }
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = queue?.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
            shown = uniforms
            encoder.setRenderPipelineState(pipeline)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }

    private static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct Uniforms {
        float2 size;
        float time;
        float lit;
        float4 tint;
        float4 seed;
        float2 pointer;
        float hold;
        float scale;
        float2 press;
        float pressAge;
        float2 tilt;
    };

    // One triangle that covers the view.
    vertex float4 corner(uint id [[vertex_id]]) {
        return float4(float2((id << 1) & 2, id & 2) * 2.0 - 1.0, 0.0, 1.0);
    }

    static float hash(float n) { return fract(sin(n * 127.1) * 43758.5453); }

    // Two clocks for everything that moves. On the Mac both are the slow drift. On a device that
    // is being tilted the drift stands still and each axis of lean winds its own clock, so the
    // picture travels the same paths, steered by hand. Kept faint, so it is felt more than seen:
    // a quarter turn is worth 6 s of drift.
    static float2 clocks(constant Uniforms &u) { return u.time + 6.0 * u.tilt; }
    // The lamp slides toward the raised edge, as a reflection does on a tilted pane.
    static float2 slide(constant Uniforms &u) { return u.tilt * float2(0.05, 0.035); }

    // A fan of glossy blades opening from a right-hand corner, just outside the window, so the
    // folds run out toward the left, where the text is, already in shadow.
    static float pleats(float2 p, float aspect, constant Uniforms &u) {
        bool top = fract(u.seed.x * 7.3) > 0.5;
        float2 origin = float2(aspect + 0.05 + 0.12 * u.seed.y, top ? -0.06 - 0.12 * u.seed.z : 1.06 + 0.12 * u.seed.z);
        float2 q = p - origin;
        float r = length(q);
        float a = atan2(q.y, q.x);
        float s = top ? (a - M_PI_2_F) / M_PI_2_F : (a + M_PI_F) / M_PI_2_F;
        float2 t = clocks(u);
        // Blades bow a little, like cloth under its own weight.
        s += (u.seed.w - 0.5) * 0.45 * (r - 0.8) + 0.07 * sin(r * 2.6 + u.seed.z * 30.0 + t.x * 0.05);

        float count = floor(4.0 + 3.0 * u.seed.y);
        float w = s * count
            + 0.34 * sin(s * 5.0 + u.seed.z * 40.0)
            + 0.17 * sin(s * 11.0 + u.seed.w * 70.0 + t.y * 0.07)
            + 0.07 * sin(s * 3.0 + t.x * 0.11);
        float blade = floor(w);
        float f = fract(w);

        // Under the pointer the bands gather at its distance and the lamp comes to it.
        float2 hand = u.pointer / u.size.y;
        float reach = 0.78 + 0.36 * sin(blade * 1.9 + u.seed.z * 20.0 + t.y * 0.13);
        reach = mix(reach, length(hand - origin), 0.75 * u.hold);
        float band = exp(-pow((r - reach) / mix(0.50, 0.30, u.hold), 2.0));
        float2 lamp = float2(aspect * (0.62 + 0.12 * u.seed.w) + 0.06 * sin(t.x * 0.05), 0.36 + 0.10 * cos(t.y * 0.04)) - slide(u);
        lamp = mix(lamp, hand, u.hold);
        float pool = exp(-dot(p - lamp, p - lamp) / 0.42);

        // Each blade climbs from the shadow of the fold before it to a lit lip at its own edge.
        // Out of focus everywhere, a little less so near the light: folds melt into each other.
        float soft = 0.45 + 0.45 * (1.0 - pool);
        float face = smoothstep(0.0, 0.75, f) * smoothstep(1.0, 1.0 - soft, f);
        float lip = (1.0 - f - soft * 0.5) * r * u.size.y / u.scale * M_PI_2_F / count;
        float rim = exp(-lip * lip / mix(6000.0, 1200.0, pool));

        return face * (0.05 + 0.80 * band) * (0.10 + 0.90 * pool) * (0.70 + 0.30 * hash(blade + u.seed.x * 9.0)) * 0.85
            + rim * 0.10 * (0.12 + band) * (0.12 + pool);
    }

    // Thick liquid: the plane folded through itself a few times, lit along one contour.
    static float liquid(float2 p, constant Uniforms &u) {
        // Turned and stretched by the seed, so no two fields share a grain.
        float turn = u.seed.w * 6.2832;
        float2 q = float2(p.x * cos(turn) - p.y * sin(turn), p.x * sin(turn) + p.y * cos(turn));
        q = q * float2(1.25 + 0.6 * u.seed.y, 1.45 + 0.5 * u.seed.z) + u.seed.zw * 9.0;
        float2 t = clocks(u);
        // Folded through itself four times: long tongues of light curling round pools of dark.
        q += 1.10 * float2(sin(q.y * 1.25 + t.x * 0.090), cos(q.x * 1.05 - t.y * 0.075));
        q += 0.70 * float2(sin(q.y * 1.90 - t.x * 0.060 + 1.7), cos(q.x * 1.70 + t.y * 0.050 + 4.1));
        q += 0.42 * float2(sin(q.y * 2.80 + t.x * 0.040 + 0.6), cos(q.x * 2.60 - t.y * 0.045 + 2.9));
        q += 0.20 * float2(sin(q.y * 4.30 - t.x * 0.030 + 3.3), cos(q.x * 4.10 + t.y * 0.035 + 5.2));
        float v = 0.5 + 0.5 * sin(q.x * 1.10 + q.y * 0.80);
        // Black hollows, a wide blue body, and white where a fold crests.
        float body = pow(smoothstep(0.16, 0.88, v), 1.15);
        float gloss = exp(-pow((v - 0.93) / 0.06, 2.0));
        // A lamp high on the right keeps a seed that lands in a hollow from drawing nothing.
        float2 lamp = p - float2(u.size.x / u.size.y * 0.64, 0.30) + slide(u);
        return body * 0.95 + gloss * 0.22 + 0.42 * exp(-dot(lamp, lamp) / 0.30) * (0.40 + 0.60 * v);
    }

    // The lower left stays dark for the title and the status rows.
    static float shade(float2 uv) {
        return 1.0 - 0.88 * smoothstep(0.34, 0.70, uv.y) * smoothstep(0.90, 0.38, uv.x);
    }

    static float3 ramp(float lum, constant Uniforms &u) {
        const float3 navy = float3(0.008, 0.016, 0.045);
        const float3 deep = float3(0.000, 0.216, 0.569);
        const float3 blue = float3(0.000, 0.439, 0.820);
        float3 ice = mix(float3(0.84, 0.92, 1.00), u.tint.rgb, u.tint.a);
        float3 color = mix(navy, deep, smoothstep(0.0, 0.40, lum));
        color = mix(color, blue, smoothstep(0.26, 0.72, lum));
        return mix(color, ice, smoothstep(0.62, 1.15, lum));
    }

    // Film grain, fixed to the pixels: it gives the gloss a tooth and hides banding in the dark.
    static float3 grain(float2 pixel) {
        float n = fract(sin(dot(floor(pixel), float2(12.9898, 78.233))) * 43758.5453);
        return float3((n - 0.5) * 0.075);
    }

    fragment float4 backdrop(float4 position [[position]], constant Uniforms &u [[buffer(0)]]) {
        float aspect = u.size.x / u.size.y;
        float2 p = position.xy / u.size.y;
        float2 uv = position.xy / u.size;

        // A pane of reeded glass over the surface: each rib is a lens that squeezes a wider
        // slice of what is behind it into its own width, so shapes break and stretch from rib
        // to rib.
        float rib = 30.0 * u.scale;
        float f = fract(position.x / rib);
        float2 behind = float2((floor(position.x / rib) + 0.5 + (f - 0.5) * 3.2) * rib, position.y);
        // A press sends one slow ring through the surface under the glass. It bends the picture
        // that is already there and adds no light, so it reads as touch, not as a highlight.
        if (u.pressAge < 1.6) {
            float2 d = behind - u.press;
            float dist = length(d);
            float pt = u.scale;
            float front = 300.0 * pt * (1.0 - exp(-u.pressAge * 2.4));
            float fade = 1.0 - u.pressAge / 1.6;
            float wave = sin((dist - front) / (26.0 * pt)) * exp(-pow((dist - front) / (60.0 * pt), 2.0));
            behind += d / max(dist, 1.0) * wave * fade * fade * 14.0 * pt;
        }
        float lum;
        if (u.seed.x < 0.8) {
            float2 off = (behind - u.pointer) / u.size.y;
            lum = liquid(behind / u.size.y, u) * (0.50 + 0.20 * u.hold * exp(-dot(off, off) / 0.06));
        } else {
            lum = pleats(behind / u.size.y, aspect, u);
        }
        // Light runs down one side of each rib and the seam between two stays dark.
        float seam = exp(-pow(f * rib / u.scale / 1.1, 2.0));
        lum = lum * (0.88 + 0.20 * f) + 0.012 * f;
        return float4(ramp(lum * shade(uv) * u.lit, u) * (1.0 - 0.30 * seam) + grain(position.xy), 1.0);
    }
    """
}

/// The last click or tap anywhere in the app, for the backdrop's ripple. A watcher that never
/// claims the touch, so buttons, lists and the pad's ring hiding all still get it.
@MainActor
final class Press: NSObject {
    static let shared = Press()

    private(set) weak var window: PlatformWindow?
    /// In the window's coordinates.
    private(set) var at: CGPoint = .zero
    private(set) var when: CFTimeInterval = 0

    #if os(macOS)
    private var monitor: Any?

    func watch(_ window: PlatformWindow) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { Press.shared.record(event.window, event.locationInWindow) }
            return event
        }
    }
    #else
    private static let name = "couchjet.backdrop-press"

    func watch(_ window: PlatformWindow) {
        guard !(window.gestureRecognizers ?? []).contains(where: { $0.name == Self.name }) else { return }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.name = Self.name
        tap.cancelsTouchesInView = false
        tap.delaysTouchesBegan = false
        tap.delaysTouchesEnded = false
        tap.delegate = self
        window.addGestureRecognizer(tap)
    }

    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        record(tap.view as? UIWindow, tap.location(in: tap.view))
    }
    #endif

    private func record(_ window: PlatformWindow?, _ at: CGPoint) {
        self.window = window
        self.at = at
        when = CACurrentMediaTime()
    }
}

#if os(iOS)
extension Press: UIGestureRecognizerDelegate {
    nonisolated func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}
#endif

#if os(iOS)
/// How the device leans, read from Core Motion's fused gravity (gyroscope and accelerometer).
/// Asked once a frame by whichever backdrop is drawing; the sensor starts on the first ask and
/// stops a second after the last, so a paused or hidden backdrop costs no battery.
@MainActor
final class Tilt {
    static let shared = Tilt()

    private let motion = CMMotionManager()
    private var asked: CFTimeInterval = 0
    private var idle: Timer?

    /// Which way is down across the screen as it is turned now (x right, y down, each -1...1):
    /// zero lying flat, (0, 1) held upright. Nil without a motion sensor or before it speaks.
    func down(in scene: UIWindowScene?) -> SIMD2<Float>? {
        guard motion.isDeviceMotionAvailable else { return nil }
        asked = CACurrentMediaTime()
        if idle == nil {
            motion.deviceMotionUpdateInterval = 1 / 30
            motion.startDeviceMotionUpdates()
            idle = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [self] _ in
                MainActor.assumeIsolated { rest() }
            }
        }
        guard let g = motion.deviceMotion?.gravity else { return nil }
        let x = Float(g.x), y = Float(g.y)
        // Gravity comes in the device's own frame (x right, y up, held upright in portrait).
        switch scene?.effectiveGeometry.interfaceOrientation ?? .portrait {
        case .landscapeRight: return [-y, -x]
        case .landscapeLeft: return [y, x]
        case .portraitUpsideDown: return [-x, y]
        default: return [x, -y]
        }
    }

    private func rest() {
        guard CACurrentMediaTime() - asked > 1 else { return }
        motion.stopDeviceMotionUpdates()
        idle?.invalidate()
        idle = nil
    }
}
#endif
