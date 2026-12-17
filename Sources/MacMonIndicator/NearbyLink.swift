import CryptoKit
import Foundation
import Network

/// A faster way to your other Macs' copies than iCloud Drive, while they're on the same local
/// network or tailnet (see OtherMacs). Each Mac that shares listens for connections and advertises
/// itself with Bonjour; the others find it there and ask it for the latest directly, so it arrives
/// in a few seconds instead of after a request and its answer have both gone through iCloud.
///
/// Bonjour doesn't cross Tailscale (it is multicast, which Tailscale doesn't carry), so each Mac
/// also puts its Tailscale addresses and its port in its copy in iCloud Drive (Info.networkHosts,
/// networkPort), and a Mac that Bonjour doesn't find is tried there (see Tailscale). The port
/// stays the same from one launch to the next when it can, so that copy rarely needs updating.
///
/// Only your Macs can connect. Each Mac makes a random key and puts it in its copy in iCloud Drive
/// (ShareFolder.Info.networkKey); connections to it use TLS with that key as a pre-shared key, so
/// both ends prove they have it, and what is sent is encrypted (with a key of its own for each
/// connection, so a key found later doesn't open what was sent before). Other devices on the
/// network can see that a Mac offers the service, under its ID, and nothing more. Connections are
/// only taken from the networks this Mac is on and from Tailscale (see LocalAddresses).
///
/// One request per connection: the asking Mac sends a Request, and the other Mac answers with its
/// info (as in info.json) and, if asked, its history and process history copies, each in a frame
/// of its own (see Frames). Then it closes the connection.
///
/// Started and stopped on `callbackQueue` (the main queue in the app), where `handle`, `onChange`
/// and the replies to `fetch` come too; connections run on a queue of their own.
final class NearbyLink {
    static let serviceType = "_macmon-share._tcp"
    /// Bumped when a request or reply changes in a way an older app can't read. Macs advertise it,
    /// and only Macs with the same one are used.
    static let format = 1
    /// The biggest frame read: a process history copy is a few MB.
    static let maxFrame = 64 << 20
    /// Connections served at once; more are closed right away.
    private static let maxServing = 8
    /// A connection served longer than this is closed (a reply takes a few seconds at most).
    private static let serveTimeout: TimeInterval = 60

    struct Request: Codable, Equatable {
        var format = NearbyLink.format
        /// With a copy of the history (the charts).
        var history = false
        /// With a fresh process scan; without, the processes last scanned.
        var processes = false
        /// With a copy of process history.
        var processHistory = false
        /// Watching: with the readings after this time (by the other Mac's clock, as in
        /// `Info.latestTime`), and the other Mac reads every second for a while. Optional, so an app
        /// from before reads this request (and answers with its latest reading only).
        var since: Double? = nil
    }

    struct Reply {
        var info: ShareFolder.Info
        /// Asked for: the history copy (HistoryStore.fileData).
        var history: Data?
        /// Asked for: the process history copy (ProcessTracker.makeCopy, compressed); nil when that
        /// Mac has none (process history is off there).
        var processHistory: Data?
        /// Where it came from (set by `fetch`, not sent).
        var via: NWEndpoint?
    }

    /// Answers another Mac's request: call `reply` once, from any queue; nil closes the connection
    /// without an answer.
    var handle: ((Request, @escaping (Reply?) -> Void) -> Void)?
    /// The Macs found on the network changed (`endpoints`).
    var onChange: (() -> Void)?
    /// Listening, on this port.
    var onListening: ((NWEndpoint.Port) -> Void)?
    /// Your other Macs found on the network with Bonjour: ID → where to connect.
    private(set) var endpoints: [String: NWEndpoint] = [:]
    /// The port listening on, once it is.
    private(set) var port: NWEndpoint.Port?
    /// A port asked for that is taken (e.g. by the copy a quiet restart replaces, which is about to
    /// quit) is tried this many more times, this far apart, before any port will do.
    var portRetries = 5
    var portRetryDelay: TimeInterval = 2

    private let me: String
    private let key: Data
    private let callbackQueue: DispatchQueue
    private let queue = DispatchQueue(label: "MacMonIndicator.nearby", qos: .utility)
    private var running = false
    private var listener: NWListener?
    private var browser: NWBrowser?
    /// Connections being served (queue only).
    private var serving = 0

    /// `me`: this Mac's ID; `key`: its networkKey, which Macs connecting to it use.
    init(me: String, key: Data, callbackQueue: DispatchQueue = .main) {
        self.me = me
        self.key = key
        self.callbackQueue = callbackQueue
    }

    deinit { stop() }

    /// Listens on `port` (any port when nil, or when it stays taken), advertised with Bonjour
    /// unless `advertise` is false; with `browse`, looks for your other Macs.
    func start(port: NWEndpoint.Port? = nil, advertise: Bool = true, browse: Bool = true) {
        guard !running else { return }
        running = true
        listen(advertise: advertise, wanted: port)
        if browse { self.browse() }
    }

    func stop() {
        running = false
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
        endpoints = [:]
        port = nil
    }

    // MARK: - Messages

    /// TLS with a pre-shared key: one made from `key` (a Mac's networkKey), with that Mac's ID as
    /// its identity. Both ends use the same: the Mac listening, and the Macs connecting to it.
    static func parameters(key: Data, id: String) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        // Not the key itself: a key made from it for this use only.
        let psk = Data(HMAC<SHA256>.authenticationCode(for: Data("MacMonIndicator local network".utf8), using: SymmetricKey(data: key)))
        let pskData = psk.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data(id.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(sec, pskData as __DispatchData, identity as __DispatchData)
        // TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256: the key proves who is who, and each
        // connection agrees on a key of its own. Pre-shared keys are TLS 1.2 here.
        sec_protocol_options_append_tls_ciphersuite(sec, tls_ciphersuite_t(rawValue: 0xCCAC)!)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(sec, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 5
        tcp.noDelay = true
        return NWParameters(tls: tls, tcp: tcp)
    }

    static func frameCount(_ r: Request) -> Int { 1 + (r.history ? 1 : 0) + (r.processHistory ? 1 : 0) }

    /// A reply as frames: the info, then what was asked for (an empty frame for none).
    static func frames(_ reply: Reply, for r: Request) throws -> [Data] {
        var out = [try ShareFolder.encoder.encode(reply.info)]
        if r.history { out.append(reply.history ?? Data()) }
        if r.processHistory { out.append(reply.processHistory ?? Data()) }
        return out
    }

    /// The reply in `frames`; nil when it isn't one to `r`.
    static func reply(_ frames: [Data], for r: Request) -> Reply? {
        guard frames.count == frameCount(r),
              let info = try? ShareFolder.decoder.decode(ShareFolder.Info.self, from: frames[0]) else { return nil }
        var reply = Reply(info: info)
        var i = 1
        if r.history {
            reply.history = frames[i].isEmpty ? nil : frames[i]
            i += 1
        }
        if r.processHistory { reply.processHistory = frames[i].isEmpty ? nil : frames[i] }
        return reply
    }

    /// The Macs in Bonjour results: ID (from the TXT record; the service name, which Bonjour may
    /// change on a clash, is the ID too) → endpoint. This Mac and Macs with another format are left out.
    static func macs(in results: Set<NWBrowser.Result>, me: String) -> [String: NWEndpoint] {
        var out: [String: NWEndpoint] = [:]
        for r in results {
            guard case .service(let name, _, _, _) = r.endpoint else { continue }
            var id = name
            if case .bonjour(let txt) = r.metadata {
                if let v = txt["v"], v != String(format) { continue }
                if let i = txt["id"], !i.isEmpty { id = i }
            }
            guard id != me else { continue }
            out[id] = r.endpoint
        }
        return out
    }

    // MARK: - Asking

    /// Asks the Mac `id` for its latest, at each of `endpoints` in turn until one answers (where
    /// Bonjour found it, then its Tailscale addresses); `key` is that Mac's networkKey. Nil when
    /// none can be reached, answers within `timeout`, or has the key.
    func fetch(endpoints: [NWEndpoint], id: String, key: Data, request: Request, timeout: TimeInterval = 15,
               done: @escaping (Reply?) -> Void) {
        guard let first = endpoints.first else {
            callbackQueue.async { done(nil) }
            return
        }
        fetch(endpoint: first, id: id, key: key, request: request, timeout: timeout) { [weak self] reply in
            guard reply == nil, endpoints.count > 1, let self else { done(reply); return }
            self.fetch(endpoints: Array(endpoints.dropFirst()), id: id, key: key, request: request, timeout: timeout, done: done)
        }
    }

    func fetch(endpoint: NWEndpoint, id: String, key: Data, request: Request, timeout: TimeInterval = 15,
               done: @escaping (Reply?) -> Void) {
        let c = NWConnection(to: endpoint, using: Self.parameters(key: key, id: id))
        let expected = Self.frameCount(request)
        let callbackQueue = self.callbackQueue
        // All on `queue`.
        var frames = Frames(maxLength: Self.maxFrame)
        var got: [Data] = []
        var finished = false
        func finish(_ r: Reply?) {
            guard !finished else { return }
            finished = true
            c.stateUpdateHandler = nil
            c.cancel()
            callbackQueue.async { done(r) }
        }
        func receive() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, complete, error in
                if let data {
                    frames.append(data)
                    do {
                        while got.count < expected, let f = try frames.next() { got.append(f) }
                    } catch {
                        finish(nil)
                        return
                    }
                    if got.count == expected {
                        var reply = Self.reply(got, for: request)
                        reply?.via = endpoint
                        finish(reply)
                        return
                    }
                }
                if complete || error != nil {
                    finish(nil)
                    return
                }
                receive()
            }
        }
        c.stateUpdateHandler = { state in
            switch state {
            case .ready:
                guard let body = try? JSONEncoder().encode(request) else { finish(nil); return }
                c.send(content: Frames.frame(body), completion: .contentProcessed { _ in })
                receive()
            case .waiting, .failed, .cancelled: // waiting: can't be reached, or another key
                finish(nil)
            default:
                break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeout) { finish(nil) }
    }

    // MARK: - Answering

    /// Listens on `wanted` (nil: any port); `attempt`: how many times it was taken already.
    private func listen(advertise: Bool, wanted: NWEndpoint.Port?, attempt: Int = 0) {
        let params = Self.parameters(key: key, id: me)
        // Not acceptLocalOnly, which would turn Tailscale away: `serve` checks where a connection
        // comes from. Nor reuse of the port: another listener could then take connections meant
        // for this one (a taken port is tried again instead, see `listenAgain`).
        let l: NWListener
        do { l = try NWListener(using: params, on: wanted ?? .any) } catch {
            log.error("local network: can't listen: \(error.localizedDescription, privacy: .public)")
            listenAgain(advertise: advertise, wanted: wanted, attempt: attempt)
            return
        }
        if advertise {
            let txt = NWTXTRecord(["id": me, "v": String(Self.format)])
            l.service = NWListener.Service(name: me, type: Self.serviceType, txtRecord: txt.data)
        }
        l.newConnectionHandler = { [weak self] c in
            guard let self else { c.cancel(); return }
            self.serve(c)
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            guard let self, let l else { return }
            switch state {
            case .ready:
                guard let port = l.port else { return }
                self.callbackQueue.async {
                    guard self.running, self.listener === l else { return }
                    self.port = port
                    self.onListening?(port)
                }
            case .failed(let error):
                log.error("local network: listening on \(wanted.map { String($0.rawValue) } ?? "any port", privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                l.cancel()
                self.callbackQueue.async {
                    guard self.running, self.listener === l else { return }
                    self.listenAgain(advertise: advertise, wanted: wanted, attempt: attempt)
                }
            default:
                break
            }
        }
        l.start(queue: queue)
        listener = l
    }

    /// After listening failed: the port asked for again in a moment (it is most likely taken, for
    /// a few seconds at most), then any port; any port again in a while (e.g. after the network changed).
    private func listenAgain(advertise: Bool, wanted: NWEndpoint.Port?, attempt: Int) {
        let next: NWEndpoint.Port? = wanted != nil && attempt < portRetries ? wanted : nil
        let delay = wanted == nil ? 30 : next == nil ? 0 : portRetryDelay
        callbackQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.running else { return }
            self.listen(advertise: advertise, wanted: next, attempt: next == nil ? 0 : attempt + 1)
        }
    }

    /// One connection from another Mac: its request, then the reply. Queue only.
    private func serve(_ c: NWConnection) {
        guard serving < Self.maxServing, LocalAddresses.accepts(c.endpoint) else { c.cancel(); return }
        serving += 1
        var ended = false
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .waiting, .failed:
                c.cancel()
            case .cancelled:
                guard !ended else { return }
                ended = true
                c.stateUpdateHandler = nil
                self?.serving -= 1
            default:
                break
            }
        }
        c.start(queue: queue)
        queue.asyncAfter(deadline: .now() + Self.serveTimeout) { c.cancel() }
        var frames = Frames(maxLength: 4096) // requests are tiny
        func receive() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
                guard let self else { c.cancel(); return }
                if let data { frames.append(data) }
                let frame: Data?
                do { frame = try frames.next() } catch { c.cancel(); return }
                if let frame {
                    guard let r = try? JSONDecoder().decode(Request.self, from: frame), r.format == Self.format else {
                        c.cancel()
                        return
                    }
                    self.callbackQueue.async {
                        guard let handle = self.handle else { c.cancel(); return }
                        handle(r) { reply in self.queue.async { self.send(reply, for: r, on: c) } }
                    }
                    return
                }
                if complete || error != nil {
                    c.cancel()
                    return
                }
                receive()
            }
        }
        receive()
    }

    private func send(_ reply: Reply?, for r: Request, on c: NWConnection) {
        guard let reply, let frames = try? Self.frames(reply, for: r) else { c.cancel(); return }
        var out = Data()
        for f in frames { out.append(Frames.frame(f)) }
        c.send(content: out, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
        // The asking Mac closes the connection once it has it all (or the timeout does).
        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in c.cancel() }
    }

    // MARK: - Finding

    private func browse() {
        let params = NWParameters()
        params.includePeerToPeer = false
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            let found = Self.macs(in: results, me: self.me)
            self.callbackQueue.async {
                guard self.running, found != self.endpoints else { return }
                self.endpoints = found
                self.onChange?()
            }
        }
        var said = false
        b.stateUpdateHandler = { [weak self, weak b] state in
            guard let self, let b else { return }
            switch state {
            case .waiting(let error):
                // Most likely Local Network access is off for the app (System Settings › Privacy &
                // Security › Local Network). iCloud Drive still works.
                if !said { log.notice("local network: waiting to browse: \(error.localizedDescription, privacy: .public)") }
                said = true
            case .failed(let error):
                log.error("local network: browsing failed: \(error.localizedDescription, privacy: .public)")
                b.cancel()
                self.callbackQueue.asyncAfter(deadline: .now() + 30) { [weak self] in
                    guard let self, self.running, self.browser === b else { return }
                    self.browse()
                }
            default:
                break
            }
        }
        b.start(queue: queue)
        browser = b
    }
}

/// Messages on a connection (see NearbyLink): each is its length (4 bytes, big-endian), then that
/// many bytes.
struct Frames {
    struct TooLong: Error {}

    let maxLength: Int
    private var buffer = Data()

    init(maxLength: Int) { self.maxLength = maxLength }

    static func frame(_ payload: Data) -> Data {
        var n = UInt32(payload.count).bigEndian
        var out = Data(bytes: &n, count: 4)
        out.append(payload)
        return out
    }

    mutating func append(_ data: Data) { buffer.append(data) }

    /// The next whole message; nil until all of it has arrived. Throws when one is longer than
    /// `maxLength` (the connection is then dropped).
    mutating func next() throws -> Data? {
        guard buffer.count >= 4 else { return nil }
        let s = buffer.startIndex
        let n = Int(buffer[s]) << 24 | Int(buffer[s + 1]) << 16 | Int(buffer[s + 2]) << 8 | Int(buffer[s + 3])
        guard n <= maxLength else { throw TooLong() }
        guard buffer.count >= 4 + n else { return nil }
        let payload = buffer.subdata(in: s + 4 ..< s + 4 + n)
        buffer = buffer.subdata(in: s + 4 + n ..< buffer.endIndex)
        return payload
    }
}

/// Tailscale's addresses: 100.64.0.0/10 and fd7a:115c:a1e0::/48 (see NearbyLink).
enum Tailscale {
    static func isTailscale(v4 b: [UInt8]) -> Bool { b.count == 4 && b[0] == 100 && b[1] & 0xC0 == 64 }
    static func isTailscale(v6 b: [UInt8]) -> Bool { b.count == 16 && Array(b[0..<6]) == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] }

    /// An address another Mac published as one of its Tailscale addresses: only those are connected to.
    static func isTailscale(_ host: String) -> Bool {
        if let a = IPv4Address(host) { return isTailscale(v4: Array(a.rawValue)) }
        if let a = IPv6Address(host) { return isTailscale(v6: Array(a.rawValue)) }
        return false
    }

    /// This Mac's Tailscale addresses, IPv4 first; none while Tailscale is off. Only on Tailscale's
    /// kind of interface (utun): another network can hand out 100.64.0.0/10 addresses too, and
    /// there they would lead somewhere else.
    static func addresses() -> [String] {
        let all = LocalAddresses.interfaces().filter { $0.name.hasPrefix("utun") }
        let v4 = all.filter { isTailscale(v4: $0.address) }, v6 = all.filter { isTailscale(v6: $0.address) }
        return (v4 + v6).compactMap { LocalAddresses.string($0.address) }
    }
}

/// Where connections to this Mac are taken from (see NearbyLink): its own networks, as
/// acceptLocalOnly would, and Tailscale. The key is what keeps others out; this keeps the rest
/// of the internet from even trying.
enum LocalAddresses {
    struct Interface {
        var name: String
        /// 4 bytes (IPv4) or 16 (IPv6).
        var address: [UInt8]
        var mask: [UInt8]
    }

    /// The addresses of this Mac's interfaces that are up.
    static func interfaces() -> [Interface] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        var out: [Interface] = []
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let ifa = p.pointee
            guard ifa.ifa_flags & UInt32(IFF_UP) != 0, let a = bytes(ifa.ifa_addr) else { continue }
            let mask = bytes(ifa.ifa_netmask) ?? [UInt8](repeating: 0xFF, count: a.count)
            out.append(Interface(name: String(cString: ifa.ifa_name), address: a, mask: mask.count == a.count ? mask : [UInt8](repeating: 0xFF, count: a.count)))
        }
        return out
    }

    private static func bytes(_ sa: UnsafeMutablePointer<sockaddr>?) -> [UInt8]? {
        guard let sa else { return nil }
        switch Int32(sa.pointee.sa_family) {
        case AF_INET:
            var a = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return withUnsafeBytes(of: &a) { Array($0) }
        case AF_INET6:
            var a = sa.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            return withUnsafeBytes(of: &a) { Array($0) }
        default:
            return nil
        }
    }

    /// "100.84.1.2", "fd7a:115c:a1e0::1".
    static func string(_ b: [UInt8]) -> String? {
        var buf = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        let family = b.count == 4 ? AF_INET : AF_INET6
        guard b.count == 4 || b.count == 16, inet_ntop(family, b, &buf, socklen_t(buf.count)) != nil else { return nil }
        return String(cString: buf)
    }

    /// Whether a connection from `endpoint` is taken.
    static func accepts(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        let b: [UInt8]
        switch host {
        case .ipv4(let a): b = Array(a.rawValue)
        case .ipv6(let a): b = Array(a.rawValue)
        default: return false
        }
        return accepts(b, interfaces: interfaces())
    }

    /// Loopback and link-local; on the subnet of one of `interfaces`; or Tailscale's, while this
    /// Mac is on Tailscale too (`interfaces` has a Tailscale address).
    static func accepts(_ remote: [UInt8], interfaces: [Interface]) -> Bool {
        var b = remote
        if b.count == 16, b[0..<10].allSatisfy({ $0 == 0 }), b[10] == 0xFF, b[11] == 0xFF { b = Array(b[12..<16]) } // ::ffff:a.b.c.d
        if b.count == 4 {
            if b[0] == 127 || (b[0] == 169 && b[1] == 254) { return true }
            if Tailscale.isTailscale(v4: b) {
                return interfaces.contains { $0.name.hasPrefix("utun") && Tailscale.isTailscale(v4: $0.address) }
            }
        } else if b.count == 16 {
            if b == [UInt8](repeating: 0, count: 15) + [1] || (b[0] == 0xFE && b[1] & 0xC0 == 0x80) { return true }
            if Tailscale.isTailscale(v6: b) {
                return interfaces.contains { $0.name.hasPrefix("utun") && Tailscale.isTailscale(v6: $0.address) }
            }
        } else {
            return false
        }
        return interfaces.contains { i in
            i.address.count == b.count && !i.mask.allSatisfy({ $0 == 0xFF }) && i.mask.contains(where: { $0 != 0 })
                && zip(zip(i.address, i.mask), b).allSatisfy { am, r in am.0 & am.1 == r & am.1 }
        }
    }
}
