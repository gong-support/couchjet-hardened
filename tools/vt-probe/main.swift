// vt-probe: asks VideoToolbox what its low-latency super resolution and frame interpolation
// processors support on this Mac, and times them on synthetic frames.
//
// Build and run:
//   xcrun swiftc -O -swift-version 5 tools/vt-probe/main.swift -o /tmp/vt-probe && /tmp/vt-probe
//
// The timings are for synthetic content on an idle GPU. They bound the cost; they do not
// replace a measurement inside the real render loop.

import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

let nv12: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
let p010: OSType = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
let warmupFrames = 10
let timedFrames = 120

func fourcc(_ v: OSType) -> String {
    let bytes = [24, 16, 8, 0].map { UInt8((v >> $0) & 0xFF) }
    if bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) {
        return String(bytes: bytes, encoding: .ascii) ?? "\(v)"
    }
    return "0x" + String(v, radix: 16)
}

func formats(_ list: [OSType]) -> String {
    list.isEmpty ? "(none)" : list.map(fourcc).joined(separator: " ")
}

/// A pixel buffer filled with a moving pattern, so the processors have real detail and motion.
func makeBuffer(width: Int, height: Int, format: OSType, seed: Int) -> CVPixelBuffer? {
    let attrs: [CFString: Any] = [
        kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
        kCVPixelBufferMetalCompatibilityKey: true,
    ]
    var out: CVPixelBuffer?
    guard CVPixelBufferCreate(nil, width, height, format, attrs as CFDictionary, &out) == kCVReturnSuccess,
        let buffer = out
    else { return nil }

    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let planes = CVPixelBufferGetPlaneCount(buffer)
    for plane in 0..<max(planes, 1) {
        let base = planes == 0 ? CVPixelBufferGetBaseAddress(buffer) : CVPixelBufferGetBaseAddressOfPlane(buffer, plane)
        let rowBytes = planes == 0 ? CVPixelBufferGetBytesPerRow(buffer) : CVPixelBufferGetBytesPerRowOfPlane(buffer, plane)
        let rows = planes == 0 ? CVPixelBufferGetHeight(buffer) : CVPixelBufferGetHeightOfPlane(buffer, plane)
        guard let ptr = base?.assumingMemoryBound(to: UInt8.self) else { continue }
        for y in 0..<rows {
            for x in 0..<rowBytes {
                let v = ((x + seed * 12) / 4 + y * 2) ^ ((x * y) >> 6)
                ptr[y * rowBytes + x] = UInt8(truncatingIfNeeded: v)
            }
        }
    }
    return buffer
}

/// The destination pixel format a configuration asks for; falls back to the source format.
func destinationFormat(_ attrs: [String: Any], fallback: OSType) -> OSType {
    let value = attrs[kCVPixelBufferPixelFormatTypeKey as String]
    if let n = value as? NSNumber { return n.uint32Value }
    if let list = value as? [NSNumber] {
        let all = list.map(\.uint32Value)
        return all.contains(fallback) ? fallback : (all.first ?? fallback)
    }
    return fallback
}

func describe(_ attrs: [String: Any]) -> String {
    let value = attrs[kCVPixelBufferPixelFormatTypeKey as String]
    let fmt: String
    if let n = value as? NSNumber {
        fmt = fourcc(n.uint32Value)
    } else if let list = value as? [NSNumber] {
        fmt = formats(list.map(\.uint32Value))
    } else {
        fmt = "unspecified"
    }
    let w = attrs[kCVPixelBufferWidthKey as String].map { "\($0)" } ?? "?"
    let h = attrs[kCVPixelBufferHeightKey as String].map { "\($0)" } ?? "?"
    return "\(w)x\(h) \(fmt)"
}

func report(_ label: String, startMs: Double, samples: [Double]) {
    let sorted = samples.sorted()
    let median = sorted[sorted.count / 2]
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    let line = String(
        format: "  %@: start %.0f ms, per frame median %.2f ms, p95 %.2f ms, max %.2f ms (%d frames)",
        label, startMs, median, p95, sorted.last ?? 0, sorted.count)
    print(line)
}

func ms(since t: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
}

func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

func frame(_ buffer: CVPixelBuffer, _ index: Int) -> VTFrameProcessorFrame? {
    VTFrameProcessorFrame(buffer: buffer, presentationTimeStamp: CMTime(value: CMTimeValue(index), timescale: 60))
}

func benchSuperResolution(width: Int, height: Int, scale: Float, format: OSType) async {
    let label = "\(width)x\(height) x\(scale) \(fourcc(format))"
    let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: width, frameHeight: height, scaleFactor: scale)
    let dstFormat = destinationFormat(config.destinationPixelBufferAttributes, fallback: format)
    let outW = Int((Float(width) * scale).rounded())
    let outH = Int((Float(height) * scale).rounded())
    let sources = (0..<2).compactMap { makeBuffer(width: width, height: height, format: format, seed: $0) }
    let dests = (0..<3).compactMap { makeBuffer(width: outW, height: outH, format: dstFormat, seed: $0) }
    guard sources.count == 2, dests.count == 3 else {
        print("  \(label): could not allocate buffers (dst \(fourcc(dstFormat)))")
        return
    }

    let processor = VTFrameProcessor()
    do {
        let t0 = now()
        try processor.startSession(configuration: config)
        let startMs = ms(since: t0)
        defer { processor.endSession() }

        var samples: [Double] = []
        for i in 0..<(warmupFrames + timedFrames) {
            guard let src = frame(sources[i % 2], i), let dst = frame(dests[i % 3], i) else {
                print("  \(label): VTFrameProcessorFrame refused the buffer")
                return
            }
            let params = VTLowLatencySuperResolutionScalerParameters(sourceFrame: src, destinationFrame: dst)
            let t = now()
            try await processor.process(parameters: params)
            if i >= warmupFrames { samples.append(ms(since: t)) }
        }
        report("\(label) -> \(outW)x\(outH) \(fourcc(dstFormat))", startMs: startMs, samples: samples)
    } catch {
        print("  \(label): FAILED \(error)")
    }
}

func benchInterpolation(width: Int, height: Int, spatialScale: Int?, format: OSType) async {
    let mode = spatialScale.map { "interpolate + x\($0) upscale" } ?? "interpolate only"
    let label = "\(width)x\(height) \(fourcc(format)) \(mode)"
    // The initialiser accepts oversized frames; the session then fails with "not initialized".
    if #available(macOS 27.0, *) {
        let side = VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: spatialScale ?? 1)
        let pixels = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: spatialScale ?? 1)
        if max(width, height) > side ?? 0 || width * height > pixels ?? 0 {
            print("  \(label): over the source size limit, skipped")
            return
        }
    }
    let maybeConfig =
        spatialScale.map {
            VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height, spatialScaleFactor: $0)
        } ?? VTLowLatencyFrameInterpolationConfiguration(frameWidth: width, frameHeight: height, numberOfInterpolatedFrames: 1)
    guard let config = maybeConfig else {
        print("  \(label): configuration refused these dimensions")
        return
    }
    print("  \(label): formats \(formats(config.supportedPixelFormats)); "
        + "src \(describe(config.sourcePixelBufferAttributes)); dst \(describe(config.destinationPixelBufferAttributes))")
    guard config.supportedPixelFormats.contains(format) else { return }

    let scale = spatialScale ?? 1
    let dstFormat = destinationFormat(config.destinationPixelBufferAttributes, fallback: format)
    // With spatial scaling the destination array also holds the upscaled source frame, with no
    // phase of its own (VTFrameProcessor_LowLatencyFrameInterpolation.h).
    let destCount = spatialScale == nil ? 1 : 2
    let phases: [Float] = [0.5]
    let sources = (0..<4).compactMap { makeBuffer(width: width, height: height, format: format, seed: $0) }
    let dests = (0..<4).compactMap { makeBuffer(width: width * scale, height: height * scale, format: dstFormat, seed: $0) }
    guard sources.count == 4, dests.count == 4 else {
        print("  \(label): could not allocate buffers (dst \(fourcc(dstFormat)))")
        return
    }

    let processor = VTFrameProcessor()
    do {
        let t0 = now()
        try processor.startSession(configuration: config)
        let startMs = ms(since: t0)
        defer { processor.endSession() }

        var samples: [Double] = []
        for i in 1...(warmupFrames + timedFrames) {
            let out = (0..<destCount).compactMap { frame(dests[(i * 2 + $0) % 4], i) }
            guard let prev = frame(sources[(i - 1) % 4], i - 1), let src = frame(sources[i % 4], i),
                out.count == destCount,
                let params = VTLowLatencyFrameInterpolationParameters(
                    sourceFrame: src, previousFrame: prev, interpolationPhase: phases,
                    destinationFrames: out)
            else {
                print("  \(label): parameters refused (\(destCount) destination frames)")
                return
            }
            let t = now()
            try await processor.process(parameters: params)
            if i > warmupFrames { samples.append(ms(since: t)) }
        }
        report("\(label)", startMs: startMs, samples: samples)
    } catch {
        print("  \(label): FAILED \(error)")
    }
}

let os = ProcessInfo.processInfo.operatingSystemVersionString
print("vt-probe on macOS \(os)\n")

print("Low-latency super resolution")
print("  supported: \(VTLowLatencySuperResolutionScalerConfiguration.isSupported)")
if VTLowLatencySuperResolutionScalerConfiguration.isSupported {
    let lo = VTLowLatencySuperResolutionScalerConfiguration.minimumDimensions
    let hi = VTLowLatencySuperResolutionScalerConfiguration.maximumDimensions
    let size = { (d: CMVideoDimensions?) in d.map { "\($0.width)x\($0.height)" } ?? "unknown" }
    print("  source size limits: \(size(lo)) to \(size(hi))")
    for (w, h) in [(1920, 1080), (1280, 720)] {
        let factors = VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: w, frameHeight: h)
        print("  \(w)x\(h): scale factors \(factors.isEmpty ? "(none)" : factors.map { "\($0)" }.joined(separator: " "))")
        for factor in factors {
            let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: w, frameHeight: h, scaleFactor: factor)
            print("    x\(factor): formats \(formats(config.supportedPixelFormats)); "
                + "dst \(describe(config.destinationPixelBufferAttributes))")
        }
    }
    print("  timing:")
    for (w, h) in [(1920, 1080), (1280, 720)] {
        for factor in VTLowLatencySuperResolutionScalerConfiguration.supportedScaleFactors(frameWidth: w, frameHeight: h) {
            let config = VTLowLatencySuperResolutionScalerConfiguration(frameWidth: w, frameHeight: h, scaleFactor: factor)
            for format in [nv12, p010] where config.supportedPixelFormats.contains(format) {
                await benchSuperResolution(width: w, height: h, scale: factor, format: format)
            }
        }
    }
}

print("\nLow-latency frame interpolation")
print("  supported: \(VTLowLatencyFrameInterpolationConfiguration.isSupported)")
if VTLowLatencyFrameInterpolationConfiguration.isSupported {
    if #available(macOS 27.0, *) {
        for scale in [1, 2] {
            let side = VTLowLatencyFrameInterpolationConfiguration.maximumDimension(forSpatialScaleFactor: scale)
            let pixels = VTLowLatencyFrameInterpolationConfiguration.maximumPixelCount(forSpatialScaleFactor: scale)
            print("  x\(scale) source limits: longest side \(side.map { "\($0)" } ?? "unsupported"), "
                + "pixel count \(pixels.map { "\($0)" } ?? "unsupported")")
        }
    }
    for (w, h) in [(1920, 1080), (1280, 720)] {
        for scale in [nil, 2] as [Int?] {
            for format in [nv12, p010] {
                await benchInterpolation(width: w, height: h, spatialScale: scale, format: format)
            }
        }
    }
}
