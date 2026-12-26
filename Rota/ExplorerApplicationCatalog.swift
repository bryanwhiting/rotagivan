import AppKit

struct ExplorerApplication: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    let url: URL
    var id: String { url.path }
    var location: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path + "/"
        let parent = url.deletingLastPathComponent().path
        return parent.hasPrefix(home) ? "~/" + parent.dropFirst(home.count) : parent
    }
}

enum ExplorerApplicationCatalog {
    struct ScanResult: Sendable {
        let applications: [ExplorerApplication]
        let errors: [String]
    }
    static var roots: [URL] {
        [URL(fileURLWithPath: "/Applications", isDirectory: true),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Cryptexes/App/System/Applications", isDirectory: true)]
    }

    static func application(at url: URL) -> ExplorerApplication? {
        guard let (id, metadata) = validatedMetadata(at: url) else { return nil }
        let display = (localizedDisplayName(at: url) ?? (metadata["CFBundleDisplayName"] as? String))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let name = display?.isEmpty == false ? display! : url.deletingPathExtension().lastPathComponent
        return ExplorerApplication(bundleID: id, name: name, url: url.standardizedFileURL)
    }

    /// Identity checks need fresh Info.plist data, but never enumerate Resources
    /// or read localized names. Full catalog entries reuse this same single read.
    static func bundleIdentifier(at url: URL) -> String? {
        validatedMetadata(at: url)?.identifier
    }

    private static func validatedMetadata(at url: URL) -> (identifier: String, metadata: [String: Any])? {
        guard url.isFileURL, url.pathExtension.lowercased() == "app",
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
              let metadata = metadata(at: url), let id = metadata["CFBundleIdentifier"] as? String,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, id != "local.rota" else { return nil }
        return (id, metadata)
    }

    /// Bundle caches metadata by path, which can retain the old identity after
    /// an installer atomically replaces an application. Read only its bounded
    /// property list afresh; support both standard macOS and flat bundles.
    private static func metadata(at application: URL) -> [String: Any]? {
        for relative in ["Contents/Info.plist", "Info.plist"] {
            if let metadata = propertyList(at: application.appendingPathComponent(relative)) { return metadata }
        }
        return nil
    }

    private static func propertyList(at url: URL) -> [String: Any]? {
        let file = url.resolvingSymlinksInPath()
        guard (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        guard let input = InputStream(url: file) else { return nil }
        input.open(); defer { input.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = input.read(&buffer, maxLength: buffer.count)
            if count == 0 { break }
            if count < 0 || data.count + count > 1_048_576 { return nil }
            data.append(contentsOf: buffer.prefix(count))
        }
        guard let value = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else { return nil }
        return value as? [String: Any]
    }

    private static func localizedDisplayName(at application: URL) -> String? {
        for resources in [application.appendingPathComponent("Contents/Resources"), application] {
            guard let entries = try? FileManager.default.contentsOfDirectory(at: resources,
                includingPropertiesForKeys: nil, options: .skipsHiddenFiles) else { continue }
            let localizations = entries.filter { $0.pathExtension == "lproj" }
                .map { $0.deletingPathExtension().lastPathComponent }.sorted()
            for locale in Bundle.preferredLocalizations(from: localizations) {
                let url = resources.appendingPathComponent(locale + ".lproj/InfoPlist.strings")
                if let name = propertyList(at: url)?["CFBundleDisplayName"] as? String,
                   !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
            }
        }
        return nil
    }

    /// What a scan last read for each application path. Reading every plist and
    /// localization again was nearly all of a scan, and scans repeat whenever
    /// the launcher opens. An install or update replaces these files, so their
    /// identity decides; launching still validates the bundle afresh.
    private struct FileStamp: Equatable {
        let inode: UInt64, size: Int64, seconds: Int, nanoseconds: Int
        init?(_ path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            inode = UInt64(info.st_ino); size = Int64(info.st_size)
            seconds = info.st_mtimespec.tv_sec; nanoseconds = info.st_mtimespec.tv_nsec
        }
    }
    private struct ScannedApplication { let stamps: [FileStamp?]; let application: ExplorerApplication? }
    private static let scannedLock = NSLock()
    nonisolated(unsafe) private static var scanned: [String: ScannedApplication] = [:]
    private static func scannedApplication(at url: URL) -> ExplorerApplication? {
        let path = url.path
        let stamps = ["", "/Contents/Info.plist", "/Info.plist", "/Contents/Resources"].map { FileStamp(path + $0) }
        scannedLock.lock(); let known = scanned[path]; scannedLock.unlock()
        if let known, known.stamps == stamps { return known.application }
        let application = application(at: url)
        scannedLock.lock(); defer { scannedLock.unlock() }
        if scanned.count > 4_096 { scanned.removeAll() }
        scanned[path] = ScannedApplication(stamps: stamps, application: application)
        return application
    }

    static func scan() -> [ExplorerApplication] {
        scanWithStatus().applications
    }

    static func scan(roots: [URL]) -> [ExplorerApplication] {
        scanWithStatus(roots: roots).applications
    }

    static func scanWithStatus() -> ScanResult {
        scanWithStatus(roots: roots, includeFinder: true)
    }

    static func scanWithStatus(roots: [URL]) -> ScanResult {
        scanWithStatus(roots: roots, includeFinder: false)
    }

    private static func scanWithStatus(roots: [URL], includeFinder: Bool) -> ScanResult {
        let manager = FileManager.default
        var seen = Set<String>()
        var result: [ExplorerApplication] = []
        var errors: [String] = []
        if includeFinder {
            let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.finder")
                ?? URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app", isDirectory: true)
            if let finder = application(at: finderURL) {
                seen.insert(finder.url.resolvingSymlinksInPath().path)
                result.append(finder)
            }
        }
        for root in roots {
            // An explicitly selected application root may be a symlink (for
            // example ~/Applications on another volume). Traverse its target,
            // while still skipping symlinked descendants below that root.
            let scanRoot = root.resolvingSymlinksInPath()
            // A user Applications directory is optional. Other read failures are surfaced.
            do { _ = try scanRoot.resourceValues(forKeys: [.isDirectoryKey]) }
            catch {
                if (error as NSError).code != NSFileReadNoSuchFileError {
                    errors.append("Could not read \(root.path): \(error.localizedDescription)")
                }
                continue
            }
            guard let walker = manager.enumerator(at: scanRoot, includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { url, error in
                    if errors.count < 5 { errors.append("Could not read \(url.path): \(error.localizedDescription)") }
                    return true
                }) else {
                errors.append("Could not enumerate \(root.path).")
                continue
            }
            for case let url as URL in walker {
                if url.pathExtension.lowercased() == "app" {
                    walker.skipDescendants() // Never expose an app's embedded helper apps.
                    if let app = scannedApplication(at: url), seen.insert(url.resolvingSymlinksInPath().path).inserted {
                        result.append(app)
                    }
                } else if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
                    walker.skipDescendants()
                }
            }
        }
        return ScanResult(applications: result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                          errors: errors)
    }

    /// With `limit`, only the best `limit` matches are ordered (a bounded
    /// insertion instead of a full sort), which is what every picker shows.
    static func search(_ query: String, in applications: [ExplorerApplication], limit: Int? = nil) -> [ExplorerApplication] {
        let query = LauncherMatch.Query(query)
        let scored = applications.compactMap { app -> (ExplorerApplication, Int)? in
            query.score(LauncherSearchText.cached(name: app.name, id: app.bundleID)).map { (app, $0) }
        }
        return LauncherMatch.best(scored, limit: limit) { lhs, rhs in
            if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
            let order = lhs.0.name.localizedStandardCompare(rhs.0.name)
            return order == .orderedSame ? lhs.0.id < rhs.0.id : order == .orderedAscending
        }.map(\.0)
    }

    // This machine-specific hint is deliberately outside the synced configuration.
    static func remember(_ app: ExplorerApplication, defaults: UserDefaults = .standard) {
        var paths = defaults.dictionary(forKey: "appExplorer.localApplicationPaths") as? [String: String] ?? [:]
        paths[app.bundleID] = app.url.path
        defaults.set(paths, forKey: "appExplorer.localApplicationPaths")
    }

    static func applicationURL(for bundleID: String, defaults: UserDefaults = .standard) -> URL? {
        if let path = (defaults.dictionary(forKey: "appExplorer.localApplicationPaths") as? [String: String])?[bundleID],
           bundleIdentifier(at: URL(fileURLWithPath: path)) == bundleID {
            return URL(fileURLWithPath: path).standardizedFileURL
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }
}

/// One ranking for every action list: the picker and the Actions table.
/// Best first: whole name, name prefix, word prefixes, initials, inside the
/// name, then the description. Entries of equal rank keep their given order.
enum ActionSearch {
    struct Text {
        fileprivate let names: [String]
        fileprivate let nameWords: String
        fileprivate let allWords: String
        fileprivate let name: String
        fileprivate let all: String
        fileprivate let initials: String

        /// `aliases` are other complete names, such as "Slack" for "Open Slack".
        init(name: String, aliases: [String] = [], detail: String) {
            let full = ActionSearch.fold(name), rest = ActionSearch.fold(detail)
            names = [full] + aliases.map(ActionSearch.fold)
            self.name = full
            all = full + " " + rest
            nameWords = ActionSearch.words(full)
            allWords = nameWords + ActionSearch.words(rest)
            initials = String((aliases.isEmpty ? nameWords : ActionSearch.words(names[1])).split(separator: " ").compactMap(\.first))
        }
    }

    fileprivate static func fold(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
    /// Every word preceded by a space, so " lo" finds a word starting with "lo".
    private static func words(_ folded: String) -> String {
        " " + String(folded.map { $0.isLetter || $0.isNumber ? $0 : " " })
    }

    private static func rank(_ text: Text, query: String, tokens: [String], starts: [String]) -> Int? {
        if text.names.contains(query) { return 0 }
        if text.names.contains(where: { $0.hasPrefix(query) }) { return 1 }
        if starts.allSatisfy({ text.nameWords.contains($0) }) { return 2 }
        if tokens.count == 1, query.count > 1, text.initials.hasPrefix(query) { return 3 }
        if tokens.allSatisfy({ text.name.contains($0) }) { return 4 }
        if starts.allSatisfy({ text.allWords.contains($0) }) { return 5 }
        return tokens.allSatisfy { text.all.contains($0) } ? 6 : nil
    }

    /// Letters in order from the start of a word: "gchr" finds Google Chrome.
    private static func abbreviates(_ query: String, _ text: Text) -> Bool {
        var remaining = query.dropFirst()
        guard let first = query.first, let start = text.nameWords.range(of: " " + String(first)) else { return false }
        for character in text.nameWords[start.upperBound...] where character == remaining.first { remaining.removeFirst() }
        return remaining.isEmpty
    }

    static func ranked<Value>(_ values: [Value], query: String, text: (Value) -> Text) -> [Value] {
        let tokens = fold(query).split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return values }
        let joined = tokens.joined(separator: " "), starts = tokens.map { " " + $0 }
        var ranks = [[Value]](repeating: [], count: 7)
        for value in values {
            if let rank = rank(text(value), query: joined, tokens: tokens, starts: starts) { ranks[rank].append(value) }
        }
        let matches = ranks.flatMap { $0 }
        // Loose matching is a last resort, so it never adds noise to real matches.
        guard matches.isEmpty, tokens.count == 1, joined.count > 2 else { return matches }
        return values.filter { abbreviates(joined, text($0)) }
    }
}

struct ExplorerFolder: Identifiable, Hashable, Sendable {
    let name: String
    let url: URL
    var id: String { url.standardizedFileURL.path }
    var location: String { url.deletingLastPathComponent().path }
}

enum ExplorerFolderCatalog {
    static func roots(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        [home, home.appendingPathComponent("Desktop", isDirectory: true),
         home.appendingPathComponent("Documents", isDirectory: true),
         home.appendingPathComponent("Downloads", isDirectory: true),
         home.appendingPathComponent("Applications", isDirectory: true),
         home.appendingPathComponent("Movies", isDirectory: true),
         home.appendingPathComponent("Music", isDirectory: true),
         home.appendingPathComponent("Pictures", isDirectory: true),
         home.appendingPathComponent("Public", isDirectory: true),
         URL(fileURLWithPath: "/Applications", isDirectory: true),
         URL(fileURLWithPath: "/System/Applications", isDirectory: true)]
    }

    /// Index standard locations and one level of visible child folders; do not
    /// recurse through user data or follow symlinks while building launcher results.
    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ExplorerFolder] {
        let manager = FileManager.default
        var folders: [String: ExplorerFolder] = [:]
        let searchRoots = roots(home: home)
        for root in searchRoots {
            guard (try? root.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            let standardized = root.standardizedFileURL
            folders[standardized.path] = ExplorerFolder(
                name: standardized == home.standardizedFileURL ? "Home" : standardized.lastPathComponent,
                url: standardized)
            guard let children = try? manager.contentsOfDirectory(at: standardized,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]) else { continue }
            for child in children {
                guard folders.count < 2_000,
                      child.pathExtension.lowercased() != "app",
                      child.lastPathComponent != "Library",
                      let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                let childURL = child.standardizedFileURL
                folders[childURL.path] = ExplorerFolder(name: childURL.lastPathComponent, url: childURL)
            }
        }
        return folders.values.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }
}

/// One searchable row. `bias` moves a kind of result down: a page from history
/// should not outrank an installed app that matches almost as well.
struct LauncherSearchRow: Hashable, Sendable {
    let name: String
    let id: String
    var bias: Int32 = 0
}

/// Case- and accent-folded text, kept between searches: folding thousands of
/// strings again was most of the first keystroke.
struct LauncherSearchText: Sendable {
    let name: [UInt8]
    /// The name with camel-case humps spaced ("you tube"), or empty.
    let words: [UInt8]
    let id: [UInt8]

    init(name: String, id: String) {
        self.name = Array(Self.folded(name).utf8)
        words = Self.spaced(name).map { Array(Self.folded($0).utf8) } ?? []
        self.id = Array(Self.folded(id).utf8)
    }

    private struct Key: Hashable { let name: String; let id: String }
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [Key: LauncherSearchText] = [:]
    static func cached(name: String, id: String) -> LauncherSearchText {
        let key = Key(name: name, id: id)
        lock.lock()
        if let hit = known[key] { lock.unlock(); return hit }
        lock.unlock()
        let text = LauncherSearchText(name: name, id: id)
        lock.lock(); defer { lock.unlock() }
        // Room for apps, folders, menus and 3,000 history rows.
        if known.count > 12_000 { known.removeAll(keepingCapacity: true) }
        known[key] = text
        return text
    }
    /// Drops rows that left their catalog, so old pages do not pile up for days.
    static func forget(_ rows: [LauncherSearchRow]) {
        lock.lock(); defer { lock.unlock() }
        for row in rows { known[Key(name: row.name, id: row.id)] = nil }
    }
    static var cachedCount: Int { lock.lock(); defer { lock.unlock() }; return known.count }

    static func folded(_ value: String) -> String {
        if value.utf8.allSatisfy({ $0 < 0x80 }) { return value.lowercased() }
        return value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }

    /// "YouTube" → "You Tube", "VSCode" → "VS Code"; nil without humps.
    private static func spaced(_ value: String) -> String? {
        let bytes = Array(value.utf8)
        func upper(_ byte: UInt8) -> Bool { byte >= 65 && byte <= 90 }
        func lower(_ byte: UInt8) -> Bool { byte >= 97 && byte <= 122 }
        var result: [UInt8] = []
        for index in bytes.indices {
            if index > 0, upper(bytes[index]), lower(bytes[index - 1])
                || (upper(bytes[index - 1]) && index + 1 < bytes.count && lower(bytes[index + 1])) { result.append(32) }
            result.append(bytes[index])
        }
        return result.count == bytes.count ? nil : String(decoding: result, as: UTF8.self)
    }
}

/// How well typed text matches a row. Must stay identical to RustSearch/search.rs,
/// which ranks the typing launcher; this copy serves the app pickers.
///
/// 10000 exact · 8000 prefix · 7000 start of a later word · 6000 initials ("vsc",
/// "yt") · 5000 inside a word · 3500 letters in order, less per letter skipped ·
/// 3300 one typo. Longer names lose up to 200; matches in the identifier lose 1000.
enum LauncherMatch {
    struct Query {
        private let phrase: [UInt8]
        private let tokens: [Token]
        init(_ text: String) {
            let words = LauncherSearchText.folded(text).split(whereSeparator: \.isWhitespace)
            phrase = Array(words.joined(separator: " ").utf8)
            tokens = words.map { Token(Array($0.utf8)) }
        }
        func score(_ text: LauncherSearchText, bias: Int32 = 0) -> Int? {
            guard !tokens.isEmpty else { return 0 }
            var total = 0
            for token in tokens {
                guard let value = LauncherMatch.score(token, text) else { return nil }
                total += value
            }
            total /= tokens.count
            if tokens.count > 1 { total = max(total, literal(phrase, text.name, cost: lengthCost(text.name)) ?? 0) }
            return total + Int(bias)
        }
    }
    /// One typed word, with a bit per position where each byte occurs.
    struct Token {
        let bytes: [UInt8]
        let masks: [UInt64]
        init(_ bytes: [UInt8]) {
            self.bytes = bytes
            var masks = [UInt64](repeating: 0, count: 256)
            for (index, byte) in bytes.prefix(63).enumerated() { masks[Int(byte)] |= 1 << UInt64(index) }
            self.masks = masks
        }
    }

    /// The first `limit` elements in order, without sorting the rest.
    static func best<Element>(_ values: [Element], limit: Int?, by precedes: (Element, Element) -> Bool) -> [Element] {
        guard let limit, limit < values.count / 2 else { return Array(values.sorted(by: precedes).prefix(limit ?? values.count)) }
        guard limit > 0 else { return [] }
        var best: [Element] = []
        best.reserveCapacity(limit + 1)
        for candidate in values {
            if best.count == limit, let last = best.last, !precedes(candidate, last) { continue }
            best.insert(candidate, at: best.firstIndex { precedes(candidate, $0) } ?? best.count)
            if best.count > limit { best.removeLast() }
        }
        return best
    }

    private static func score(_ token: Token, _ text: LauncherSearchText) -> Int? {
        let cost = lengthCost(text.name)
        var best = literal(token.bytes, text.name, cost: cost)
        if let best, best >= 6800 { return best }
        if initials(token, text.words.isEmpty ? text.name : text.words) { best = max(best ?? .min, 6000 - cost) }
        // Identifiers and addresses match literally only: scattered letters in a
        // long URL are noise, not a result. Their length says nothing, so rows
        // found by a label ("history") keep catalog order.
        if let id = literal(token.bytes, text.id, cost: 0) { best = max(best ?? .min, id - 1000) }
        if let best { return best }
        let slip = typo(token.bytes, text.name) ? 3_300 : nil
        return [scattered(token.bytes, text.name), slip].compactMap { $0 }.max().map { $0 - cost }
    }

    private static func lengthCost(_ text: [UInt8]) -> Int { min(text.count, 200) }
    /// UTF-8 bytes above ASCII count as letters, so no script is split.
    private static func wordByte(_ byte: UInt8) -> Bool {
        (byte >= 97 && byte <= 122) || (byte >= 48 && byte <= 57) || byte >= 0x80 || (byte >= 65 && byte <= 90)
    }
    private static func wordStart(_ text: [UInt8], _ index: Int) -> Bool {
        wordByte(text[index]) && (index == 0 || !wordByte(text[index - 1]))
    }
    /// Whether `text` from `offset` continues with `needle` from `from`.
    private static func continues(_ text: [UInt8], _ offset: Int, _ needle: [UInt8], _ from: Int = 0) -> Bool {
        guard offset <= text.count, from <= needle.count, text.count - offset >= needle.count - from else { return false }
        for index in from..<needle.count where text[offset + index - from] != needle[index] { return false }
        return true
    }
    private static func literal(_ needle: [UInt8], _ text: [UInt8], cost: Int) -> Int? {
        guard !needle.isEmpty, needle.count <= text.count else { return nil }
        if needle == text { return 10_000 }
        if continues(text, 0, needle) { return 8_000 - cost }
        var inside = false
        let first = needle[0]
        for index in 1..<(text.count - needle.count + 1) where text[index] == first && continues(text, index, needle) {
            if wordStart(text, index) || !wordByte(first) { return 7_000 - cost }
            inside = true
        }
        return inside ? 5_000 - cost : nil
    }
    private static func initials(_ token: Token, _ text: [UInt8]) -> Bool {
        guard (2...63).contains(token.bytes.count) else { return false }
        let done: UInt64 = 1 << UInt64(token.bytes.count)
        var running: UInt64 = 0, reached: UInt64 = 0
        for index in text.indices {
            var from = running
            if wordStart(text, index) { from |= reached == 0 ? (index == 0 ? 1 : 0) : reached }
            running = (from & token.masks[Int(text[index])]) << 1
            reached |= running
            if reached & done != 0 { return true }
            if reached == 0 { return false }
        }
        return false
    }
    private static func scattered(_ needle: [UInt8], _ text: [UInt8]) -> Int? {
        var best: Int?
        for start in text.indices where text[start] == needle[0] && wordStart(text, start) {
            let end = min(text.count, start + needle.count * 3)
            var matched = 1, index = start + 1
            while index < end, matched < needle.count {
                if text[index] == needle[matched] { matched += 1 }
                index += 1
            }
            if matched == needle.count { best = max(best ?? 0, 3_500 - min(1_000, 50 * (index - start - needle.count))) }
        }
        return best
    }
    /// One wrong, missing, extra or swapped letter against the start of a word.
    private static func typo(_ needle: [UInt8], _ text: [UInt8]) -> Bool {
        let count = needle.count
        guard count >= 4 else { return false }
        for start in text.indices where text[start] == needle[0] && wordStart(text, start) {
            var same = 1
            while same < count, start + same < text.count, text[start + same] == needle[same] { same += 1 }
            if same == count { return true }
            let at = start + same, last = same + 1 == count
            if !last, at < text.count, continues(text, at + 1, needle, same + 1) { return true }
            if !last || count > 4, continues(text, at, needle, same + 1) { return true }
            if at < text.count, continues(text, at + 1, needle, same) { return true }
            if !last, at + 1 < text.count, needle[same] == text[at + 1], needle[same + 1] == text[at],
               continues(text, at + 2, needle, same + 2) { return true }
        }
        return false
    }
}

/// A process-local Rust index over the launcher's rows, rebuilt only when they
/// change. Without the bundled library the Swift matcher answers instead.
final class RustApplicationSearch: @unchecked Sendable {
    struct Hit: Equatable { let index: Int; let score: Int }
    static let shared = RustApplicationSearch()
    private typealias New = @convention(c) () -> UnsafeMutableRawPointer?
    private typealias Free = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias Add = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Int32) -> Void
    private typealias Search = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafeMutablePointer<Int>?, UnsafeMutablePointer<Int32>?, Int) -> Int
    private let lock = NSLock()
    private var cached: [LauncherSearchRow] = []
    private var texts: [LauncherSearchText] = []
    private var index: UnsafeMutableRawPointer?
    private var library: UnsafeMutableRawPointer?
    private var create: New?
    private var destroy: Free?
    private var add: Add?
    private var query: Search?
    var isAvailable: Bool { query != nil }
    init(path: String? = nil) {
        guard let path = path ?? Bundle.main.url(forResource: "librota_search", withExtension: "dylib")?.path,
              let library = dlopen(path, RTLD_NOW | RTLD_LOCAL) else { return }
        self.library = library
        guard let n = dlsym(library, "rota_index_new"), let f = dlsym(library, "rota_index_free"),
              let a = dlsym(library, "rota_index_add"), let s = dlsym(library, "rota_index_search") else { return }
        create = unsafeBitCast(n, to: New.self); destroy = unsafeBitCast(f, to: Free.self)
        add = unsafeBitCast(a, to: Add.self); query = unsafeBitCast(s, to: Search.self)
    }
    deinit { destroy?(index); if let library { dlclose(library) } }

    /// The best `limit` rows, highest score first; equal scores keep row order.
    func search(_ text: String, rows: [LauncherSearchRow], limit: Int) -> [Hit] {
        lock.lock(); defer { lock.unlock() }
        if cached != rows || (index == nil && texts.isEmpty) { rebuild(rows) }
        let capacity = min(max(0, limit), cached.count)
        guard capacity > 0 else { return [] }
        guard let query else {
            let wanted = LauncherMatch.Query(text)
            let scored = cached.indices.compactMap { row in
                wanted.score(texts[row], bias: cached[row].bias).map { Hit(index: row, score: $0) }
            }
            return LauncherMatch.best(scored, limit: capacity) { $0.score == $1.score ? $0.index < $1.index : $0.score > $1.score }
        }
        var hits = [Int](repeating: 0, count: capacity), scores = [Int32](repeating: 0, count: capacity)
        let count = LauncherSearchText.folded(text).withCString { query(index, $0, &hits, &scores, capacity) }
        return (0..<count).map { Hit(index: hits[$0], score: Int(scores[$0])) }
    }

    func search(_ text: String, applications: [ExplorerApplication], limit: Int = 12) -> [ExplorerApplication] {
        search(text, rows: applications.map { LauncherSearchRow(name: $0.name, id: $0.bundleID) }, limit: limit)
            .map { applications[$0.index] }
    }

    private func rebuild(_ rows: [LauncherSearchRow]) {
        cached = rows
        let folded = rows.map { LauncherSearchText.cached(name: $0.name, id: $0.id) }
        guard let create, let add, query != nil else { texts = folded; return }
        destroy?(index); index = create()
        for (row, text) in zip(rows, folded) {
            Self.terminated(text.name) { name in Self.terminated(text.words) { words in Self.terminated(text.id) { id in
                add(index, name, words, id, row.bias)
            } } }
        }
    }
    private static func terminated(_ bytes: [UInt8], _ body: (UnsafePointer<CChar>?) -> Void) {
        (bytes + [0]).withUnsafeBytes { body($0.bindMemory(to: CChar.self).baseAddress) }
    }
}
