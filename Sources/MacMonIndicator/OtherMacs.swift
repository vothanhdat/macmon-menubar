import AppKit
import CryptoKit
import IOKit
import Network
import SystemConfiguration

/// This Mac, as your other Macs see it (see OtherMacs).
enum ThisMac {
    /// Stays the same and differs on every Mac: a hash of the hardware UUID, so a Mac set up from
    /// another one's backup (with its settings) still gets an ID of its own. MACMON_DEBUG_MAC_ID:
    /// for testing two copies of the app on one Mac.
    static let id: String = {
        if let v = ProcessInfo.processInfo.environment["MACMON_DEBUG_MAC_ID"], !v.isEmpty { return v }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let uuid = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String ?? TerminalServer.hostName
        return SHA256.hash(data: Data("MacMonIndicator:\(uuid)".utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }()

    /// The name in System Settings → General → Sharing, e.g. "Dat's Mac mini".
    static var name: String {
        if let v = ProcessInfo.processInfo.environment["MACMON_DEBUG_MAC_NAME"], !v.isEmpty { return v }
        return (SCDynamicStoreCopyComputerName(nil, nil) as String?).flatMap { $0.isEmpty ? nil : $0 } ?? TerminalServer.hostName
    }

    /// "Mac16,10".
    static let model: String = {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 0 else { return "" }
        var buf = [CChar](repeating: 0, count: size)
        return sysctlbyname("hw.model", &buf, &size, nil, 0) == 0 ? String(cString: buf) : ""
    }()
}

/// The shared folder in iCloud Drive and what's in it. Each Mac writes only inside its own folder,
/// so iCloud never has two versions of one file to choose between:
///
///     iCloud Drive/MacMon Indicator/<mac id>/
///         info.json       name, when it was published, the latest reading, top processes,
///                         and the requests it answers
///         history.bin     a copy of that Mac's history.bin (HistoryStore)
///         process-history.sqlite.lzfse
///                         a copy of its process history (ProcessTracker.makeCopy), compressed;
///                         only while process history is on there
///         requests.json   that Mac asking others to publish now, one token per Mac it asks
///
/// Files are written to a temporary file and renamed, so a reader never sees half of one.
/// Plain file reads and writes and decisions, no state: any queue, and the tests.
struct ShareFolder {
    let root: URL
    /// This Mac's ID (ThisMac.id).
    let me: String

    struct Info: Codable {
        var format = 1
        var id: String
        var name: String
        var model: String?
        var app: String?
        /// Seconds since 1970, by the publishing Mac's clock.
        var published: Double
        var hasBattery: Bool
        /// Sample.values
        var latest: [String: Float]
        /// The top processes (by each column), from a scan at `processesTime`.
        var processes: ProcSnapshot?
        var processesTime: Double?
        /// Requester's ID → the token of its newest request that this publish answers.
        var answered: [String: String]
        /// When the process history copy in the folder was made; nil: there is none (process
        /// history is off there, or the app is from before it was shared).
        var processHistory: Double? = nil
        /// The key for connecting to this Mac on the local network (NearbyLink), base64 of 32
        /// random bytes; nil: it doesn't share there (turned off, or an app from before).
        var networkKey: String? = nil
        /// Where to reach this Mac when Bonjour can't find it, as over Tailscale (see NearbyLink):
        /// the port it listens on and its Tailscale addresses. nil: none.
        var networkPort: Int? = nil
        var networkHosts: [String]? = nil
        /// When `latest` was read, by this Mac's clock; nil: an app from before.
        var latestTime: Double? = nil
        /// Only in an answer to a Mac watching this one (NearbyLink.Request.since): the readings
        /// after the time it asked for, oldest first. Never in iCloud Drive.
        var recent: [Reading]? = nil
    }

    /// One reading (Sample.values) and when it was taken.
    struct Reading: Codable, Equatable {
        var time: Double
        var values: [String: Float]
    }

    struct Request: Codable, Equatable {
        var token: String
        var time: Double
    }

    struct Requests: Codable, Equatable {
        var format = 1
        /// ID of the Mac asked → the request.
        var asks: [String: Request] = [:]
    }

    /// What another Mac's folder holds. A scan reads a file again only when its date changed.
    struct Entry {
        var info: Info?
        var infoDate: Date?
        var requests: Requests?
        var requestsDate: Date?
        var historyDate: Date?
        var processDate: Date?
    }

    /// What a publish does with the process history copy (1–4 MB, so not sent every time).
    enum ProcessCopy {
        case keep
        case remove
        case write(Data)
    }

    static let infoFile = "info.json", historyFile = "history.bin", requestsFile = "requests.json",
               processFile = "process-history.sqlite.lzfse"

    func folder(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    // MARK: Writing (only in this Mac's folder)

    /// The histories first: a Mac that finds the new info.json mostly finds the new copies with it.
    func publish(_ info: Info, history: Data, processHistory: ProcessCopy = .keep) throws {
        let dir = folder(me)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try history.write(to: dir.appendingPathComponent(Self.historyFile), options: .atomic)
        switch processHistory {
        case .keep: break
        case .remove: try? FileManager.default.removeItem(at: dir.appendingPathComponent(Self.processFile))
        case .write(let data): try data.write(to: dir.appendingPathComponent(Self.processFile), options: .atomic)
        }
        try Self.encoder.encode(info).write(to: dir.appendingPathComponent(Self.infoFile), options: .atomic)
    }

    func writeRequests(_ r: Requests) throws {
        let dir = folder(me)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Self.encoder.encode(r).write(to: dir.appendingPathComponent(Self.requestsFile), options: .atomic)
    }

    func readOwnRequests() -> Requests? {
        (try? Data(contentsOf: folder(me).appendingPathComponent(Self.requestsFile))).flatMap { try? Self.decoder.decode(Requests.self, from: $0) }
    }

    /// Removes a Mac's folder: this one's when sharing is turned off, another's when you forget it.
    func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder(id))
    }

    // MARK: Reading

    /// The other Macs' folders. `known` is the last scan's result: files whose date didn't change
    /// aren't read again.
    func scan(known: [String: Entry]) -> [String: Entry] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey],
                                                      options: [.skipsHiddenFiles]) else { return [:] }
        var out: [String: Entry] = [:]
        for dir in items where (try? dir.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            let id = dir.lastPathComponent
            guard id != me else { continue }
            var e = known[id] ?? Entry()
            let infoDate = Self.date(dir, Self.infoFile)
            if infoDate != e.infoDate {
                e.infoDate = infoDate
                e.info = (try? Data(contentsOf: dir.appendingPathComponent(Self.infoFile))).flatMap { try? Self.decoder.decode(Info.self, from: $0) }
            }
            let requestsDate = Self.date(dir, Self.requestsFile)
            if requestsDate != e.requestsDate {
                e.requestsDate = requestsDate
                e.requests = (try? Data(contentsOf: dir.appendingPathComponent(Self.requestsFile))).flatMap { try? Self.decoder.decode(Requests.self, from: $0) }
            }
            let historyDate = Self.date(dir, Self.historyFile)
            if historyDate != e.historyDate {
                e.historyDate = historyDate
                // Brings a new copy down now (reading part of a file iCloud hasn't downloaded yet
                // downloads all of it), so showing that Mac doesn't wait for it.
                if let h = try? FileHandle(forReadingFrom: dir.appendingPathComponent(Self.historyFile)) {
                    _ = try? h.read(upToCount: 1)
                    try? h.close()
                }
            }
            // Process history is only read when Process History shows that Mac: no download now.
            e.processDate = Self.date(dir, Self.processFile)
            out[id] = e
        }
        return out
    }

    /// The date of one file, nil when there is none. On older macOS, iCloud Drive leaves a
    /// ".name.icloud" stand-in for a file it hasn't downloaded: that asks for the download (a
    /// later scan finds the file).
    private static func date(_ dir: URL, _ name: String) -> Date? {
        let url = dir.appendingPathComponent(name)
        if let d = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date { return d }
        if FileManager.default.fileExists(atPath: dir.appendingPathComponent(".\(name).icloud").path) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        }
        return nil
    }

    func loadHistory(_ id: String) -> HistoryStore? {
        (try? Data(contentsOf: folder(id).appendingPathComponent(Self.historyFile))).flatMap(HistoryStore.init(copy:))
    }

    /// Another Mac's process history, from its copy; nil when it has none or it can't be read.
    /// Waits for iCloud to download it.
    func loadProcessHistory(_ id: String) -> ProcessTracker? {
        (try? Data(contentsOf: folder(id).appendingPathComponent(Self.processFile))).flatMap(Self.processTracker(packed:))
    }

    /// A process history copy as it is sent (compressed), read; nil when it can't be.
    static func processTracker(packed: Data) -> ProcessTracker? {
        guard let data = try? (packed as NSData).decompressed(using: .lzfse) as Data,
              let store = ProcessHistoryStore(copy: data) else { return nil }
        return ProcessTracker(copy: store)
    }

    // MARK: Decisions

    /// Another Mac's copy is older than this: looking at it asks for the latest.
    static let staleAfter: TimeInterval = 300
    /// An unanswered request this old shows as "no reply"; one older than `requestLifetime` is dropped.
    static let replyWait: TimeInterval = 300
    static let requestLifetime: TimeInterval = 3600

    /// Whether looking at a Mac now should ask it for the latest: its copy (with `processHistory`,
    /// its process history's) is older than `staleAfter` (or missing), and this Mac hasn't asked
    /// in the last `staleAfter`.
    static func shouldAsk(info: Info?, asked: Request?, now: Double, processHistory: Bool = false) -> Bool {
        if let t = processHistory ? info?.processHistory : info?.published, now - t < staleAfter { return false }
        if let asked, now - asked.time < staleAfter { return false }
        return true
    }

    /// Requests for this Mac that it hasn't answered yet: requester's ID → token. Requests older
    /// than `requestLifetime` (by the requester's clock) are ignored: that Mac stopped waiting.
    func newRequests(_ entries: [String: Entry], answered: [String: String], now: Double) -> [String: String] {
        var out: [String: String] = [:]
        for (id, e) in entries {
            guard let r = e.requests?.asks[me], answered[id] != r.token, now - r.time < Self.requestLifetime else { continue }
            out[id] = r.token
        }
        return out
    }

    enum Status: Equatable {
        case updated      // its copy is all there is
        case asking       // asked for the latest, waiting
        case noReply      // asked, no answer for `replyWait` (asleep, off or offline)
    }

    func status(_ info: Info, asked: Request?, now: Double) -> Status {
        guard let asked, info.answered[me] != asked.token, now - asked.time < Self.requestLifetime else { return .updated }
        return now - asked.time < Self.replyWait ? .asking : .noReply
    }

    /// What the menu says about a copy, after its time: how old it is, or that the latest is on its way.
    static func text(_ status: Status, published: Double, now: Double) -> String {
        let age = ago(now - published)
        switch status {
        case .updated: return age
        case .asking: return "updating…"
        case .noReply: return "no reply · \(age)"
        }
    }

    static func ago(_ seconds: Double) -> String {
        let s = max(0, seconds)
        if s < 60 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        if s < 86400 { return "\(Int(s / 3600)) h ago" }
        let days = Int(s / 86400)
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    /// Only the processes a viewer can show: the top 20 by each column.
    static func trim(_ snap: ProcSnapshot, perColumn: Int = 20) -> ProcSnapshot {
        var keep = Set<pid_t>()
        for s in ProcessListView.sortOrder {
            for r in snap.rows.sorted(by: { ProcessListView.key($0, s) > ProcessListView.key($1, s) }).prefix(perColumn) { keep.insert(r.pid) }
        }
        var t = snap
        t.rows = snap.rows.filter { keep.contains($0.pid) }
        return t
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.nonConformingFloatDecodingStrategy = .convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
        return d
    }()
}

/// Shares this Mac's history with your other Macs that run MacMon Indicator, through a folder in
/// iCloud Drive (see ShareFolder), and shows theirs. Not live: each Mac publishes every hour,
/// before it sleeps or quits, and when another Mac asks, which it does when you look at that Mac
/// and its copy is older than 5 minutes. Off by default (Settings).
///
/// Process history goes with every publish except the hourly ones, which send it at most every
/// `processInterval`: it is bigger, and Process History asks for the latest when it shows a Mac.
///
/// With `useNetwork`, also over the local network (NearbyLink): a Mac found there is asked
/// directly when you look at it, and answers in seconds; its copies stay in memory here, not in
/// iCloud Drive. A Mac that doesn't answer is asked through iCloud Drive instead. The key for
/// connecting to a Mac comes with its copy in iCloud Drive (Info.networkKey), so only Macs that
/// share through iCloud Drive find each other. So do its port and Tailscale addresses, for Macs on
/// the same tailnet that Bonjour can't find. While a Mac found there is on screen (`watching`), it
/// is asked every second for its new readings, and reads every second itself meanwhile.
///
/// Main thread only; files are read and written on a queue of its own. A change in the folder
/// (FSEvents) starts a scan, and so does a check every 5 minutes, in case an event is missed.
final class OtherMacs {
    static let publishInterval: TimeInterval = 3600
    /// The shortest time between two publishes for requests (or before sleep).
    static let minGap: TimeInterval = 120
    /// The hourly publish sends process history when the last copy is this old.
    static let processInterval: TimeInterval = 6 * 3600
    /// A copy from the local network this new is all there is: looking at the Mac again doesn't ask.
    static let nearbyFresh: TimeInterval = 10
    /// A process history copy from the local network is held this long, for Process History to read.
    static let nearbyKeep: TimeInterval = 60
    /// A Mac on screen (`watching`) is asked for its new readings this often...
    static let liveInterval: TimeInterval = 1
    /// ...and given this long to answer; one that doesn't is left alone for `liveRetry`.
    static let liveTimeout: TimeInterval = 5
    static let liveRetry: TimeInterval = 10
    /// A Mac on screen whose last answer is older than this (the window was hidden) is asked for a
    /// whole copy instead: it keeps only this much of its readings for Macs watching it.
    static let liveGap: TimeInterval = 30
    /// A Mac watched from another one reads every second until this long after its last ask.
    static let watchedFor: TimeInterval = 5

    /// "iCloud Drive/MacMon Indicator", or nil while iCloud Drive is off. MACMON_INDICATOR_SHARE_DIR:
    /// another folder, for testing (two copies of the app with their own MACMON_INDICATOR_HISTORY_DIR
    /// and MACMON_DEBUG_MAC_ID act as two Macs).
    static var folder: URL? {
        if let v = ProcessInfo.processInfo.environment["MACMON_INDICATOR_SHARE_DIR"], !v.isEmpty {
            return URL(fileURLWithPath: v, isDirectory: true)
        }
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.ubiquityIdentityToken != nil, FileManager.default.fileExists(atPath: drive.path) else { return nil }
        return drive.appendingPathComponent("MacMon Indicator", isDirectory: true)
    }

    struct Mac {
        let id: String
        let info: ShareFolder.Info
    }

    /// What to publish. `history` is HistoryStore.fileData(); `processes` nil: none scanned now
    /// (the last published ones are kept).
    struct Snapshot {
        var history: Data
        var latest: Sample?
        var hasBattery: Bool
        var processes: ProcSnapshot?
        var processHistory: ShareFolder.ProcessCopy = .keep
        /// The last readings, oldest first, for Macs watching this one (see `serve`).
        var recent: [Sample] = []
    }

    /// The other Macs that shared, by name.
    private(set) var macs: [Mac] = []
    /// Main queue: the Macs, their copies or what to show about them changed.
    var onChange: (() -> Void)?
    /// Main queue: gathers what to publish and calls `done` once, on the main queue. `quick`:
    /// right away, without a process scan (before sleep or quit). `processHistory`: with a copy
    /// of process history (or `.remove` while it's off); without, `.keep`.
    var snapshot: ((_ quick: Bool, _ processHistory: Bool, _ done: @escaping (Snapshot) -> Void) -> Void)?
    /// Main queue: a copy of process history for a Mac on the local network, without waiting on
    /// the main queue (`.remove`: process history is off; `.keep`: it couldn't be made). Calls
    /// `done` once, on the main queue.
    var makeProcessCopy: ((_ done: @escaping (ShareFolder.ProcessCopy) -> Void) -> Void)?
    /// The Macs whose charts are on screen. Set by the app; those found on the local network are
    /// asked for their new readings every second (see `liveTick`).
    var watching = Set<String>() { didSet { if watching != oldValue { updateLive() } } }
    /// Main queue: new readings came from a Mac in `watching`; its copy (`history`) has them.
    var onLive: ((String) -> Void)?
    /// Main queue: another Mac started (true) or stopped showing this Mac's charts live. Meanwhile
    /// this Mac should read every second, as for someone looking at it here.
    var onWatched: ((Bool) -> Void)?
    /// Also over the local network (Settings; see NearbyLink). Set by the app.
    var useNetwork = false {
        didSet {
            guard useNetwork != oldValue else { return }
            updateLink()
            scan() // publishes this Mac's key, or that it has none now (see `scanned`)
        }
    }

    private let files: ShareFolder
    private let queue = DispatchQueue(label: "MacMonIndicator.otherMacs", qos: .utility)
    private var running = false
    private var entries: [String: ShareFolder.Entry] = [:]
    /// This Mac's own requests (its requests.json).
    private var asks = ShareFolder.Requests()
    /// Requests answered (and to answer with the next publish): requester's ID → token.
    private var answered: [String: String]
    private var lastPublish: Double
    private var lastProcesses: (snap: ProcSnapshot, time: Double)?
    /// The last publish with process history (a copy, or none while it's off), and when the copy
    /// in this Mac's folder was made (0: none).
    private var lastFull: Double
    private var processCopy: Double
    /// The next publish sends process history (an answer, or due).
    private var wantProcessHistory = false
    private var publishing = false
    private var publishWork: DispatchWorkItem?
    private var scanning = false, scanAgain = false, scannedOnce = false
    /// The hourly publish waits until then after start (see `start`).
    private var firstPublish: Double = 0
    private static let startDelay: TimeInterval = 15
    private var timer: Timer?
    private var stream: FSEventStreamRef?
    /// Copies of other Macs' history being shown, with the date of the file they came from.
    private var histories: [String: (date: Date?, store: HistoryStore)] = [:]

    /// The local network, while `useNetwork` is on.
    private var link: NearbyLink?
    /// Copies from the local network: charts (the info with its history), kept while shown; and
    /// process history, held for `nearbyKeep`. `time`: when it came, by this Mac's clock.
    private struct NearbyCopy {
        var info: ShareFolder.Info
        var history: HistoryStore
        var time: Double
        /// The newest reading in `history`, by that Mac's clock.
        var until: Double
    }
    private struct NearbyProcess {
        /// When that Mac made it; nil: it has none (process history is off there).
        var made: Double?
        /// When that Mac answered, by its clock.
        var asOf: Double
        var data: Data?
        var time: Double
    }
    private var nearby: [String: NearbyCopy] = [:]
    private var nearbyProcess: [String: NearbyProcess] = [:]
    /// Asking over the local network: charts, and process history (with what waits for it).
    private var chartFetches = Set<String>()
    private var processFetches: [String: [(Bool) -> Void]] = [:]
    /// The Macs whose last answer came over Tailscale.
    private var overTailscale = Set<String>()
    /// Asking the Macs on screen for their new readings (see `watching`); when a Mac that didn't
    /// answer is asked again.
    private var liveTimer: Timer?
    private var liveFetches = Set<String>()
    private var liveAgain: [String: Double] = [:]
    /// Another Mac shows this one's charts live (see `onWatched`), until `watchedEnd` runs.
    private var watchedByOther = false
    private var watchedEnd: DispatchWorkItem?

    // With the ID in the name, two copies of the app testing as two Macs keep theirs apart.
    private static let publishedKey = "otherMacsPublished-\(ThisMac.id)", answeredKey = "otherMacsAnswered-\(ThisMac.id)",
                       fullKey = "otherMacsPublishedProcesses-\(ThisMac.id)", processCopyKey = "otherMacsProcessCopy-\(ThisMac.id)",
                       networkKeyKey = "otherMacsNetworkKey-\(ThisMac.id)", publishedNetworkKey = "otherMacsPublishedNetwork-\(ThisMac.id)",
                       networkPortKey = "otherMacsNetworkPort-\(ThisMac.id)", tailscaleKey = "otherMacsTailscale-\(ThisMac.id)"

    /// This Mac's key for the local network (base64 of 32 random bytes; see NearbyLink): made when
    /// first needed, kept until sharing is turned off.
    private static func networkKey() -> String {
        let d = UserDefaults.standard
        if let k = d.string(forKey: networkKeyKey), Data(base64Encoded: k)?.count == 32 { return k }
        let k = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
        d.set(k, forKey: networkKeyKey)
        return k
    }

    init(folder: URL) {
        files = ShareFolder(root: folder, me: ThisMac.id)
        let d = UserDefaults.standard
        lastPublish = d.double(forKey: Self.publishedKey)
        answered = d.dictionary(forKey: Self.answeredKey) as? [String: String] ?? [:]
        lastFull = d.double(forKey: Self.fullKey)
        processCopy = d.double(forKey: Self.processCopyKey)
    }

    deinit { stop(removeMine: false) } // the FSEvents stream points at this object

    func start() {
        guard !running else { return }
        running = true
        try? FileManager.default.createDirectory(at: files.root, withIntermediateDirectories: true)
        queue.async { [weak self, files] in
            let own = files.readOwnRequests()
            // Requests made since start (written after this read) are newer.
            DispatchQueue.main.async { if let own { self?.asks.asks.merge(own.asks) { mine, _ in mine } } }
        }
        watch()
        let t = Timer(timeInterval: 300, repeats: true) { [weak self] _ in self?.check() }
        t.tolerance = 60
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // The other Macs show right away; this one's copy waits for the first readings (up to 10 s
        // apart while the displays sleep, as after a quiet restart).
        firstPublish = Date().timeIntervalSince1970 + Self.startDelay
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.startDelay + 1) { [weak self] in self?.check() }
        updateLink()
        check()
    }

    /// Stops sharing; `removeMine`: also removes this Mac's copy, so your other Macs stop showing it.
    func stop(removeMine: Bool) {
        guard running else { return }
        running = false
        timer?.invalidate()
        timer = nil
        publishWork?.cancel()
        if let s = stream {
            FSEventStreamStop(s)
            FSEventStreamInvalidate(s)
            FSEventStreamRelease(s)
            stream = nil
        }
        updateLink()
        if removeMine {
            // A new key next time: Macs that had this one can't connect any more.
            for k in [Self.publishedKey, Self.fullKey, Self.processCopyKey, Self.networkKeyKey, Self.publishedNetworkKey,
                      Self.tailscaleKey] {
                UserDefaults.standard.removeObject(forKey: k)
            }
            queue.async { [files] in files.remove(files.me) }
        }
    }

    /// Every 5 minutes, after wake and when the menu opens: look for changes FSEvents didn't
    /// report, then publish if an hour has passed (after the scan, which knows the requests to answer).
    func check() { scan() }

    // MARK: Publishing

    func publish() {
        guard running, !publishing, let snapshot else { return }
        publishing = true
        publishWork?.cancel()
        let full = wantProcessHistory
        snapshot(false, full) { [weak self] s in self?.write(s, full: full, wait: false) }
    }

    /// Before sleep or quit: right away, with process history, unless the last 2 minutes had such
    /// a publish. Waits for the files to be written; iCloud uploads them after wake if it has no
    /// time now.
    func publishNow() {
        guard running, !publishing, Date().timeIntervalSince1970 - lastFull >= Self.minGap, let snapshot else { return }
        publishing = true
        snapshot(true, true) { [weak self] s in self?.write(s, full: true, wait: true) }
    }

    private func write(_ s: Snapshot, full: Bool, wait: Bool) {
        publishing = false
        guard running else { return }
        let now = Date().timeIntervalSince1970
        if let p = s.processes { lastProcesses = (ShareFolder.trim(p), now) }
        if scannedOnce { answered = answered.filter { entries[$0.key] != nil } } // Macs that are gone
        // A copy that couldn't be made is asked for again with the next answer or after 6 hours.
        if full { wantProcessHistory = false }
        switch s.processHistory {
        case .keep: break
        case .remove: (lastFull, processCopy) = (now, 0)
        case .write: (lastFull, processCopy) = (now, now)
        }
        let info = makeInfo(s, now: now)
        lastPublish = now
        let d = UserDefaults.standard
        d.set(now, forKey: Self.publishedKey)
        d.set(Self.networkSignature(info.networkKey, info.networkPort, info.networkHosts), forKey: Self.publishedNetworkKey)
        d.set(answered, forKey: Self.answeredKey)
        d.set(lastFull, forKey: Self.fullKey)
        d.set(processCopy, forKey: Self.processCopyKey)
        let job = { [files] in
            do { try files.publish(info, history: s.history, processHistory: s.processHistory) } catch {
                log.error("sharing with other Macs: \(error.localizedDescription, privacy: .public)")
            }
        }
        if wait { queue.sync(execute: job) } else { queue.async(execute: job) }
        // A request that came while this publish (without process history) was on its way.
        if wantProcessHistory { publishSoon() }
    }

    /// What this Mac says about itself: in its copy in iCloud Drive, and to Macs on the local network.
    private func makeInfo(_ s: Snapshot, now: Double) -> ShareFolder.Info {
        var info = ShareFolder.Info(id: files.me, name: ThisMac.name, model: ThisMac.model, app: TerminalServer.appVersion,
                                    published: now, hasBattery: s.hasBattery, latest: s.latest?.values ?? [:],
                                    processes: lastProcesses?.snap, processesTime: lastProcesses?.time, answered: answered)
        info.latestTime = s.latest?.time
        info.processHistory = processCopy > 0 ? processCopy : nil
        if let link {
            info.networkKey = Self.networkKey()
            info.networkPort = link.port.map { Int($0.rawValue) }
            let hosts = tailscaleHosts()
            info.networkHosts = hosts.isEmpty ? nil : hosts
        }
        return info
    }

    /// What a copy says about connecting to this Mac, as one string, to tell when it changes.
    private static func networkSignature(_ key: String?, _ port: Int?, _ hosts: [String]?) -> String {
        guard let key else { return "" }
        return "\(key) \(port ?? 0) \((hosts ?? []).joined(separator: ","))"
    }

    /// The same for this Mac now; nil while it isn't listening yet (it soon is).
    private func networkSignature() -> String? {
        guard let link else { return "" }
        guard let port = link.port else { return nil }
        let hosts = tailscaleHosts()
        return Self.networkSignature(Self.networkKey(), Int(port.rawValue), hosts.isEmpty ? nil : hosts)
    }

    /// This Mac's Tailscale addresses; while Tailscale is off, the last ones seen (Tailscale gives
    /// a Mac the same ones again), so turning it off and on doesn't publish a copy each time.
    private func tailscaleHosts() -> [String] {
        let d = UserDefaults.standard
        let now = Tailscale.addresses()
        guard !now.isEmpty else { return d.stringArray(forKey: Self.tailscaleKey) ?? [] }
        if now != d.stringArray(forKey: Self.tailscaleKey) { d.set(now, forKey: Self.tailscaleKey) }
        return now
    }

    /// Answers requests from other Macs, with process history.
    private func answer(_ new: [String: String]) {
        guard !new.isEmpty else { return }
        answered.merge(new) { $1 }
        wantProcessHistory = true
        publishSoon()
    }

    /// Publishes now, or `minGap` after the last publish.
    private func publishSoon() {
        let wait = lastPublish + Self.minGap - Date().timeIntervalSince1970
        guard wait > 0 else { publish(); return }
        publishWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.publish() }
        publishWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: work)
    }

    // MARK: Reading

    func scan() {
        guard running else { return }
        guard !scanning else { scanAgain = true; return }
        scanning = true
        let known = entries
        queue.async { [weak self, files] in
            let found = files.scan(known: known)
            DispatchQueue.main.async { self?.scanned(found) }
        }
    }

    private func scanned(_ found: [String: ShareFolder.Entry]) {
        scanning = false
        guard running else { return }
        entries = found
        scannedOnce = true
        histories = histories.filter { found[$0.key] != nil }
        nearby = nearby.filter { found[$0.key] != nil }
        nearbyProcess = nearbyProcess.filter { found[$0.key] != nil }
        rebuildMacs()
        let now = Date().timeIntervalSince1970
        answer(files.newRequests(found, answered: answered, now: now))
        // Your other Macs learn how to connect to this Mac (its key, port and Tailscale addresses),
        // or that they can't now, from its copy.
        let signature = networkSignature()
        let networkChanged = signature != nil && signature != (UserDefaults.standard.string(forKey: Self.publishedNetworkKey) ?? "")
        // A no-op while answering's publish runs.
        if now - lastPublish >= Self.publishInterval || networkChanged, now >= firstPublish {
            if now - lastFull >= Self.processInterval { wantProcessHistory = true }
            publish()
        }
        onChange?()
        if scanAgain {
            scanAgain = false
            scan()
        }
    }

    /// The other Macs by name, each with its newest info (from the local network or iCloud Drive).
    private func rebuildMacs() {
        macs = entries.keys.compactMap { id in info(id).map { Mac(id: id, info: $0) } }.sorted { a, b in
            let c = a.info.name.localizedStandardCompare(b.info.name)
            return c == .orderedSame ? a.id < b.id : c == .orderedAscending
        }
    }

    /// A Mac's newest info: from the local network, or its copy in iCloud Drive.
    private func info(_ id: String) -> ShareFolder.Info? {
        let cloud = entries[id]?.info
        if let n = nearby[id], n.info.published >= (cloud?.published ?? 0) { return n.info }
        return cloud
    }

    /// Asks for the latest when you look at a Mac: over the local network when it's there (unless
    /// its copy from there is newer than `nearbyFresh`), else through iCloud Drive when its copy is
    /// old (see ShareFolder.shouldAsk). Its charts, or with `processHistory` its process history.
    func lookedAt(_ id: String, processHistory: Bool = false) {
        guard running else { return }
        if isNearby(id) {
            let t = processHistory ? nearbyProcess[id]?.time : nearby[id]?.time
            if let t, Date().timeIntervalSince1970 - t < Self.nearbyFresh { return }
            if processHistory { fetchProcessHistory(id) { _ in } } else { fetchCharts(id) }
            return
        }
        ask(id, processHistory: processHistory)
    }

    /// Asks a Mac for the latest through iCloud Drive, if its copy there is old.
    private func ask(_ id: String, processHistory: Bool) {
        let now = Date().timeIntervalSince1970
        guard ShareFolder.shouldAsk(info: entries[id]?.info, asked: asks.asks[id], now: now, processHistory: processHistory) else { return }
        asks.asks[id] = ShareFolder.Request(token: UUID().uuidString, time: now)
        asks.asks = asks.asks.filter { now - $0.value.time < ShareFolder.requestLifetime }
        let r = asks
        queue.async { [files] in try? files.writeRequests(r) }
        onChange?()
        // "No reply" shows once the wait is over.
        DispatchQueue.main.asyncAfter(deadline: .now() + ShareFolder.replyWait + 1) { [weak self] in self?.onChange?() }
    }

    /// How old a Mac's copy is, or that the latest is on its way. With `processHistory`, its
    /// process history's copy; "" when it has none and none was asked for.
    func status(_ id: String, processHistory: Bool = false) -> String {
        if processHistory ? processFetches[id] != nil : chartFetches.contains(id) { return "updating…" }
        let now = Date().timeIntervalSince1970
        let cloud = entries[id]?.info
        // A copy from the local network that is newer than the one in iCloud Drive.
        if processHistory, let p = nearbyProcess[id], (p.made ?? p.asOf) >= (cloud?.processHistory ?? 0) {
            return p.made.map { ShareFolder.ago(now - $0) } ?? ""
        }
        if !processHistory, let n = nearby[id], n.info.published >= (cloud?.published ?? 0) {
            return ShareFolder.ago(now - n.info.published)
        }
        guard let info = cloud else { return "" }
        let status = files.status(info, asked: asks.asks[id], now: now)
        guard let t = processHistory ? info.processHistory : info.published else { return status == .asking ? "updating…" : "" }
        return ShareFolder.text(status, published: t, now: now)
    }

    /// Changes when a Mac publishes again, or its history file arrives after its info.json.
    func version(_ id: String) -> String {
        "\(info(id)?.published ?? 0)/\(entries[id]?.historyDate?.timeIntervalSince1970 ?? 0)"
    }

    /// Changes when a Mac publishes process history again, or its file arrives after its info.json.
    func processVersion(_ id: String) -> String {
        let e = entries[id]
        return "\(e?.info?.processHistory ?? 0)/\(e?.processDate?.timeIntervalSince1970 ?? 0)/\(nearbyProcess[id]?.time ?? 0)"
    }

    /// Another Mac's process history, from its newest copy (nil: none), on the main queue: one
    /// just fetched over the local network, else a new one from there when the Mac is there, else
    /// its copy in iCloud Drive. Not kept here: Process History keeps the one it shows.
    func processHistory(_ id: String, _ done: @escaping (ProcessTracker?) -> Void) {
        if let p = nearbyProcess[id], Date().timeIntervalSince1970 - p.time < Self.nearbyKeep {
            read(p.data, done)
        } else if isNearby(id) {
            fetchProcessHistory(id) { [weak self] ok in
                guard let self else { done(nil); return }
                if ok, let p = self.nearbyProcess[id] { self.read(p.data, done) } else { self.loadProcessHistory(id, done) }
            }
        } else {
            loadProcessHistory(id, done)
        }
    }

    private func loadProcessHistory(_ id: String, _ done: @escaping (ProcessTracker?) -> Void) {
        queue.async { [files] in
            let t = files.loadProcessHistory(id)
            DispatchQueue.main.async { done(t) }
        }
    }

    /// Reads a process history copy from the local network (nil: that Mac has none).
    private func read(_ packed: Data?, _ done: @escaping (ProcessTracker?) -> Void) {
        guard let packed else { done(nil); return }
        queue.async {
            let t = ShareFolder.processTracker(packed: packed)
            DispatchQueue.main.async { done(t) }
        }
    }

    /// A copy of another Mac's history: the one from the local network when it is newer, else from
    /// its newest file. Main queue.
    func history(_ id: String, _ done: @escaping (HistoryStore?) -> Void) {
        if let n = nearby[id], n.info.published >= (entries[id]?.info?.published ?? 0) {
            done(n.history)
            return
        }
        let date = entries[id]?.historyDate
        if let c = histories[id], c.date == date { done(c.store); return }
        queue.async { [weak self, files] in
            let h = files.loadHistory(id)
            DispatchQueue.main.async {
                if let h { self?.histories[id] = (date, h) }
                done(h)
            }
        }
    }

    /// Frees the copies nothing shows (when the menu closes). A Mac's copy from the local network
    /// goes with its info: until it is fetched again, its copy in iCloud Drive is the newest.
    func keepHistories(_ ids: Set<String>) {
        histories = histories.filter { ids.contains($0.key) }
        let kept = nearby.filter { ids.contains($0.key) }
        if kept.count != nearby.count {
            nearby = kept
            rebuildMacs()
        }
    }

    /// Removes another Mac's copy from iCloud Drive. A Mac that still shares puts it back with its next publish.
    func forget(_ id: String) {
        entries[id] = nil
        histories[id] = nil
        nearby[id] = nil
        nearbyProcess[id] = nil
        overTailscale.remove(id)
        liveAgain[id] = nil
        macs.removeAll { $0.id == id }
        queue.async { [files] in files.remove(id) }
        onChange?()
    }

    // MARK: Local network

    /// A Mac can be asked directly: it is on this network or Tailscale, with a key to connect to it.
    func isNearby(_ id: String) -> Bool { !endpoints(id).isEmpty }

    /// Where to reach a Mac directly, in the order to try: where Bonjour found it on this network,
    /// then its Tailscale addresses (while this Mac is on Tailscale too: elsewhere those addresses
    /// lead somewhere else).
    private func endpoints(_ id: String) -> [NWEndpoint] {
        guard let link, networkKey(of: id) != nil else { return [] }
        var out: [NWEndpoint] = []
        if let e = link.endpoints[id] { out.append(e) }
        if let info = info(id), let hosts = info.networkHosts, !hosts.isEmpty,
           let port = info.networkPort.flatMap({ UInt16(exactly: $0) }).flatMap(NWEndpoint.Port.init(rawValue:)),
           !Tailscale.addresses().isEmpty {
            // One address (IPv4 first): a Mac that is off or asleep answers at none of them, and each
            // costs 5 s before iCloud Drive is asked.
            if let h = hosts.first(where: Tailscale.isTailscale) { out.append(.hostPort(host: NWEndpoint.Host(h), port: port)) }
        }
        return out
    }

    /// How a Mac is reached directly, for Settings: "on this network" (Bonjour finds it), "over
    /// Tailscale" (its last answer came that way), or nil.
    func connection(_ id: String) -> String? {
        if link?.endpoints[id] != nil, networkKey(of: id) != nil { return "on this network" }
        return overTailscale.contains(id) ? "over Tailscale" : nil
    }

    /// Notes which way a Mac's answer came (nil: it didn't).
    private func noteRoute(_ id: String, via: NWEndpoint?) {
        if case .hostPort = via { overTailscale.insert(id) } else { overTailscale.remove(id) }
    }

    private func networkKey(of id: String) -> Data? {
        guard let k = info(id)?.networkKey.flatMap({ Data(base64Encoded: $0) }), k.count == 32 else { return nil }
        return k
    }

    /// Starts or stops the local network to match `useNetwork` (while sharing runs).
    private func updateLink() {
        let want = running && useNetwork
        if want, link == nil, let key = Data(base64Encoded: Self.networkKey()) {
            let l = NearbyLink(me: files.me, key: key)
            l.handle = { [weak self] r, reply in
                guard let self else { reply(nil); return }
                self.serve(r, reply)
            }
            l.onChange = { [weak self] in self?.onChange?() }
            l.onListening = { [weak self] port in
                // The same port next time, so the copy in iCloud Drive stays right.
                UserDefaults.standard.set(Int(port.rawValue), forKey: Self.networkPortKey)
                self?.scan() // publishes the port if it changed (see `scanned`)
            }
            let saved = UserDefaults.standard.integer(forKey: Self.networkPortKey)
            // MACMON_DEBUG_NO_BONJOUR: Macs are only found through their Tailscale addresses, so two
            // copies of the app on one Mac (see `folder`) use them.
            l.start(port: UInt16(exactly: saved).flatMap(NWEndpoint.Port.init(rawValue:)),
                    browse: ProcessInfo.processInfo.environment["MACMON_DEBUG_NO_BONJOUR"] == nil)
            link = l
            log.notice("sharing with other Macs on the local network too")
        } else if !want, let l = link {
            l.stop()
            link = nil
            nearby = [:]
            nearbyProcess = [:]
            overTailscale = []
            liveAgain = [:]
            notWatched()
            rebuildMacs()
        }
        updateLive()
    }

    // MARK: Live

    /// Runs `liveTick` while Macs are on screen and the local network is on.
    private func updateLive() {
        if watching.isEmpty || link == nil {
            liveTimer?.invalidate()
            liveTimer = nil
        } else if liveTimer == nil {
            let t = Timer(timeInterval: Self.liveInterval, repeats: true) { [weak self] _ in self?.liveTick() }
            t.tolerance = 0.1
            RunLoop.main.add(t, forMode: .common) // also while the menu is open
            liveTimer = t
        }
    }

    /// Asks each Mac on screen that can be reached directly for its new readings; one whose copy
    /// didn't come from there, or came too long ago, for a whole copy.
    private func liveTick() {
        let now = Date().timeIntervalSince1970
        for id in watching where now >= liveAgain[id] ?? 0 && isNearby(id) {
            if let n = nearby[id], now - n.time < Self.liveGap {
                fetchLive(id, after: n.until)
            } else {
                fetchCharts(id)
            }
        }
    }

    private func fetchLive(_ id: String, after: Double) {
        let to = endpoints(id)
        guard !liveFetches.contains(id), !chartFetches.contains(id), !to.isEmpty, let link,
              let key = networkKey(of: id) else { return }
        liveFetches.insert(id)
        link.fetch(endpoints: to, id: id, key: key, request: NearbyLink.Request(since: after), timeout: Self.liveTimeout) { [weak self] reply in
            guard let self else { return }
            self.liveFetches.remove(id)
            guard self.running, self.link === link else { return }
            let now = Date().timeIntervalSince1970
            guard let reply, reply.info.id == id else {
                self.liveAgain[id] = now + Self.liveRetry
                return
            }
            self.noteRoute(id, via: reply.via)
            // A whole copy may have come meanwhile: the readings go into the copy there is now.
            guard var n = self.nearby[id] else { return }
            n.until = Self.add(reply.info, to: n.history, after: n.until)
            n.info = reply.info
            n.info.recent = nil
            n.time = now
            self.nearby[id] = n
            self.rebuildMacs()
            self.onLive?(id)
        }
    }

    /// Adds the readings in a live answer that are newer than `after` to a copy of that Mac's
    /// history; returns the time of the newest reading the copy has now. An app from before sends
    /// only its latest reading.
    static func add(_ info: ShareFolder.Info, to history: HistoryStore, after: Double) -> Double {
        let readings = info.recent ?? [ShareFolder.Reading(time: info.latestTime ?? info.published, values: info.latest)]
        var until = after
        for r in readings where r.time > until {
            history.add(Sample(values: r.values, time: r.time))
            until = r.time
        }
        return until
    }

    /// The readings to send a Mac watching this one: those after `since`.
    static func readings(_ recent: [Sample], after since: Double) -> [ShareFolder.Reading] {
        recent.filter { $0.time > since }.map { ShareFolder.Reading(time: $0.time, values: $0.values) }
    }

    /// Another Mac asked for this Mac's new readings: read every second until it stops asking.
    private func watched() {
        if !watchedByOther {
            watchedByOther = true
            log.notice("local network: another Mac shows this Mac's charts")
            onWatched?(true)
        }
        watchedEnd?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.notWatched() }
        watchedEnd = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.watchedFor, execute: w)
    }

    private func notWatched() {
        watchedEnd?.cancel()
        watchedEnd = nil
        guard watchedByOther else { return }
        watchedByOther = false
        onWatched?(false)
    }

    /// Asks a Mac on the local network for its charts and processes; through iCloud Drive if it
    /// doesn't answer.
    private func fetchCharts(_ id: String) {
        let to = endpoints(id)
        guard !chartFetches.contains(id), !to.isEmpty, let link, let key = networkKey(of: id) else { return }
        chartFetches.insert(id)
        onChange?() // "updating…"
        link.fetch(endpoints: to, id: id, key: key, request: NearbyLink.Request(history: true, processes: true)) { [weak self] reply in
            guard let self else { return }
            self.chartFetches.remove(id)
            guard self.running, self.link === link else { return }
            self.noteRoute(id, via: reply?.via)
            if let reply, reply.info.id == id, let data = reply.history, let h = HistoryStore(copy: data) {
                self.nearby[id] = NearbyCopy(info: reply.info, history: h, time: Date().timeIntervalSince1970,
                                             until: reply.info.latestTime ?? reply.info.published)
                self.liveAgain[id] = nil
                self.rebuildMacs()
            } else {
                log.notice("local network: no answer from \(id, privacy: .public); asking through iCloud Drive")
                self.liveAgain[id] = Date().timeIntervalSince1970 + Self.liveRetry
                self.ask(id, processHistory: false)
            }
            self.onChange?()
        }
    }

    /// Asks a Mac on the local network for its process history; `done(true)` once it's in
    /// `nearbyProcess`. Through iCloud Drive if it doesn't answer.
    private func fetchProcessHistory(_ id: String, _ done: @escaping (Bool) -> Void) {
        if processFetches[id] != nil {
            processFetches[id]?.append(done)
            return
        }
        let to = endpoints(id)
        guard !to.isEmpty, let link, let key = networkKey(of: id) else { done(false); return }
        processFetches[id] = [done]
        onChange?() // "updating…"
        link.fetch(endpoints: to, id: id, key: key, request: NearbyLink.Request(processHistory: true)) { [weak self] reply in
            guard let self else { return }
            let waiting = self.processFetches.removeValue(forKey: id) ?? []
            var ok = false
            if self.running, self.link === link { self.noteRoute(id, via: reply?.via) }
            if self.running, self.link === link, let reply, reply.info.id == id {
                let now = Date().timeIntervalSince1970
                let made = reply.processHistory == nil ? nil : reply.info.processHistory ?? reply.info.published
                self.nearbyProcess[id] = NearbyProcess(made: made, asOf: reply.info.published, data: reply.processHistory, time: now)
                // A few MB: only held for Process History to read.
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.nearbyKeep) { [weak self] in
                    if self?.nearbyProcess[id]?.time == now { self?.nearbyProcess[id]?.data = nil }
                }
                ok = true
            } else if self.running {
                log.notice("local network: no answer from \(id, privacy: .public); asking through iCloud Drive")
                self.ask(id, processHistory: true)
            }
            for w in waiting { w(ok) }
            self.onChange?()
        }
    }

    /// Answers one of your other Macs on the local network: what a publish would write, without
    /// writing it; process history only when asked. Nothing (the asking Mac then asks through
    /// iCloud Drive) when a copy of process history couldn't be made.
    private func serve(_ r: NearbyLink.Request, _ reply: @escaping (NearbyLink.Reply?) -> Void) {
        guard running, let snapshot else { reply(nil); return }
        snapshot(!r.processes, false) { [weak self] s in
            guard let self, self.running else { reply(nil); return }
            let now = Date().timeIntervalSince1970
            if let p = s.processes { self.lastProcesses = (ShareFolder.trim(p), now) }
            var out = NearbyLink.Reply(info: self.makeInfo(s, now: now), history: r.history ? s.history : nil)
            if let since = r.since {
                out.info.recent = Self.readings(s.recent, after: since)
                self.watched()
            }
            guard r.processHistory else { reply(out); return }
            guard let make = self.makeProcessCopy else { reply(nil); return }
            make { copy in
                switch copy {
                case .write(let data):
                    out.info.processHistory = now
                    out.processHistory = data
                case .remove:
                    out.info.processHistory = nil
                case .keep:
                    reply(nil)
                    return
                }
                reply(out)
            }
        }
    }

    // MARK: FSEvents

    private func watch() {
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                       retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<OtherMacs>.fromOpaque(info).takeUnretainedValue().scan()
        }
        // 2 s latency: iCloud writes a file in steps; one scan after it settles.
        guard let s = FSEventStreamCreate(nil, callback, &ctx, [files.root.path] as CFArray,
                                          FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 2,
                                          FSEventStreamCreateFlags(kFSEventStreamCreateFlagNone)) else { return }
        FSEventStreamSetDispatchQueue(s, .main)
        FSEventStreamStart(s)
        stream = s
    }
}
