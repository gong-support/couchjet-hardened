// metalfx-probe: times the MetalFX spatial scaler on this Mac's GPU and, given a still, writes
// the same frame upscaled by bilinear, Lanczos and MetalFX so they can be compared by eye.
//
// Build and run:
//   xcrun swiftc -O -swift-version 5 tools/metalfx-probe/main.swift -o /tmp/metalfx-probe
//   /tmp/metalfx-probe                       # timings only
//   /tmp/metalfx-probe frame.png out-dir     # timings, then stills in out-dir
//
// Timings are GPU time for the scaler alone on an idle GPU. They bound the cost; they do not
// replace a measurement inside the real render loop.

import CoreGraphics
import Foundation
import ImageIO
import Metal
import MetalFX
import MetalPerformanceShaders
import UniformTypeIdentifiers

let warmupFrames = 10
let timedFrames = 120

guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else {
    print("no Metal device")
    exit(1)
}

func texture(_ width: Int, _ height: Int, _ format: MTLPixelFormat, usage: MTLTextureUsage) -> MTLTexture? {
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
    d.usage = usage.union([.shaderRead, .shaderWrite, .renderTarget])
    d.storageMode = .shared
    return device.makeTexture(descriptor: d)
}

func makeScaler(
    from src: (Int, Int), to dst: (Int, Int), format: MTLPixelFormat, mode: MTLFXSpatialScalerColorProcessingMode
) -> MTLFXSpatialScaler? {
    let d = MTLFXSpatialScalerDescriptor()
    d.inputWidth = src.0
    d.inputHeight = src.1
    d.outputWidth = dst.0
    d.outputHeight = dst.1
    d.colorTextureFormat = format
    d.outputTextureFormat = format
    d.colorProcessingMode = mode
    return d.makeSpatialScaler(device: device)
}

/// Fills an 8-bit texture with a detailed pattern so the scaler has edges to work on.
func fillPattern(_ tex: MTLTexture) {
    var bytes = [UInt8](repeating: 255, count: tex.width * tex.height * 4)
    for y in 0..<tex.height {
        for x in 0..<tex.width {
            let i = (y * tex.width + x) * 4
            bytes[i] = UInt8(truncatingIfNeeded: (x / 3) ^ (y / 2))
            bytes[i + 1] = UInt8(truncatingIfNeeded: (x * y) >> 7)
            bytes[i + 2] = UInt8(truncatingIfNeeded: x + y * 3)
        }
    }
    tex.replace(
        region: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0, withBytes: bytes,
        bytesPerRow: tex.width * 4)
}

func gpuMs(_ encode: (MTLCommandBuffer) -> Void) -> Double? {
    guard let cb = queue.makeCommandBuffer() else { return nil }
    encode(cb)
    cb.commit()
    cb.waitUntilCompleted()
    guard cb.status == .completed else { return nil }
    return (cb.gpuEndTime - cb.gpuStartTime) * 1000
}

func summary(_ samples: [Double]) -> String {
    let sorted = samples.sorted()
    guard !sorted.isEmpty else { return "no samples" }
    let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
    return String(format: "median %.2f ms, p95 %.2f ms, max %.2f ms", sorted[sorted.count / 2], p95, sorted[sorted.count - 1])
}

func time(_ label: String, _ encode: (MTLCommandBuffer) -> Void) {
    var samples: [Double] = []
    for i in 0..<(warmupFrames + timedFrames) {
        guard let ms = gpuMs(encode) else {
            print("  \(label): command buffer failed")
            return
        }
        if i >= warmupFrames { samples.append(ms) }
    }
    print("  \(label): \(summary(samples))")
}

func timeScaler(from src: (Int, Int), to dst: (Int, Int), format: MTLPixelFormat, formatName: String,
    mode: MTLFXSpatialScalerColorProcessingMode, modeName: String)
{
    let label = "\(src.0)x\(src.1) -> \(dst.0)x\(dst.1) \(formatName) \(modeName)"
    guard let scaler = makeScaler(from: src, to: dst, format: format, mode: mode),
        let input = texture(src.0, src.1, format, usage: scaler.colorTextureUsage),
        let output = texture(dst.0, dst.1, format, usage: scaler.outputTextureUsage)
    else {
        print("  \(label): scaler refused this configuration")
        return
    }
    if format == .bgra8Unorm { fillPattern(input) }
    scaler.colorTexture = input
    scaler.outputTexture = output
    scaler.inputContentWidth = src.0
    scaler.inputContentHeight = src.1
    time(label) { scaler.encode(commandBuffer: $0) }
}

func loadImage(_ path: String) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
}

let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

func upload(_ image: CGImage) -> MTLTexture? {
    let (w, h) = (image.width, image.height)
    guard let tex = texture(w, h, .bgra8Unorm, usage: []),
        let ctx = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: bitmapInfo),
        let data = { ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h)); return ctx.data }()
    else { return nil }
    tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
    return tex
}

/// Writes `tex`, or the `crop` rectangle of it, as a PNG.
func save(_ tex: MTLTexture, crop: CGRect? = nil, to url: URL) {
    var bytes = [UInt8](repeating: 0, count: tex.width * tex.height * 4)
    tex.getBytes(
        &bytes, bytesPerRow: tex.width * 4, from: MTLRegionMake2D(0, 0, tex.width, tex.height), mipmapLevel: 0)
    guard let provider = CGDataProvider(data: Data(bytes) as CFData),
        var image = CGImage(
            width: tex.width, height: tex.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: tex.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { return }
    if let crop, let cut = image.cropping(to: crop) { image = cut }
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
}

print("metalfx-probe on \(device.name), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
print("spatial scaler supported: \(MTLFXSpatialScalerDescriptor.supportsDevice(device))\n")
guard MTLFXSpatialScalerDescriptor.supportsDevice(device) else { exit(0) }

print("GPU time per frame, scaler only")
let source = (1920, 1080)
// 4K, the 16-inch MacBook Pro panel's 16:9 area, 5K, and 1440p.
for target in [(3840, 2160), (3456, 1944), (5120, 2880), (2560, 1440)] {
    timeScaler(from: source, to: target, format: .bgra8Unorm, formatName: "bgra8", mode: .perceptual, modeName: "perceptual")
}
timeScaler(from: source, to: (3840, 2160), format: .bgra8Unorm, formatName: "bgra8", mode: .linear, modeName: "linear")
timeScaler(from: source, to: (3840, 2160), format: .rgba16Float, formatName: "rgba16f", mode: .hdr, modeName: "hdr")
timeScaler(from: source, to: (3840, 2160), format: .rgba16Float, formatName: "rgba16f", mode: .linear, modeName: "linear")
timeScaler(from: source, to: (3840, 2160), format: .bgr10a2Unorm, formatName: "bgr10a2", mode: .perceptual, modeName: "perceptual")
timeScaler(from: source, to: (3840, 2160), format: .bgr10a2Unorm, formatName: "bgr10a2", mode: .hdr, modeName: "hdr")

let args = CommandLine.arguments
guard args.count >= 3 else {
    print("\nno still given; pass <image> <out-dir> to write comparison stills")
    exit(0)
}
guard let image = loadImage(args[1]), let input = upload(image) else {
    print("\ncould not load \(args[1])")
    exit(1)
}
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
let (w, h) = (input.width, input.height)
let (ow, oh) = (w * 2, h * 2)
print("\nstills: \(w)x\(h) -> \(ow)x\(oh)")

guard let scaler = makeScaler(from: (w, h), to: (ow, oh), format: .bgra8Unorm, mode: .perceptual),
    let bilinearOut = texture(ow, oh, .bgra8Unorm, usage: []),
    let lanczosOut = texture(ow, oh, .bgra8Unorm, usage: []),
    let metalfxOut = texture(ow, oh, .bgra8Unorm, usage: scaler.outputTextureUsage)
else {
    print("could not set up the comparison")
    exit(1)
}
let bilinear = MPSImageBilinearScale(device: device)
let lanczos = MPSImageLanczosScale(device: device)
scaler.colorTexture = input
scaler.outputTexture = metalfxOut
scaler.inputContentWidth = w
scaler.inputContentHeight = h
time("bilinear") { bilinear.encode(commandBuffer: $0, sourceTexture: input, destinationTexture: bilinearOut) }
time("lanczos") { lanczos.encode(commandBuffer: $0, sourceTexture: input, destinationTexture: lanczosOut) }
time("metalfx") { scaler.encode(commandBuffer: $0) }

// Full frames, plus a centre crop at output resolution that is small enough to compare 1:1.
let crop = CGRect(x: ow / 2 - 480, y: oh / 2 - 270, width: 960, height: 540)
for (name, tex) in [("bilinear", bilinearOut), ("lanczos", lanczosOut), ("metalfx", metalfxOut)] {
    save(tex, to: outDir.appending(path: "\(name).png"))
    save(tex, crop: crop, to: outDir.appending(path: "\(name)-crop.png"))
}
print("wrote bilinear, lanczos and metalfx stills (full and centre crop) to \(outDir.path)")
