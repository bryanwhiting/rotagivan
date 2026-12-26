import AppKit
import Combine
import CryptoKit
import Foundation
import os
import Security

/// The release manifest published by scripts/release.sh at
/// https://rotahud.com/latest.json.
struct ReleaseManifest: Decodable, Equatable {
    struct Archive: Decodable, Equatable {
        let url: String
        var sha256: String? = nil
        var size: Int? = nil
    }

    let version: String
    let build: String
    let url: String
    let sha256: String?
    let minimumOS: String?
    /// The zip of the signed bundle; what the in-app installer uses.
    var zip: Archive? = nil
    /// Short plain-text lines describing the release (scripts/tag-release.sh).
    var notes: [String]? = nil
    /// "developer-id", "apple-development" or "development" (self-signed):
    /// how the published copy is signed.
    var signing: String? = nil
    /// The Apple team that signed it; nil when self-signed.
    var team: String? = nil

    /// Stable identity used for "Skip This Version".
    var identity: String { "\(version) (\(build))" }
}

enum UpdateVersion {
    /// Compares dotted numeric strings ("1.10.0" > "1.9.3"). Missing components
    /// count as zero; any non-digit suffix in a component is ignored.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let a = components(lhs), b = components(rhs)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0
            let y = index < b.count ? b[index] : 0
            if x != y { return x < y ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    /// Remote is newer when its marketing version is higher, or the version is
    /// equal and its build number is higher.
    static func isNewer(remoteVersion: String, remoteBuild: String, localVersion: String, localBuild: String) -> Bool {
        switch compare(remoteVersion, localVersion) {
        case .orderedDescending: return true
        case .orderedAscending: return false
        case .orderedSame: return compare(remoteBuild, localBuild) == .orderedDescending
        }
    }

    static func supports(minimumOS: String?, current: OperatingSystemVersion) -> Bool {
        guard let minimumOS, !minimumOS.isEmpty else { return true }
        let running = "\(current.majorVersion).\(current.minorVersion).\(current.patchVersion)"
        return compare(running, minimumOS) != .orderedAscending
    }

    private static func components(_ value: String) -> [Int] {
        value.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false).map {
            Int($0.prefix { $0.isASCII && $0.isNumber }) ?? 0
        }
    }
}

/// Pure scheduling/prompt decisions, kept separate from networking and UI so
/// they can be unit tested.
enum UpdatePolicy {
    static let checkInterval: TimeInterval = 24 * 60 * 60

    static func isDue(lastCheck: Date?, now: Date) -> Bool {
        guard let lastCheck else { return true }
        // A clock moved backwards also makes a check due.
        return now.timeIntervalSince(lastCheck) >= checkInterval || now < lastCheck
    }

    enum Decision: Equatable { case upToDate, unsupportedOS, skipped, prompt }

    static func decide(_ manifest: ReleaseManifest, localVersion: String, localBuild: String,
                       skippedIdentity: String?, userInitiated: Bool, os: OperatingSystemVersion) -> Decision {
        guard UpdateVersion.isNewer(remoteVersion: manifest.version, remoteBuild: manifest.build,
                                    localVersion: localVersion, localBuild: localBuild) else { return .upToDate }
        guard UpdateVersion.supports(minimumOS: manifest.minimumOS, current: os) else { return .unsupportedOS }
        if !userInitiated, skippedIdentity == manifest.identity { return .skipped }
        return .prompt
    }

    /// A copy run from the repository (Rota/build/Rota.app, scripts/dev.sh)
    /// is not an installed release: it never checks automatically and is
    /// never replaced in place.
    static func isDevelopmentCopy(_ bundleURL: URL) -> Bool {
        bundleURL.standardizedFileURL.path.contains("/Rota/build/")
    }

    /// The release notes shown in the update prompt: up to `limit` lines as
    /// bullets, then a pointer to the full changelog.
    static func notesSummary(_ notes: [String]?, limit: Int = 8) -> String? {
        let lines = (notes ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        var text = lines.prefix(limit).map { "• \($0)" }.joined(separator: "\n")
        if lines.count > limit { text += "\n• …and \(lines.count - limit) more at rotahud.com/changelog" }
        return text
    }

    /// How a copy is signed: `kind` uses the manifest's `signing` values, and
    /// `team` is the Apple team (nil when self-signed).
    struct Signer: Equatable {
        var kind: String
        var team: String?
    }

    /// A release signed differently from the running copy (the move from the
    /// self-signed identity to an Apple-issued one, or to another team) cannot
    /// replace it in place: the installer only accepts the running copy's own
    /// signature, and macOS asks for Accessibility again for a new signer.
    /// That one release is installed from the download instead.
    static func needsManualInstall(releaseSigning: String?, releaseTeam: String?, running: Signer) -> Bool {
        if (releaseSigning ?? "development") != running.kind { return true }
        if let releaseTeam, releaseTeam != running.team { return true }
        return false
    }

    /// Only HTTPS downloads from the manifest's own host are opened.
    static func downloadURL(for manifest: ReleaseManifest, manifestURL: URL) -> URL? {
        downloadURL(for: manifest.url, manifestURL: manifestURL)
    }

    static func downloadURL(for reference: String, manifestURL: URL) -> URL? {
        guard let url = URL(string: reference, relativeTo: manifestURL)?.absoluteURL,
              url.scheme == "https", url.host == manifestURL.host else { return nil }
        return url
    }
}

/// Replaces the running bundle with the release's zip: download, SHA-256,
/// bundle identity and version, then the same code-signing requirement as the
/// running copy (so a tampered or foreign build is refused and the existing
/// Accessibility / Input Monitoring grants carry over). The swap itself runs
/// in a detached shell after the app quits. Downloads made this way carry no
/// quarantine flag, so Gatekeeper is not involved.
enum UpdateInstall {
    struct Plan: Equatable {
        let archive: URL
        let sha256: String
    }

    enum Failure: LocalizedError {
        case downloadFailed(String)
        case server(Int)
        case diskFull(neededMegabytes: Int)
        case checksumMismatch
        case archiveLayout
        case wrongBundle(String)
        case signature(String)
        case swapFailed(String)

        var errorDescription: String? {
            switch self {
            case .downloadFailed(let why): return why
            case .server(let status): return "rotahud.com couldn't send the update (HTTP \(status))."
            case .diskFull(let megabytes): return "There isn't enough free disk space. Free up \(megabytes) MB and try again."
            case .checksumMismatch: return "The download was damaged twice in a row, so it wasn't installed."
            case .archiveLayout: return "The download couldn't be unpacked into one app."
            case .wrongBundle(let why): return "The download is not the expected release: \(why)"
            case .signature(let why): return "The download is not signed like this copy of Rota: \(why)"
            case .swapFailed(let why): return "Rota could not be replaced: \(why)"
            }
        }
    }

    /// Plain words for a connection problem, shared by the check and the download.
    static func explain(_ error: Error) -> String {
        if let failure = error as? Failure { return failure.localizedDescription }
        let code = (error as? URLError)?.code
        switch code {
        case .notConnectedToInternet?, .dataNotAllowed?, .internationalRoamingOff?:
            return "This Mac is offline."
        case .timedOut?, .networkConnectionLost?:
            return "The connection to rotahud.com dropped."
        case .cannotFindHost?, .dnsLookupFailed?, .cannotConnectToHost?:
            return "Rota can't reach rotahud.com. Check your connection, VPN or firewall."
        case .secureConnectionFailed?, .serverCertificateUntrusted?, .serverCertificateHasBadDate?,
             .serverCertificateNotYetValid?, .serverCertificateHasUnknownRoot?:
            return "Rota can't make a secure connection to rotahud.com. Check this Mac's date and any proxy or security app."
        case .badServerResponse?:
            return "rotahud.com sent an unexpected answer. Try again in a few minutes."
        default:
            return error is DecodingError ? "rotahud.com sent an unexpected answer. Try again in a few minutes." : error.localizedDescription
        }
    }

    /// Problems that usually pass, so the download is tried again.
    static func isTransient(_ error: Error) -> Bool {
        if case Failure.server(let status)? = error as? Failure { return status == 408 || status == 429 || status >= 500 }
        switch (error as? URLError)?.code {
        case .notConnectedToInternet?, .timedOut?, .networkConnectionLost?, .cannotFindHost?, .dnsLookupFailed?, .cannotConnectToHost?:
            return true
        default:
            return false
        }
    }

    /// Room for the archive, the unpacked bundle and the copy beside the installed app.
    static func requiredBytes(archiveSize: Int?) -> Int64 { max(200_000_000, min(max(0, Int64(archiveSize ?? 0)), 1 << 50) * 12) }

    static func checkSpace(archiveSize: Int?, at folders: [URL]) throws {
        let needed = requiredBytes(archiveSize: archiveSize)
        for folder in folders {
            // An unreadable or zero answer (some network volumes) is not treated as full.
            guard let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
                  free > 0, free < needed else { continue }
            throw Failure.diskFull(neededMegabytes: Int((needed - free) / 1_000_000) + 1)
        }
    }

    static let retryDelays: [TimeInterval] = [1, 3, 8, 20]

    /// Downloads `url`, continuing a dropped transfer from where it stopped
    /// (or from the start when the server or the partial file can't resume).
    static func download(_ url: URL, session: URLSession, delays: [TimeInterval] = retryDelays) async throws -> URL {
        var request = URLRequest(url: url)
        request.setValue("Rota/\(AppVersion.version) (\(AppVersion.build))", forHTTPHeaderField: "User-Agent")
        var partial: Data?
        var attempt = 0
        while true {
            let resuming = partial != nil
            do {
                let (file, response) = try await partial.asyncDownload(request, session: session)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 200 || status == 206 { return file }
                try? FileManager.default.removeItem(at: file)
                partial = nil
                throw Failure.server(status)
            } catch {
                partial = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data
                // A partial file that can't be continued is worth one clean start.
                guard attempt < delays.count, isTransient(error) || resuming else {
                    throw error is Failure ? error : Failure.downloadFailed(explain(error))
                }
            }
            try await Task.sleep(nanoseconds: UInt64(delays[attempt] * 1_000_000_000))
            attempt += 1
        }
    }

    /// Downloads the archive to `destination` and checks it; a damaged file is fetched once more.
    static func fetch(_ plan: Plan, to destination: URL, session: URLSession, delays: [TimeInterval] = retryDelays) async throws {
        for _ in 0..<2 {
            let file = try await download(plan.archive, session: session, delays: delays)
            try? FileManager.default.removeItem(at: destination)
            try FileManager.default.moveItem(at: file, to: destination)
            if try sha256(ofFileAt: destination) == plan.sha256 { return }
        }
        throw Failure.checksumMismatch
    }

    /// Staging folders left behind by an update that was cut short.
    static func removeStaleStaging(in folder: URL = FileManager.default.temporaryDirectory, now: Date = Date()) {
        let contents = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for item in contents where item.lastPathComponent.hasPrefix("rota-update-") {
            guard let modified = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                  now.timeIntervalSince(modified) > 24 * 60 * 60 else { continue }
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// The zip is installable only with a full SHA-256 and an HTTPS URL on the manifest's host.
    static func plan(for manifest: ReleaseManifest, manifestURL: URL) -> Plan? {
        guard let zip = manifest.zip, let sha = zip.sha256?.lowercased(), sha.count == 64,
              sha.allSatisfy({ $0.isHexDigit }),
              let url = UpdatePolicy.downloadURL(for: zip.url, manifestURL: manifestURL) else { return nil }
        return Plan(archive: url, sha256: sha)
    }

    /// In-place replacement needs a `.app` bundle on a writable volume whose
    /// parent folder we can write to (e.g. /Applications), not a copy still
    /// running from a disk image or a build folder we should not touch.
    static func canReplace(bundleURL: URL, fileManager: FileManager = .default) -> Bool {
        let path = bundleURL.standardizedFileURL.path
        guard path.hasSuffix(".app"), !path.contains("/Volumes/"), !path.contains("/.Trash/") else { return false }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        if let readOnly = try? bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly, readOnly { return false }
        return fileManager.isWritableFile(atPath: bundleURL.deletingLastPathComponent().path)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Where the swap script leaves its reason when it could not replace the
    /// app; the reopened copy shows it once.
    static let swapFailureKey = "update.swapFailure"

    /// The script that waits for this process to exit, copies the new bundle
    /// beside the old one, checks that copy against `requirement` (the staged
    /// one could have changed while Rota was quitting), then swaps the two by
    /// renaming, so an interrupted copy never leaves a half-written app. On any
    /// failure the old copy stays in place, is reopened, and says why.
    static func swapScript(pid: Int32, staged: URL, target: URL, stagingDirectory: URL, requirement: String, defaultsDomain: String = "local.rota") -> String {
        let s = shellQuote(staged.path), t = shellQuote(target.path), d = shellQuote(stagingDirectory.path)
        return """
        #!/bin/sh
        new=\(t).new.$$
        old=\(t).previous.$$
        fail() {
          /bin/rm -rf "$new"
          /usr/bin/defaults write \(shellQuote(defaultsDomain)) \(swapFailureKey) "$1"
          /usr/bin/open \(t)
          /bin/rm -rf \(d)
          exit 1
        }
        n=0
        while /bin/kill -0 \(pid) 2>/dev/null; do
          n=$((n + 1)); [ $n -eq 150 ] && /bin/kill -TERM \(pid) 2>/dev/null
          [ $n -gt 250 ] && fail "Rota did not quit in time."
          /bin/sleep 0.2
        done
        /usr/bin/ditto \(s) "$new" || fail "The new version could not be copied. Check free disk space and that you can change the folder Rota is in."
        /usr/bin/codesign --verify --deep --strict --all-architectures -R=\(shellQuote(requirement)) "$new" || fail "The new version changed after it was checked, so it wasn't installed."
        /bin/mv \(t) "$old" || fail "macOS did not allow the installed copy to be moved."
        if ! /bin/mv "$new" \(t); then
          /bin/mv "$old" \(t)
          fail "macOS did not allow the new version to be put in place."
        fi
        /bin/rm -rf "$old"
        /usr/bin/open \(t)
        /bin/rm -rf \(d)

        """
    }

    static func sha256(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// The running code's designated requirement: identifier + the pinned signing certificate.
    static func requirementOfRunningCode() throws -> SecRequirement {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { throw Failure.signature("cannot identify the running code") }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { throw Failure.signature("cannot read the running code") }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess, let requirement else {
            throw Failure.signature("the running copy has no designated requirement")
        }
        return requirement
    }

    /// What an installed release must satisfy: the running copy's own requirement
    /// and exactly the version offered, so an older signed release is refused too.
    static func requirement(for manifest: ReleaseManifest) throws -> (compiled: SecRequirement, text: String) {
        var running: CFString?
        guard SecRequirementCopyString(try requirementOfRunningCode(), [], &running) == errSecSuccess, let running else {
            throw Failure.signature("the running copy's requirement is unreadable")
        }
        guard [manifest.version, manifest.build].allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && ($0.isNumber || $0.isLetter || $0 == "." || $0 == "-") } }) else {
            throw Failure.wrongBundle("unusual version \(manifest.identity)")
        }
        let text = "(\(running)) and info [CFBundleShortVersionString] = \"\(manifest.version)\" and info [CFBundleVersion] = \"\(manifest.build)\""
        var compiled: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess, let compiled else {
            throw Failure.signature("the release's requirement is not valid")
        }
        return (compiled, text)
    }

    /// How the running copy is signed: a Developer ID or Apple Development
    /// certificate issued by Apple, or the self-signed development identity.
    static func runningSigner() -> UpdatePolicy.Signer {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return .init(kind: "development") }
        func satisfies(_ text: String) -> Bool {
            var requirement: SecRequirement?
            guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
            return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
        }
        let kind = satisfies("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]")
            ? "developer-id"
            : satisfies("anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.1]") ? "apple-development" : "development"
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess else {
            return .init(kind: kind)
        }
        return .init(kind: kind, team: (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String)
    }

    static func verify(bundle: URL, satisfies requirement: SecRequirement) throws {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            throw Failure.signature("unreadable bundle")
        }
        let flags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures) | UInt32(kSecCSCheckNestedCode) | UInt32(kSecCSStrictValidate))
        var error: Unmanaged<CFError>?
        let status = SecStaticCodeCheckValidityWithErrors(staticCode, flags, requirement, &error)
        guard status == errSecSuccess else {
            _ = error?.takeRetainedValue()
            let detail = (SecCopyErrorMessageString(status, nil) as String?) ?? "OSStatus \(status)"
            throw Failure.signature(detail)
        }
    }

    static func run(_ executable: String, _ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // `waitUntilExit` can miss the exit on a Swift concurrency thread.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        try process.run()
        exited.wait()
        return process.terminationStatus
    }

    /// Downloads and stages the release; returns the staged bundle and its
    /// staging directory. Everything is verified before anything is replaced,
    /// and a failed attempt leaves nothing behind.
    static func stage(_ plan: Plan, manifest: ReleaseManifest, session: URLSession) async throws -> (app: URL, directory: URL) {
        let temporary = FileManager.default.temporaryDirectory
        try checkSpace(archiveSize: manifest.zip?.size, at: [temporary, Bundle.main.bundleURL.deletingLastPathComponent()])
        let directory = temporary.appendingPathComponent("rota-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            return (try await stage(plan, manifest: manifest, session: session, in: directory), directory)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func stage(_ plan: Plan, manifest: ReleaseManifest, session: URLSession, in directory: URL) async throws -> URL {
        let archive = directory.appendingPathComponent("Rota.zip")
        try await fetch(plan, to: archive, session: session)

        let unpacked = directory.appendingPathComponent("unpacked")
        guard try run("/usr/bin/ditto", ["-x", "-k", archive.path, unpacked.path]) == 0 else { throw Failure.archiveLayout }
        let apps = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first else { throw Failure.archiveLayout }

        guard let info = Bundle(url: app)?.infoDictionary else { throw Failure.wrongBundle("no Info.plist") }
        guard info["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier else {
            throw Failure.wrongBundle("bundle identifier \(info["CFBundleIdentifier"] ?? "?")")
        }
        guard info["CFBundleShortVersionString"] as? String == manifest.version,
              info["CFBundleVersion"] as? String == manifest.build else {
            throw Failure.wrongBundle("it is \(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?")), not \(manifest.identity)")
        }
        try verify(bundle: app, satisfies: try requirement(for: manifest).compiled)
        return app
    }

    /// Hands the swap to a detached shell and returns; the caller terminates the app.
    static func scheduleSwap(staged: URL, stagingDirectory: URL, target: URL, manifest: ReleaseManifest) throws {
        let text = swapScript(pid: ProcessInfo.processInfo.processIdentifier, staged: staged, target: target,
                              stagingDirectory: stagingDirectory, requirement: try requirement(for: manifest).text)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", text] // Not a file, which could be edited while it waits.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Failure.swapFailed(error.localizedDescription) }
    }
}

private extension Optional where Wrapped == Data {
    /// Continues from resume data when there is some, else starts the request.
    func asyncDownload(_ request: URLRequest, session: URLSession) async throws -> (URL, URLResponse) {
        if let self { return try await session.download(resumeFrom: self) }
        return try await session.download(for: request)
    }
}

/// Checks rotahud.com for a newer release shortly after launch, then
/// about once a day, and offers to download it. State is machine-local
/// (UserDefaults.standard), never part of synced settings.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()
    static let manifestURL = URL(string: "https://rotahud.com/latest.json")!
    static let downloadPageURL = URL(string: "https://rotahud.com/download/")!
    /// Posted by scripts/install-release.sh right after a release is
    /// published, so the developer's own Mac updates through this same
    /// updater instead of waiting for the daily check. userInfo
    /// ["install": "1"] installs without the prompt; the download is verified
    /// exactly as when the user clicks Install. Any local process could post
    /// it, which at worst installs the newest verified release early.
    static let checkRequest = Notification.Name("local.rota.checkForUpdates")

    /// The newest release when it is newer than this copy (known from the
    /// last successful check), so the menu-bar panel can offer it after
    /// "Later" or "Skip This Version".
    @Published private(set) var available: ReleaseManifest?
    /// An update is being downloaded and verified.
    @Published private(set) var installing = false

    private let defaults = UserDefaults.standard
    private let skippedKey = "update.skippedVersion"
    private let lastCheckKey = "update.lastCheck"
    /// Why the last check or install failed; scripts/install-release.sh reads it.
    private let lastErrorKey = "update.lastError"
    private var timer: Timer?
    private var checking = false

    private lazy var session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    /// The manifest session's 20 s resource timeout is too short for the archive.
    private lazy var downloadSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 10 * 60
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: configuration)
    }()

    /// `log show --predicate 'subsystem == "local.rota" && category == "update"'`
    private let log = Logger(subsystem: "local.rota", category: "update")
    private var requestObserver: NSObjectProtocol?

    /// Schedules the automatic checks. Safe to call more than once.
    func start() {
        guard timer == nil else { return }
        guard automaticChecksAllowed else {
            log.info("Update checks off for \(Bundle.main.bundleURL.path, privacy: .public)")
            return
        }
        UpdateInstall.removeStaleStaging()
        if let reason = defaults.string(forKey: UpdateInstall.swapFailureKey) {
            defaults.removeObject(forKey: UpdateInstall.swapFailureKey)
            defaults.set(reason, forKey: lastErrorKey)
            log.error("The last update was not installed: \(reason, privacy: .public)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.reportFailure("Rota wasn't updated", "\(reason) You're still on \(AppVersion.version).") { self?.checkNow() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkIfDue() }
        // Hourly wake-ups; a network request happens only when a day has passed.
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
        requestObserver = DistributedNotificationCenter.default().addObserver(forName: Self.checkRequest, object: nil, queue: .main) { [weak self] note in
            let install = (note.userInfo?["install"] as? String) == "1"
            Task { @MainActor in
                self?.log.notice("Update check requested (install without prompt: \(install, privacy: .public))")
                await self?.check(userInitiated: true, requested: true, installWithoutPrompt: install)
            }
        }
        log.notice("Update checks scheduled for \(AppVersion.version, privacy: .public) (\(AppVersion.build, privacy: .public))")
    }

    /// "Check for Updates…": always reports the outcome.
    func checkNow() {
        Task { await check(userInitiated: true) }
    }

    private var automaticChecksAllowed: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["ROTA_DISABLE_UPDATE_CHECK"] == nil
            && !ProcessInfo.processInfo.arguments.contains("--no-update-check")
            && Bundle.main.bundleIdentifier == "local.rota"
            && !UpdatePolicy.isDevelopmentCopy(Bundle.main.bundleURL)
    }

    private func checkIfDue() {
        guard UpdatePolicy.isDue(lastCheck: defaults.object(forKey: lastCheckKey) as? Date, now: Date()) else { return }
        Task { await check(userInitiated: false) }
    }

    /// `requested`: asked for by scripts/install-release.sh rather than the
    /// menu. It ignores "Skip This Version" like a manual check but stays
    /// silent when there is nothing to do.
    private func check(userInitiated: Bool, requested: Bool = false, installWithoutPrompt: Bool = false) async {
        guard !checking, !installing else { log.notice("Update check skipped: one is already running"); return }
        checking = true
        defer { checking = false }
        defaults.removeObject(forKey: lastErrorKey)
        let reportOutcome = userInitiated && !requested
        let manifest: ReleaseManifest
        do {
            manifest = try await fetchManifest()
        } catch {
            log.error("Update check failed: \(error.localizedDescription, privacy: .public)")
            let reason = UpdateInstall.explain(error)
            defaults.set(reason, forKey: lastErrorKey)
            // Automatic checks fail silently and retry on the next hourly wake-up.
            if reportOutcome { report("Couldn't check for updates", reason) }
            return
        }
        defaults.set(Date(), forKey: lastCheckKey)
        let decision = UpdatePolicy.decide(manifest, localVersion: AppVersion.version, localBuild: AppVersion.build,
                                           skippedIdentity: defaults.string(forKey: skippedKey),
                                           userInitiated: userInitiated, os: ProcessInfo.processInfo.operatingSystemVersion)
        available = decision == .prompt || decision == .skipped ? manifest : nil
        log.notice("Update check: latest \(manifest.identity, privacy: .public), this copy \(AppVersion.version, privacy: .public) (\(AppVersion.build, privacy: .public)): \(String(describing: decision), privacy: .public)")
        switch decision {
        case .upToDate:
            if reportOutcome { report("You're up to date", "Rota \(AppVersion.version) (\(AppVersion.build)) is the latest version.") }
        case .unsupportedOS:
            if reportOutcome { report("Update requires a newer macOS", "Rota \(manifest.version) requires macOS \(manifest.minimumOS ?? "") or later.") }
        case .skipped:
            return
        case .prompt:
            if installWithoutPrompt, let plan = installPlan(for: manifest) {
                await install(plan, manifest: manifest, silent: true)
            } else {
                prompt(manifest)
            }
        }
    }

    /// The in-place install plan, or nil when this copy must be replaced by
    /// hand (a disk image, a read-only folder, a development copy, or the
    /// one-time move to a Developer ID signature).
    private func installPlan(for manifest: ReleaseManifest) -> UpdateInstall.Plan? {
        guard UpdateInstall.canReplace(bundleURL: Bundle.main.bundleURL),
              !UpdatePolicy.isDevelopmentCopy(Bundle.main.bundleURL),
              !UpdatePolicy.needsManualInstall(releaseSigning: manifest.signing, releaseTeam: manifest.team,
                                               running: UpdateInstall.runningSigner()) else { return nil }
        return UpdateInstall.plan(for: manifest, manifestURL: Self.manifestURL)
    }

    private func fetchManifest() async throws -> ReleaseManifest {
        var request = URLRequest(url: Self.manifestURL)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Rota/\(AppVersion.version) (\(AppVersion.build))", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, data.count < 64 * 1024 else {
            throw URLError(.badServerResponse)
        }
        return try JSONDecoder().decode(ReleaseManifest.self, from: data)
    }

    private func prompt(_ manifest: ReleaseManifest) {
        let plan = installPlan(for: manifest)
        let signerChanges = UpdatePolicy.needsManualInstall(releaseSigning: manifest.signing, releaseTeam: manifest.team,
                                                            running: UpdateInstall.runningSigner())
        let alert = NSAlert()
        alert.messageText = "Rota \(manifest.version) is available"
        var text = "You have \(AppVersion.version) (\(AppVersion.build)). "
        if plan != nil {
            text += "Rota downloads the new version, verifies it, replaces this copy and reopens. Your settings and permissions are kept."
        } else if signerChanges {
            text += manifest.signing == "developer-id"
                ? "Rota is now signed by a verified developer and notarized by Apple. "
                : "Rota is now signed with a new certificate. "
            text += "Because the signature changes, install this one update by hand: download it, open the disk image and drag Rota to Applications, replacing this copy. macOS then asks you to allow Accessibility once more. Later updates install in place again."
        } else {
            text += "Download the new version, open it, and drag Rota to Applications to replace this one."
        }
        if let notes = UpdatePolicy.notesSummary(manifest.notes) { text += "\n\nWhat's new:\n\(notes)" }
        alert.informativeText = text
        alert.addButton(withTitle: plan != nil ? "Install and Relaunch" : "Download")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            defaults.removeObject(forKey: skippedKey)
            if let plan {
                Task { await install(plan, manifest: manifest) }
            } else {
                NSWorkspace.shared.open(UpdatePolicy.downloadURL(for: manifest, manifestURL: Self.manifestURL) ?? Self.downloadPageURL)
            }
        case .alertThirdButtonReturn:
            defaults.set(manifest.identity, forKey: skippedKey)
        default:
            break
        }
    }

    /// `silent`: the requesting script reads the failure and installs directly,
    /// so no alert blocks the app from quitting.
    private func install(_ plan: UpdateInstall.Plan, manifest: ReleaseManifest, silent: Bool = false) async {
        guard !installing else { return }
        installing = true
        do {
            log.notice("Installing \(manifest.identity, privacy: .public) from \(plan.archive.absoluteString, privacy: .public)")
            let staged = try await UpdateInstall.stage(plan, manifest: manifest, session: downloadSession)
            try UpdateInstall.scheduleSwap(staged: staged.app, stagingDirectory: staged.directory, target: Bundle.main.bundleURL, manifest: manifest)
            log.notice("Update verified; quitting so the swap can run")
            NSApp.terminate(nil)
        } catch {
            installing = false
            let reason = UpdateInstall.explain(error)
            log.error("Update install failed: \(reason, privacy: .public)")
            defaults.set(reason, forKey: lastErrorKey)
            guard !silent else { return }
            reportFailure("Couldn't install Rota \(manifest.version)", "\(reason)\n\nThis copy of Rota hasn't changed.") { [weak self] in
                Task { await self?.install(plan, manifest: manifest) }
            }
        }
    }

    private func reportFailure(_ title: String, _ message: String, retry: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "Try Again")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Open Download Page")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: retry()
        case .alertThirdButtonReturn: NSWorkspace.shared.open(Self.downloadPageURL)
        default: break
        }
    }

    private func report(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
