import Network
import os
import SwiftUI

/// Talks to real PlayStations on the local network. Discovery and the connection check use
/// the console's own discovery protocol, in Rust (`rp-ffi` over `crates/rp-proto/src/discovery.rs`).
/// Streaming uses the Rust engine and fork-specific Keychain keys. No Internet fallback.
struct LANEngine: RemotePlayEngine {
    private let known = Known()

    /// This fork's production Apple client only accepts private or link-local IPv4 destinations.
    static func isLocalAddress(_ address: String) -> Bool {
        let fields = address.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 4,
              fields.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy({ (48...57).contains($0) }) }),
              fields.allSatisfy({ UInt8($0) != nil })
        else { return false }
        let octets = fields.compactMap { UInt8($0) }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 169 && octets[1] == 254)
    }

    func discover() async throws -> [Console] {
        #if os(iOS)
        // iOS drops broadcast without Apple's multicast entitlement, which this app doesn't
        // have, so each address of this device's own subnets is also asked directly.
        let subnets = Self.localSubnets()
        async let swept = subnets.isEmpty ? [] : ((try? await Self.discovery(nil) {
            try sweepConsoles(subnets: subnets, timeoutMs: 2000)
        }) ?? [])
        var hosts: [FoundConsole] = []
        var broadcastError: Error?
        do {
            hosts = try await Self.discovery(nil) { try discoverConsoles(target: nil, timeoutMs: 2000) }
        } catch {
            broadcastError = error
        }
        let found = await swept
        // Only when both ways failed is nothing known about the consoles that didn't answer.
        if let broadcastError, found.isEmpty { throw broadcastError }
        for h in found where !hosts.contains(where: { $0.address == h.address }) { hosts.append(h) }
        #else
        let hosts = try await Self.discovery(nil) { try discoverConsoles(target: nil, timeoutMs: 2000) }
        #endif
        return await hosts.filter { Self.isLocalAddress($0.address) }.asyncMap { await remember($0) }
    }

    #if os(iOS)
    /// This device's private IPv4 networks (Wi-Fi, Ethernet), as CIDR, at most a /22 each
    /// (`sweepConsoles` refuses wider). Cellular and loopback are left out.
    static func localSubnets() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var out: [String] = []
        for ifa in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = ifa.pointee
            let name = String(cString: i.ifa_name)
            guard name.hasPrefix("en"), let a = i.ifa_addr, let m = i.ifa_netmask,
                  a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            let mask = m.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            // Link-local (169.254/16) has no console to find.
            guard ip >> 16 != 0xA9FE else { continue }
            let prefix = max(mask.nonzeroBitCount, 22)
            let net = ip & (prefix == 0 ? 0 : UInt32.max << (32 - prefix))
            let cidr = "\(net >> 24).\((net >> 16) & 255).\((net >> 8) & 255).\(net & 255)/\(prefix)"
            if !out.contains(cidr) { out.append(cidr) }
        }
        // Four /22s is the sweep's limit.
        return Array(out.prefix(4))
    }
    #endif

    func probe(address: String) async throws -> Console {
        guard Self.isLocalAddress(address) else { throw EngineError.noAnswer(address) }
        let hosts = try await Self.discovery(address) { try discoverConsoles(target: address, timeoutMs: 2000) }
        guard let host = hosts.first(where: { Self.isLocalAddress($0.address) }) else { throw EngineError.noAnswer(address) }
        return await remember(host)
    }

    /// PIN pairing through Rust (`Pairing.pair`), which saves the keys `connect` reads.
    func pair(_ id: Console.ID, pin: String) async throws {
        guard let address = await known.address(for: id) else { throw PairingProblem.unreachable }
        guard Self.isLocalAddress(address) else { throw PairingProblem.unreachable }
        try await Pairing.pair(address: address, pin: pin, expectedHostID: id)
    }

    /// Times a real discovery round trip to the console.
    func measure(_ id: Console.ID) async throws -> LinkInfo {
        guard let address = await known.address(for: id) else { throw LANEngineError.notYet }
        let start = ContinuousClock.now
        let host = try await Self.discovery(address) { try probeConsole(address: address, timeoutMs: 1000) }
        guard host != nil else { throw EngineError.noAnswer(address) }
        let elapsed = (ContinuousClock.now - start).components
        let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        let wired = await Self.macIsWired()
        return LinkInfo(rttMs: ms, wired: wired, resolution: ms < 10 ? 1080 : 720, fps: 60, hdr: false)
    }

    /// No PSN network discovery or Internet sessions in the hardened Apple app.
    func internetConsoles() async throws -> [InternetConsole] { throw EngineError.signInNeeded }

    enum Route: Equatable {
        case thisNetwork
        case none
    }

    static func route(for console: Console, hasKeys: Bool, answersHere: @Sendable () async -> Bool) async -> Route {
        guard hasKeys, !console.address.isEmpty else { return .none }
        if console.playsOverInternet, !(await answersHere()) { return .none }
        return .thisNetwork
    }

    func connect(_ console: Console, options: StreamOptions) -> AsyncThrowingStream<SessionEvent, Error> {
        let known = known
        // The session, once there is one, so that ending the stream stops it.
        let started = OSAllocatedUnfairLock<(runner: EngineSessionRunner?, ended: Bool)>(initialState: (nil, false))
        return AsyncThrowingStream { continuation in
            let task = Task {
                guard Self.isLocalAddress(console.address) else {
                    return continuation.finish(throwing: LANEngineError.notYet)
                }
                let keys = RegistKeys.load(hostID: console.id, name: console.name)
                let route = await Self.route(for: console, hasKeys: keys != nil) {
                    let address = console.address
                    return (try? await Task.detached { try probeConsole(address: address, timeoutMs: 1000) }.value) != nil
                }
                if Task.isCancelled { return continuation.finish() }
                let (runner, events): (EngineSessionRunner?, AsyncThrowingStream<SessionEvent, Error>)
                switch (route, keys) {
                case let (.thisNetwork, keys?):
                    (runner, events) = EngineSessionRunner.connect(console, keys: keys, options: options)
                default:
                    return continuation.finish(throwing: LANEngineError.notYet)
                }
                if let runner {
                    // Ended while it was being started: stop it here, nothing else will.
                    let ended = started.withLock { state -> Bool in
                        if !state.ended { state.runner = runner }
                        return state.ended
                    }
                    if ended { runner.stop() }
                    // Kept so "Stop and Turn Off" can reach the live session; replaced by the next connect.
                    await known.set(console.id, runner: runner)
                }
                do {
                    for try await event in events { continuation.yield(event) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                if let runner { await known.clear(console.id, runner: runner) }
            }
            continuation.onTermination = { _ in
                task.cancel()
                started.withLock { state -> EngineSessionRunner? in
                    defer { state = (nil, true) }
                    return state.runner
                }?.stop()
            }
        }
    }

    func setMicMuted(_ id: Console.ID, _ muted: Bool) async {
        await known.runner(for: id)?.setMicMuted(muted)
    }

    func setGameSound(_ id: Console.ID, muted: Bool, volume: Float) async {
        await known.runner(for: id)?.setGameSound(muted: muted, volume: volume)
    }

    func setVideoVisible(_ id: Console.ID, _ visible: Bool) async {
        await known.runner(for: id)?.setVideoVisible(visible)
    }

    func changePicture(_ id: Console.ID, _ options: StreamOptions) async -> Bool {
        await known.runner(for: id)?.changePicture(options) ?? false
    }

    func submitPasscode(_ id: Console.ID, _ passcode: String) async throws {
        guard let runner = await known.runner(for: id) else { throw LANEngineError.notYet }
        try runner.submitPasscode(passcode)
    }

    func rest(_ id: Console.ID) async throws {
        guard let runner = await known.runner(for: id) else { throw LANEngineError.notYet }
        try await Task.detached { try runner.rest() }.value
    }

    func lastFrame(_ id: Console.ID, final: Bool) async -> Data? {
        // Never capture a gameplay thumbnail. Release the retained runner at session end.
        if final { _ = await known.latest(for: id, forget: true) }
        return nil
    }

    /// Runs a blocking Rust discovery call off the main actor. An address that isn't one gets
    /// the same answer as a silent console.
    private static func discovery<T: Sendable>(
        _ address: String?, _ call: @escaping @Sendable () throws -> T
    ) async throws -> T {
        do {
            return try await Task.detached(operation: call).value
        } catch DiscoveryError.NotAnAddress {
            throw EngineError.noAnswer(address ?? "")
        } catch let DiscoveryError.Network(message) {
            throw EngineMessage(message: message)
        }
    }

    private func remember(_ host: FoundConsole) async -> Console {
        let console = Console(
            id: host.hostId ?? host.address,
            name: host.name ?? "PlayStation",
            model: host.isPs5 ? .ps5 : .ps4,
            address: host.address,
            firmware: host.systemVersion ?? "",
            state: host.standby ? .resting : .ready,
            runningApp: host.runningApp.map { RunningApp(title: $0, palette: .standby) },
            // Paired once `rp regist` saved keys for it; in-app pairing comes later.
            isPaired: RegistKeys.load(hostID: host.hostId, name: host.name ?? "") != nil,
            link: nil)
        await known.set(console.id, address: host.address)
        return console
    }

    /// First path update only; a continuation resumed from `pathUpdateHandler` could resume twice.
    private static func macIsWired() async -> Bool {
        for await path in NWPathMonitor() { return path.usesInterfaceType(.wiredEthernet) }
        return false
    }
}

enum LANEngineError: LocalizedError {
    case notYet

    var errorDescription: String? {
        "Couchjet can find your PlayStation, but playing isn’t ready yet. It’s still being built."
    }
}

private actor Known {
    private var addresses: [Console.ID: String] = [:]
    private var runners: [Console.ID: EngineSessionRunner] = [:]
    /// The newest session per console, kept after it ends: its last picture is read once the
    /// stream has stopped, and that read lets it go. Replaced by the next connect.
    private var latest: [Console.ID: EngineSessionRunner] = [:]
    func set(_ id: Console.ID, address: String) { addresses[id] = address }
    func address(for id: Console.ID) -> String? { addresses[id] }
    func set(_ id: Console.ID, runner: EngineSessionRunner) {
        runners[id] = runner
        latest[id] = runner
    }
    func runner(for id: Console.ID) -> EngineSessionRunner? { runners[id] }
    func latest(for id: Console.ID, forget: Bool) -> EngineSessionRunner? {
        forget ? latest.removeValue(forKey: id) : latest[id]
    }
    func clear(_ id: Console.ID, runner: EngineSessionRunner) {
        if runners[id] === runner { runners[id] = nil }
    }
}

private extension Array where Element: Sendable {
    func asyncMap<T>(_ transform: (Element) async -> T) async -> [T] {
        var out: [T] = []
        for e in self { out.append(await transform(e)) }
        return out
    }
}
