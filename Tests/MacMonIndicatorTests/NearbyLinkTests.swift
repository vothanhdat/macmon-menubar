import Foundation
import Network
import Testing
@testable import MacMonIndicator

/// Your other Macs on the local network (NearbyLink.swift): the messages, the key in a Mac's copy,
/// and a real connection on this Mac (loopback, no Bonjour) with the right key and a wrong one.
@Suite struct NearbyLinkTests {
    let t0: Double = 1_800_000_000

    private func info(_ id: String = "mini", key: String? = nil) -> ShareFolder.Info {
        var s = Sample()
        s.cpu = 42
        var i = ShareFolder.Info(id: id, name: "Mac mini", model: "Mac16,10", app: "test", published: t0, hasBattery: false,
                                 latest: s.values, processes: nil, processesTime: nil, answered: [:])
        i.networkKey = key
        return i
    }

    @Test func framesArriveInPieces() throws {
        let messages = [Data("hello".utf8), Data(), Data((0..<100_000).map { UInt8($0 % 251) })]
        var wire = Data()
        for m in messages { wire.append(Frames.frame(m)) }
        #expect(wire.count == messages.reduce(0) { $0 + 4 + $1.count })
        // Any split: byte by byte at first (a length cut in two), then in odd sizes.
        var f = Frames(maxLength: 1 << 20)
        var got: [Data] = []
        var i = wire.startIndex
        var step = 1
        while i < wire.endIndex {
            let end = min(i + step, wire.endIndex)
            f.append(wire.subdata(in: i..<end))
            while let m = try f.next() { got.append(m) }
            i = end
            step = i < 12 ? 1 : 7_919
        }
        #expect(got == messages)
        #expect(try f.next() == nil)
    }

    @Test func tooLongIsRefused() throws {
        var f = Frames(maxLength: 10)
        f.append(Frames.frame(Data(count: 11)).prefix(4)) // the length alone is enough to tell
        #expect(throws: Frames.TooLong.self) { try f.next() }
        var ok = Frames(maxLength: 10)
        ok.append(Frames.frame(Data(count: 10)))
        #expect(try ok.next()?.count == 10)
    }

    @Test func replyFramesMatchTheRequest() throws {
        let history = Data(repeating: 1, count: 300), process = Data(repeating: 2, count: 50)
        let full = NearbyLink.Reply(info: info(), history: history, processHistory: process)
        for (h, p) in [(false, false), (true, false), (false, true), (true, true)] {
            let r = NearbyLink.Request(history: h, processHistory: p)
            let frames = try NearbyLink.frames(full, for: r)
            #expect(frames.count == NearbyLink.frameCount(r))
            let back = try #require(NearbyLink.reply(frames, for: r))
            #expect(back.info.id == "mini" && back.info.latest == full.info.latest)
            #expect(back.history == (h ? history : nil))
            #expect(back.processHistory == (p ? process : nil))
            // Frames for another request aren't a reply to this one.
            #expect(NearbyLink.reply(frames + [Data()], for: r) == nil)
        }
        // A Mac without process history answers with an empty frame: none.
        let none = NearbyLink.Reply(info: info(), history: nil, processHistory: nil)
        let r = NearbyLink.Request(processHistory: true)
        let back = try #require(NearbyLink.reply(try NearbyLink.frames(none, for: r), for: r))
        #expect(back.processHistory == nil)
        #expect(NearbyLink.reply([Data("not json".utf8)], for: NearbyLink.Request()) == nil)
    }

    /// A Mac on screen is asked every second for the readings after the newest it sent. Each goes
    /// into the copy once; an app from before sends only its latest.
    @Test func liveReadingsGoIntoTheCopy() throws {
        let recent = (0..<5).map { i -> Sample in
            var s = Sample()
            s.cpu = Float(10 * i)
            s.time = t0 + Double(i)
            return s
        }
        #expect(NearbyLinkTests.times(OtherMacs.readings(recent, after: t0 + 1)) == [t0 + 2, t0 + 3, t0 + 4])
        #expect(OtherMacs.readings(recent, after: t0 + 4).isEmpty)

        let dir = TempDir()
        let copy = try #require(HistoryStore(copy: HistoryStore(directory: dir.url).fileData()))
        let cap = HistoryStore.tiers[0].capacity // 1 s buckets
        func cpu(_ t: Double, now: Double) -> Float { copy.value(tier: 0, series: .cpu, index: cap - 1 - Int(now - t), now: now) }

        var answer = info()
        answer.recent = OtherMacs.readings(recent, after: t0 + 1)
        var until = OtherMacs.add(answer, to: copy, after: t0 + 1)
        #expect(until == t0 + 4)
        #expect([cpu(t0 + 2, now: t0 + 4), cpu(t0 + 3, now: t0 + 4), cpu(t0 + 4, now: t0 + 4)] == [20, 30, 40])
        #expect(cpu(t0 + 1, now: t0 + 4).isNaN) // already in the copy before: not sent again
        // The same answer again (no new reading meanwhile) adds nothing: the average stays.
        until = OtherMacs.add(answer, to: copy, after: until)
        #expect(until == t0 + 4 && cpu(t0 + 4, now: t0 + 4) == 40)

        // An app from before: its latest reading, at the time of the answer.
        var old = info()
        old.published = t0 + 6
        #expect(OtherMacs.add(old, to: copy, after: until) == t0 + 6)
        #expect(cpu(t0 + 6, now: t0 + 6) == 42)
    }

    private static func times(_ r: [ShareFolder.Reading]) -> [Double] { r.map(\.time) }

    /// An app from before asks without `since`, and reads an answer with readings in it.
    @Test func liveIsReadByAppsFromBefore() throws {
        let before = try ShareFolder.decoder.decode(NearbyLink.Request.self, from: Data(#"{"format":1,"history":true,"processes":false,"processHistory":false}"#.utf8))
        #expect(before == NearbyLink.Request(history: true) && before.since == nil)
        let now = NearbyLink.Request(since: t0)
        #expect(try ShareFolder.decoder.decode(NearbyLink.Request.self, from: ShareFolder.encoder.encode(now)) == now)

        struct InfoBefore: Decodable { var id: String; var published: Double; var latest: [String: Float] }
        var i = info()
        i.latestTime = t0 - 1
        i.recent = [ShareFolder.Reading(time: t0 - 1, values: i.latest)]
        let read = try ShareFolder.decoder.decode(InfoBefore.self, from: ShareFolder.encoder.encode(i))
        #expect(read.id == "mini" && read.latest == i.latest)
    }

    /// The key travels in info.json; a copy from an older app has none, and an older app reads
    /// a newer copy (it ignores the key).
    @Test func networkKeyInTheCopy() throws {
        let dir = TempDir()
        let mini = ShareFolder(root: dir.url, me: "mini"), book = ShareFolder(root: dir.url, me: "book")
        let key = Data(repeating: 9, count: 32).base64EncodedString()
        try mini.publish(info(key: key), history: Data())
        #expect(book.scan(known: [:])["mini"]?.info?.networkKey == key)

        var old = try JSONSerialization.jsonObject(with: ShareFolder.encoder.encode(info(key: key))) as! [String: Any]
        old["networkKey"] = nil
        let decoded = try ShareFolder.decoder.decode(ShareFolder.Info.self, from: JSONSerialization.data(withJSONObject: old))
        #expect(decoded.networkKey == nil)

        let json = try JSONSerialization.jsonObject(with: ShareFolder.encoder.encode(info(key: key))) as! [String: Any]
        #expect(json["networkKey"] as? String == key)

        // Where to reach it over Tailscale goes along too.
        var withHosts = info(key: key)
        withHosts.networkPort = 49_152
        withHosts.networkHosts = ["100.84.1.2", "fd7a:115c:a1e0::1"]
        try mini.publish(withHosts, history: Data())
        let read = try #require(book.scan(known: [:])["mini"]?.info)
        #expect(read.networkPort == 49_152 && read.networkHosts == ["100.84.1.2", "fd7a:115c:a1e0::1"])
    }

    // MARK: - Addresses

    @Test func tailscaleAddresses() {
        #expect(Tailscale.isTailscale("100.64.0.0") && Tailscale.isTailscale("100.84.207.75") && Tailscale.isTailscale("100.127.255.255"))
        #expect(!Tailscale.isTailscale("100.63.255.255") && !Tailscale.isTailscale("100.128.0.1") && !Tailscale.isTailscale("10.0.0.1"))
        #expect(Tailscale.isTailscale("fd7a:115c:a1e0::1") && Tailscale.isTailscale("fd7a:115c:a1e0:ab12:4843:cd96:6258:b240"))
        #expect(!Tailscale.isTailscale("fd7a:115c:a1e1::1") && !Tailscale.isTailscale("fe80::1"))
        // Published addresses only: not names, which could lead anywhere.
        #expect(!Tailscale.isTailscale("mac-mini.tail1234.ts.net") && !Tailscale.isTailscale(""))
        #expect(LocalAddresses.string([100, 84, 207, 75]) == "100.84.207.75")
        #expect(LocalAddresses.string([0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] + [UInt8](repeating: 0, count: 9) + [1]) == "fd7a:115c:a1e0::1")
        #expect(LocalAddresses.string([1, 2, 3]) == nil)
    }

    private func v4(_ s: String) -> [UInt8] { Array(IPv4Address(s)!.rawValue) }
    private func v6(_ s: String) -> [UInt8] { Array(IPv6Address(s)!.rawValue) }
    private func iface(_ name: String, _ address: String, _ mask: String) -> LocalAddresses.Interface {
        address.contains(":") ? .init(name: name, address: v6(address), mask: v6(mask)) : .init(name: name, address: v4(address), mask: v4(mask))
    }

    /// As acceptLocalOnly would (this Mac's own networks), and Tailscale's while on Tailscale.
    @Test func connectionsAreTakenFromYourNetworks() {
        let lan = [iface("lo0", "127.0.0.1", "255.0.0.0"), iface("en0", "192.168.1.10", "255.255.255.0"),
                   iface("en0", "2001:db8:1:2::10", "ffff:ffff:ffff:ffff::"), iface("en0", "fe80::1", "ffff:ffff:ffff:ffff::")]
        let accepts = { (a: [UInt8], i: [LocalAddresses.Interface]) in LocalAddresses.accepts(a, interfaces: i) }
        #expect(accepts(v4("192.168.1.20"), lan) && accepts(v4("127.0.0.1"), lan) && accepts(v4("169.254.3.4"), lan))
        #expect(!accepts(v4("192.168.2.20"), lan) && !accepts(v4("8.8.8.8"), lan) && !accepts(v4("10.0.0.1"), lan))
        // A Mac on the same network may come with its global IPv6 address, or as IPv4 in IPv6.
        #expect(accepts(v6("2001:db8:1:2::99"), lan) && accepts(v6("::ffff:192.168.1.20"), lan))
        #expect(accepts(v6("::1"), lan) && accepts(v6("fe80::abcd"), lan))
        #expect(!accepts(v6("2001:db8:1:3::99"), lan) && !accepts(v6("2a00:1450::1"), lan) && !accepts(v6("::ffff:8.8.8.8"), lan))

        // Tailscale: only while this Mac has a Tailscale address of its own, on Tailscale's kind of interface.
        #expect(!accepts(v4("100.100.1.1"), lan) && !accepts(v6("fd7a:115c:a1e0::2"), lan))
        let tailnet = lan + [iface("utun4", "100.84.207.75", "255.255.255.255"), iface("utun4", "fd7a:115c:a1e0::1", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff")]
        #expect(accepts(v4("100.100.1.1"), tailnet) && accepts(v6("fd7a:115c:a1e0::2"), tailnet))
        #expect(!accepts(v4("100.100.1.1"), lan + [iface("en5", "100.84.207.75", "255.192.0.0")])) // a carrier's 100.64/10, not Tailscale
        // A point-to-point interface (one address) doesn't make its neighbours local.
        #expect(!accepts(v4("10.8.0.2"), lan + [iface("utun5", "10.8.0.1", "255.255.255.255")]))
        #expect(!accepts([1, 2], lan))
    }

    // MARK: - A real connection

    private struct Pair {
        let server: NearbyLink
        let client: NearbyLink
        let endpoint: NWEndpoint
    }

    /// A Mac listening on loopback with `key`, answering with `reply`, and one to ask it.
    private func pair(key: Data, reply: @escaping (NearbyLink.Request) -> NearbyLink.Reply?) async -> Pair {
        let queue = DispatchQueue(label: "NearbyLinkTests")
        let server = NearbyLink(me: "mini", key: key, callbackQueue: queue)
        server.handle = { r, done in done(reply(r)) }
        let port: NWEndpoint.Port = await withCheckedContinuation { c in
            queue.async {
                server.onListening = { port in
                    server.onListening = nil
                    c.resume(returning: port)
                }
                server.start(advertise: false, browse: false)
            }
        }
        let client = NearbyLink(me: "book", key: Data(repeating: 1, count: 32), callbackQueue: queue)
        return Pair(server: server, client: client, endpoint: .hostPort(host: "127.0.0.1", port: port))
    }

    private func fetch(_ p: Pair, key: Data, _ r: NearbyLink.Request) async -> NearbyLink.Reply? {
        await withCheckedContinuation { c in
            p.client.fetch(endpoint: p.endpoint, id: "mini", key: key, request: r, timeout: 10) { c.resume(returning: $0) }
        }
    }

    @Test func askAndAnswerOverTLS() async throws {
        let key = Data((0..<32).map { UInt8($0) })
        // Bigger than one read, so the replies come in many pieces.
        let history = Data((0..<300_000).map { UInt8($0 % 253) }), process = Data((0..<2_000_000).map { UInt8($0 % 241) })
        let p = await pair(key: key) { r in
            NearbyLink.Reply(info: self.info(), history: r.history ? history : nil, processHistory: r.processHistory ? process : nil)
        }
        defer { p.server.stop() }

        let charts = try #require(await fetch(p, key: key, NearbyLink.Request(history: true, processes: true)))
        #expect(charts.info.id == "mini" && charts.info.name == "Mac mini")
        #expect(charts.history == history && charts.processHistory == nil)

        let both = try #require(await fetch(p, key: key, NearbyLink.Request(history: true, processHistory: true)))
        #expect(both.history == history && both.processHistory == process)
    }

    @Test func anotherKeyGetsNothing() async {
        let key = Data(repeating: 3, count: 32)
        var asked = false
        let p = await pair(key: key) { _ in
            asked = true
            return NearbyLink.Reply(info: self.info())
        }
        defer { p.server.stop() }
        #expect(await fetch(p, key: Data(repeating: 4, count: 32), NearbyLink.Request(history: true)) == nil)
        #expect(!asked) // the request never got through
        // The right key still works afterwards.
        #expect(await fetch(p, key: key, NearbyLink.Request()) != nil)
    }

    /// Where Bonjour found a Mac may be stale: the next address (its Tailscale one) is tried.
    @Test func nextAddressIsTried() async throws {
        let key = Data(repeating: 6, count: 32)
        let p = await pair(key: key) { _ in NearbyLink.Reply(info: self.info()) }
        defer { p.server.stop() }
        let nothing = NWEndpoint.hostPort(host: "127.0.0.1", port: 1) // refused
        let reply: NearbyLink.Reply? = await withCheckedContinuation { c in
            p.client.fetch(endpoints: [nothing, p.endpoint], id: "mini", key: key, request: NearbyLink.Request(), timeout: 10) {
                c.resume(returning: $0)
            }
        }
        #expect(try #require(reply).via == p.endpoint)
        let none: NearbyLink.Reply? = await withCheckedContinuation { c in
            p.client.fetch(endpoints: [], id: "mini", key: key, request: NearbyLink.Request()) { c.resume(returning: $0) }
        }
        #expect(none == nil)
    }

    private func listen(_ link: NearbyLink, on port: NWEndpoint.Port?, queue: DispatchQueue) async -> NWEndpoint.Port {
        await withCheckedContinuation { c in
            queue.async {
                link.onListening = { port in
                    link.onListening = nil
                    c.resume(returning: port)
                }
                link.start(port: port, advertise: false, browse: false)
            }
        }
    }

    /// The port asked for (the one of the last launch), so Macs over Tailscale still find it; and
    /// another one when it stays taken.
    @Test func keepsThePortWhenItCan() async throws {
        let key = Data(repeating: 8, count: 32)
        let queue = DispatchQueue(label: "NearbyLinkTests.port")
        let first = NearbyLink(me: "mini", key: key, callbackQueue: queue)
        let port = await listen(first, on: nil, queue: queue)
        queue.sync { first.stop() }

        let again = NearbyLink(me: "mini", key: key, callbackQueue: queue)
        again.handle = { _, done in done(NearbyLink.Reply(info: self.info())) }
        #expect(await listen(again, on: port, queue: queue) == port)
        defer { queue.sync { again.stop() } }

        // Taken by something else, not our own listener: after its tries, any port.
        let blocker = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(blocker) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(blocker, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        #expect(bound == 0 && Darwin.listen(blocker, 1) == 0)
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(blocker, $0, &len) } }
        let taken = try #require(NWEndpoint.Port(rawValue: UInt16(bigEndian: addr.sin_port)))
        let other = NearbyLink(me: "book", key: key, callbackQueue: queue)
        other.portRetries = 2
        other.portRetryDelay = 0.1
        let got = await listen(other, on: taken, queue: queue)
        queue.sync { other.stop() }
        #expect(got != taken)
    }

    @Test func noAnswerIsNil() async {
        let key = Data(repeating: 5, count: 32)
        let p = await pair(key: key) { _ in nil }
        defer { p.server.stop() }
        #expect(await fetch(p, key: key, NearbyLink.Request(history: true)) == nil)
    }
}
