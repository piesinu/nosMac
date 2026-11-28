import CryptoKit
import Foundation

struct PatchProgress: Sendable {
    enum Phase: Sendable { case fetchingManifest, checking, downloading, done }
    var phase: Phase
    var doneBytes: Int64
    var totalBytes: Int64
    var currentFile: String
}

struct PatchManifest: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let file: String
        let path: String?
        let sha1: String?
        let size: Int64
        let folder: Bool
        let flags: Int?
    }
    let entries: [Entry]
    let totalSize: Int64
    let build: Int
}

enum PatcherError: LocalizedError {
    case badPath(String), checksumMismatch(String), http(Int, String)

    var errorDescription: String? {
        switch self {
        case .badPath(let p): return "Unsafe or invalid path in manifest: \(p)"
        case .checksumMismatch(let f): return "Checksum mismatch for \(f)"
        case .http(let code, _): return "HTTP \(code) - Please try again"
        }
    }
}

/// Forwards URLSession download progress to the reporter as it arrives.
private final class LiveProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let report: ProgressReporter
    let file: String
    private let lock = NSLock()
    private var last: Int64 = 0
    init(report: ProgressReporter, file: String) { self.report = report; self.file = file }
    var reported: Int64 { lock.withLock { last } }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite _: Int64) {
        let delta: Int64 = lock.withLock { let d = written - last; last = written; return d }
        if delta > 0 { report.add(delta, file: file) }
    }
    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}

/// Thread-safe progress total that calls back at most ~10 times a second.
private final class ProgressReporter: @unchecked Sendable {
    private let lock = NSLock()
    private let callback: @Sendable (PatchProgress) -> Void
    private var state: PatchProgress
    private var lastEmit = Date.distantPast

    init(_ callback: @escaping @Sendable (PatchProgress) -> Void) {
        self.callback = callback
        state = PatchProgress(phase: .fetchingManifest, doneBytes: 0, totalBytes: 0, currentFile: "")
    }

    func set(phase: PatchProgress.Phase, total: Int64? = nil, done: Int64? = nil, file: String? = nil) {
        lock.lock()
        state.phase = phase
        if let total { state.totalBytes = total }
        if let done { state.doneBytes = done }
        if let file { state.currentFile = file }
        let snap = state
        lastEmit = Date()
        lock.unlock()
        callback(snap)
    }

    func add(_ bytes: Int64, file: String? = nil) {
        lock.lock()
        state.doneBytes += bytes
        if let file { state.currentFile = file }
        let now = Date()
        let emit = now.timeIntervalSince(lastEmit) >= 0.1
        if emit { lastEmit = now }
        let snap = state
        lock.unlock()
        if emit { callback(snap) }
    }
}

final class GamePatcher: @unchecked Sendable {
    static let manifestURL = URL(string:
        "https://spark.gameforge.com/api/v1/patching/download/latest/nostale/default?locale=en&architecture=x64&branchToken")!
    /// Plain HTTP only (Gameforge has no HTTPS here); every file is SHA-1 checked against
    /// the manifest, which does come over HTTPS.
    static let downloadHost = "patches.gameforge.com"
    static let userAgent = "nosMac/1.0"

    private struct CacheEntry: Codable { var size: Int64; var mtime: Double; var sha1: String }
    private struct Group { let path: String; let entries: [PatchManifest.Entry] }

    private let gameDir: URL
    private let session: URLSession
    private var buildFile: URL { gameDir.appendingPathComponent(".nosmac_build") }
    private var cacheFile: URL { gameDir.appendingPathComponent(".nosmac_hashes.json") }

    init(gameDir: URL = Paths.game, session: URLSession = .shared) {
        self.gameDir = gameDir
        self.session = session
    }

    // MARK: Manifest / build

    func fetchManifest() async throws -> PatchManifest {
        var req = URLRequest(url: Self.manifestURL)
        req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode != 200 {
            throw PatcherError.http(http.statusCode, Self.manifestURL.absoluteString)
        }
        return try JSONDecoder().decode(PatchManifest.self, from: data)
    }

    func installedBuild() -> Int? {
        guard let s = try? String(contentsOf: buildFile, encoding: .utf8) else { return nil }
        return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: Update

    func update(progress: @escaping @Sendable (PatchProgress) -> Void) async throws -> Int {
        let report = ProgressReporter(progress)
        report.set(phase: .fetchingManifest)
        let manifest = try await fetchManifest()

        // Validate every path up front, create folders.
        try Paths.ensure(gameDir)
        var files: [(entry: PatchManifest.Entry, rel: String)] = []
        for e in manifest.entries {
            let rel = try Self.normalize(e.file)
            if e.folder {
                try Paths.ensure(gameDir.appendingPathComponent(rel, isDirectory: true))
            } else {
                // Every file needs a content path, a SHA-1 and a sane size, or we can't verify it.
                guard let path = e.path, path.hasPrefix("/"), !path.contains("@"), !path.contains(".."),
                      e.sha1?.count == 40, e.size >= 0 else { throw PatcherError.badPath(e.file) }
                files.append((e, rel))
            }
        }

        // Check phase.
        var cache = loadCache()
        defer { saveCache(cache) }
        let checkTotal = files.reduce(Int64(0)) { $0 + $1.entry.size }
        report.set(phase: .checking, total: checkTotal, done: 0)
        var missing: [PatchManifest.Entry] = []
        for (entry, rel) in files {
            try Task.checkCancellation()
            report.add(0, file: rel)
            if try verified(entry, rel: rel, cache: &cache) == false { missing.append(entry) }
            report.add(entry.size)
        }

        // Download phase.
        let groups = Self.group(missing)
        let total = groups.reduce(Int64(0)) { $0 + ($1.entries.first?.size ?? 0) }
        report.set(phase: .downloading, total: total, done: 0)
        let finished: [Group] = try await withThrowingTaskGroup(of: Group.self) { tg in
            var running = 0
            var out: [Group] = []
            for g in groups {
                if running >= 4, let done = try await tg.next() { out.append(done); running -= 1 }
                tg.addTask { [self] in
                    try await self.fetchGroup(g, report: report)
                    return g
                }
                running += 1
            }
            while let done = try await tg.next() { out.append(done) }
            return out
        }
        for g in finished {
            for e in g.entries { if let rel = try? Self.normalize(e.file) { record(rel, sha1: e.sha1, in: &cache) } }
        }

        try "\(manifest.build)".write(to: buildFile, atomically: true, encoding: .utf8)
        report.set(phase: .done, total: total, done: total, file: "")
        return manifest.build
    }

    /// Size check, then SHA-1 (cached by size+mtime). True when the file is already correct.
    private func verified(_ e: PatchManifest.Entry, rel: String, cache: inout [String: CacheEntry]) throws -> Bool {
        let url = gameDir.appendingPathComponent(rel)
        guard let (size, mtime) = Self.stat(url), size == e.size else { return false }
        guard let want = e.sha1?.lowercased() else { return false }
        if let c = cache[rel], c.size == size, c.mtime == mtime { return c.sha1 == want }
        let got = try Self.sha1(of: url)
        cache[rel] = CacheEntry(size: size, mtime: mtime, sha1: got)
        return got == want
    }

    private func record(_ rel: String, sha1: String?, in cache: inout [String: CacheEntry]) {
        guard let sha1, let (size, mtime) = Self.stat(gameDir.appendingPathComponent(rel)) else { return }
        cache[rel] = CacheEntry(size: size, mtime: mtime, sha1: sha1.lowercased())
    }

    // MARK: Download

    /// Downloads the group's content once (to the first entry), then copies to the rest.
    private func fetchGroup(_ g: Group, report: ProgressReporter) async throws {
        guard let first = g.entries.first else { return }
        let firstRel = try Self.normalize(first.file)
        let dest = gameDir.appendingPathComponent(firstRel)
        var lastError: Error?
        for attempt in 1...3 {
            do {
                try await download(first, path: g.path, to: dest, rel: firstRel, report: report)
                lastError = nil
                break
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                if attempt < 3 { try await Task.sleep(nanoseconds: UInt64(attempt) * 1_000_000_000) }
            }
        }
        if let lastError { throw lastError }
        let fm = FileManager.default
        for e in g.entries.dropFirst() {
            let target = gameDir.appendingPathComponent(try Self.normalize(e.file))
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: dest, to: target)
        }
    }

    private func download(_ e: PatchManifest.Entry, path: String, to dest: URL, rel: String,
                          report: ProgressReporter) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = dest.appendingPathExtension("part")
        var have = (Self.stat(part)?.size) ?? 0
        if have > e.size { try? fm.removeItem(at: part); have = 0 }

        var counted: Int64 = 0  // bytes this attempt added to progress; rolled back on failure
        var live: LiveProgress?
        do {
            if have < e.size {
                var parts = URLComponents()
                parts.scheme = "http"
                parts.host = Self.downloadHost
                parts.path = path
                guard let url = parts.url else { throw PatcherError.badPath(path) }
                let urlString = url.absoluteString
                var req = URLRequest(url: url)
                req.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
                if have > 0 { req.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }
                // URLSession streams the body to a temp file natively (fast); live byte
                // progress comes from the task delegate.
                let tracker = LiveProgress(report: report, file: rel)
                live = tracker
                report.add(have, file: rel); counted += have
                let (temp, resp) = try await session.download(for: req, delegate: tracker)
                defer { try? fm.removeItem(at: temp) }
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 416 { try? fm.removeItem(at: part) }
                guard code == 200 || code == 206 else { throw PatcherError.http(code, urlString) }
                if code == 200 || have == 0 {
                    // Server ignored Range (or fresh start): the temp file is the whole body.
                    try? fm.removeItem(at: part)
                    try fm.moveItem(at: temp, to: part)
                } else {
                    let out = try FileHandle(forWritingTo: part)
                    defer { try? out.close() }
                    try out.truncate(atOffset: UInt64(have))
                    try out.seekToEnd()
                    let input = try FileHandle(forReadingFrom: temp)
                    defer { try? input.close() }
                    while let chunk = try input.read(upToCount: 4 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
                }
            } else {
                report.add(have, file: rel); counted += have
            }
            guard Self.stat(part)?.size == e.size else { throw PatcherError.checksumMismatch(rel) }
            if try Self.sha1(of: part) != e.sha1?.lowercased() {
                try? fm.removeItem(at: part)
                throw PatcherError.checksumMismatch(rel)
            }
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: part)
            } else {
                try fm.moveItem(at: part, to: dest)
            }
        } catch {
            report.add(-(counted + (live?.reported ?? 0)))
            throw error
        }
    }

    // MARK: Import

    func importExisting(from source: URL, progress: @escaping @Sendable (PatchProgress) -> Void) throws {
        let fm = FileManager.default
        try Paths.ensure(gameDir)
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let en = fm.enumerator(at: source, includingPropertiesForKeys: keys) else { return }
        let root = source.resolvingSymlinksInPath().path
        var items: [(url: URL, rel: String, isDir: Bool, size: Int64)] = []
        for case let url as URL in en {
            let v = try url.resourceValues(forKeys: Set(keys))
            let full = url.resolvingSymlinksInPath().path
            guard full.hasPrefix(root + "/") else { continue }
            let rel = String(full.dropFirst(root.count + 1))
            if v.isDirectory == true { items.append((url, rel, true, 0)) }
            else if v.isRegularFile == true { items.append((url, rel, false, Int64(v.fileSize ?? 0))) }
        }
        let report = ProgressReporter(progress)
        report.set(phase: .checking, total: items.reduce(0) { $0 + $1.size }, done: 0)
        for item in items {
            let dest = gameDir.appendingPathComponent(item.rel)
            if item.isDir { try Paths.ensure(dest); continue }
            report.add(0, file: item.rel)
            defer { report.add(item.size) }
            if let (dsize, dmtime) = Self.stat(dest), let (ssize, smtime) = Self.stat(item.url),
               dsize == ssize && abs(dmtime - smtime) < 1 || dmtime > smtime { continue }
            try Paths.ensure(dest.deletingLastPathComponent())
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: item.url, to: dest)
        }
        report.set(phase: .done, done: nil, file: "")
    }

    // MARK: Helpers

    /// Converts a manifest path to a safe relative path with "/" separators.
    static func normalize(_ file: String) throws -> String {
        let unified = file.replacingOccurrences(of: "\\", with: "/")
        if unified.hasPrefix("/") { throw PatcherError.badPath(file) }
        var parts: [Substring] = []
        for c in unified.split(separator: "/", omittingEmptySubsequences: true) {
            if c == ".." || c.contains(":") { throw PatcherError.badPath(file) }
            if c != "." { parts.append(c) }
        }
        if parts.isEmpty { throw PatcherError.badPath(file) }
        return parts.joined(separator: "/")
    }

    /// Entries sharing a download path, smallest first (so large .NOS files come last).
    private static func group(_ entries: [PatchManifest.Entry]) -> [Group] {
        groupByPath(entries).map { Group(path: $0.path, entries: $0.entries) }
    }

    static func groupByPath(_ entries: [PatchManifest.Entry]) -> [(path: String, entries: [PatchManifest.Entry])] {
        var order: [String] = []
        var map: [String: [PatchManifest.Entry]] = [:]
        for e in entries {
            guard let p = e.path else { continue }
            if map[p] == nil { order.append(p) }
            map[p, default: []].append(e)
        }
        return order.map { (path: $0, entries: map[$0]!) }
            .sorted { ($0.entries[0].size, $0.path) < ($1.entries[0].size, $1.path) }
    }

    /// Streamed SHA-1 hex digest, 1 MiB at a time.
    static func sha1(of url: URL) throws -> String {
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        var hasher = Insecure.SHA1()
        while let chunk = try fh.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func stat(_ url: URL) -> (size: Int64, mtime: Double)? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (a[.size] as? NSNumber)?.int64Value,
              let date = a[.modificationDate] as? Date else { return nil }
        return (size, date.timeIntervalSince1970)
    }

    private func loadCache() -> [String: CacheEntry] {
        guard let d = try? Data(contentsOf: cacheFile) else { return [:] }
        return (try? JSONDecoder().decode([String: CacheEntry].self, from: d)) ?? [:]
    }

    private func saveCache(_ cache: [String: CacheEntry]) {
        if let d = try? JSONEncoder().encode(cache) { try? d.write(to: cacheFile, options: .atomic) }
    }
}
