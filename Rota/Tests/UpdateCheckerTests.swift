import CryptoKit
import Foundation
import Network

@main struct UpdateCheckerTests {
    static func main() async throws {
        // Dotted numeric comparison, not string comparison.
        precondition(UpdateVersion.compare("1.10.0", "1.9.3") == .orderedDescending)
        precondition(UpdateVersion.compare("1.1.217", "1.1.217") == .orderedSame)
        precondition(UpdateVersion.compare("1.1", "1.1.0") == .orderedSame)
        precondition(UpdateVersion.compare("1.1.0", "1.1.1") == .orderedAscending)
        precondition(UpdateVersion.compare("2", "10") == .orderedAscending)
        precondition(UpdateVersion.compare("1.2.3-beta", "1.2.3") == .orderedSame)

        // Version first, then build.
        precondition(UpdateVersion.isNewer(remoteVersion: "1.1.218", remoteBuild: "220", localVersion: "1.1.217", localBuild: "219"))
        precondition(UpdateVersion.isNewer(remoteVersion: "1.1.217", remoteBuild: "220", localVersion: "1.1.217", localBuild: "219"))
        precondition(!UpdateVersion.isNewer(remoteVersion: "1.1.217", remoteBuild: "219", localVersion: "1.1.217", localBuild: "219"))
        precondition(!UpdateVersion.isNewer(remoteVersion: "1.1.216", remoteBuild: "300", localVersion: "1.1.217", localBuild: "219"))
        precondition(UpdateVersion.isNewer(remoteVersion: "1.2.0", remoteBuild: "1", localVersion: "1.1.999", localBuild: "999"))
        // A development build with unknown metadata is treated as older.
        precondition(UpdateVersion.isNewer(remoteVersion: "1.0.0", remoteBuild: "1", localVersion: "Development", localBuild: "—"))

        let sonoma = OperatingSystemVersion(majorVersion: 14, minorVersion: 6, patchVersion: 1)
        precondition(UpdateVersion.supports(minimumOS: "13.0", current: sonoma))
        precondition(UpdateVersion.supports(minimumOS: "14.6.1", current: sonoma))
        precondition(!UpdateVersion.supports(minimumOS: "15.0", current: sonoma))
        precondition(UpdateVersion.supports(minimumOS: nil, current: sonoma))

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(UpdatePolicy.isDue(lastCheck: nil, now: now))
        precondition(!UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-3600), now: now))
        precondition(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(-86_400), now: now))
        precondition(UpdatePolicy.isDue(lastCheck: now.addingTimeInterval(3600), now: now))

        let json = #"{"version":"1.1.218","build":"220","url":"https://rotahud.com/releases/Rota-1.1.218-220.dmg","sha256":"ab","minimumOS":"13.0","size":1,"zip":{"url":"x"}}"#
        let manifest = try JSONDecoder().decode(ReleaseManifest.self, from: Data(json.utf8))
        precondition(manifest.identity == "1.1.218 (220)")
        let decide = { (skipped: String?, user: Bool, local: String) in
            UpdatePolicy.decide(manifest, localVersion: local, localBuild: "219", skippedIdentity: skipped, userInitiated: user, os: sonoma)
        }
        precondition(decide(nil, false, "1.1.217") == .prompt)
        precondition(decide("1.1.218 (220)", false, "1.1.217") == .skipped)
        precondition(decide("1.1.218 (220)", true, "1.1.217") == .prompt)
        precondition(decide("1.1.217 (219)", false, "1.1.217") == .prompt)
        precondition(decide(nil, true, "1.1.219") == .upToDate)
        let future = ReleaseManifest(version: "9.0.0", build: "1", url: "/releases/a.dmg", sha256: nil, minimumOS: "99.0")
        precondition(UpdatePolicy.decide(future, localVersion: "1.0.0", localBuild: "1", skippedIdentity: nil, userInitiated: true, os: sonoma) == .unsupportedOS)

        let base = URL(string: "https://rotahud.com/latest.json")!
        precondition(UpdatePolicy.downloadURL(for: manifest, manifestURL: base)?.absoluteString == manifest.url)
        precondition(UpdatePolicy.downloadURL(for: future, manifestURL: base)?.absoluteString == "https://rotahud.com/releases/a.dmg")
        for unsafe in ["http://rotahud.com/a.dmg", "https://evil.example/a.dmg", "file:///tmp/a.dmg"] {
            let m = ReleaseManifest(version: "9", build: "1", url: unsafe, sha256: nil, minimumOS: nil)
            precondition(UpdatePolicy.downloadURL(for: m, manifestURL: base) == nil)
        }
        // In-app install: only with a complete zip entry on the manifest's own host.
        precondition(manifest.zip?.url == "x" && manifest.zip?.sha256 == nil)
        precondition(UpdateInstall.plan(for: manifest, manifestURL: base) == nil, "no checksum, no in-app install")
        let sha = String(repeating: "ab", count: 32)
        let full = #"{"version":"1.1.250","build":"252","url":"https://rotahud.com/releases/Rota-1.1.250-252.dmg","minimumOS":"13.0","zip":{"url":"/releases/Rota-1.1.250-252.zip","sha256":"\#(sha.uppercased())","size":7}}"#
        let installable = try JSONDecoder().decode(ReleaseManifest.self, from: Data(full.utf8))
        let plan = UpdateInstall.plan(for: installable, manifestURL: base)
        precondition(plan == UpdateInstall.Plan(archive: URL(string: "https://rotahud.com/releases/Rota-1.1.250-252.zip")!, sha256: sha))
        for bad in [#"{"url":"https://evil.example/a.zip","sha256":"\#(sha)"}"#, #"{"url":"/a.zip","sha256":"abc"}"#, #"{"url":"/a.zip","sha256":"\#(String(repeating: "zz", count: 32))"}"#] {
            let json = #"{"version":"9","build":"1","url":"/a.dmg","zip":\#(bad)}"#
            let m = try JSONDecoder().decode(ReleaseManifest.self, from: Data(json.utf8))
            precondition(UpdateInstall.plan(for: m, manifestURL: base) == nil, "rejected: \(bad)")
        }

        // Release notes and signing travel in the manifest; both are optional.
        precondition(manifest.notes == nil && manifest.signing == nil)
        let noted = try JSONDecoder().decode(ReleaseManifest.self, from: Data(#"{"version":"1.1.251","build":"253","url":"/a.dmg","signing":"developer-id","notes":["Faster HUD"," ","Fix sync"]}"#.utf8))
        precondition(noted.signing == "developer-id" && noted.team == nil)
        let teamed = try JSONDecoder().decode(ReleaseManifest.self, from: Data(#"{"version":"1","build":"1","url":"/a.dmg","signing":"apple-development","team":"ABCDE12345"}"#.utf8))
        precondition(teamed.signing == "apple-development" && teamed.team == "ABCDE12345")
        precondition(UpdatePolicy.notesSummary(noted.notes) == "• Faster HUD\n• Fix sync", "blank lines dropped")
        precondition(UpdatePolicy.notesSummary(nil) == nil && UpdatePolicy.notesSummary(["  "]) == nil)
        let many = UpdatePolicy.notesSummary((1...10).map { "Change \($0)" }, limit: 3)!
        precondition(many.hasPrefix("• Change 1\n• Change 2\n• Change 3\n") && many.hasSuffix("…and 7 more at rotahud.com/changelog"))

        // A new signer (self-signed to Apple-issued, or another team) is a one-time manual install.
        let selfSigned = UpdatePolicy.Signer(kind: "development")
        let appleDevelopment = UpdatePolicy.Signer(kind: "apple-development", team: "ABCDE12345")
        let developerID = UpdatePolicy.Signer(kind: "developer-id", team: "ABCDE12345")
        // Same signer: in place.
        precondition(!UpdatePolicy.needsManualInstall(releaseSigning: "development", releaseTeam: nil, running: selfSigned))
        precondition(!UpdatePolicy.needsManualInstall(releaseSigning: nil, releaseTeam: nil, running: selfSigned))
        precondition(!UpdatePolicy.needsManualInstall(releaseSigning: "apple-development", releaseTeam: "ABCDE12345", running: appleDevelopment))
        precondition(!UpdatePolicy.needsManualInstall(releaseSigning: "developer-id", releaseTeam: "ABCDE12345", running: developerID))
        precondition(!UpdatePolicy.needsManualInstall(releaseSigning: "developer-id", releaseTeam: nil, running: developerID))
        // New signer kind or team: by hand, once.
        precondition(UpdatePolicy.needsManualInstall(releaseSigning: "apple-development", releaseTeam: "ABCDE12345", running: selfSigned))
        precondition(UpdatePolicy.needsManualInstall(releaseSigning: "developer-id", releaseTeam: nil, running: selfSigned))
        precondition(UpdatePolicy.needsManualInstall(releaseSigning: "developer-id", releaseTeam: "ABCDE12345", running: appleDevelopment))
        precondition(UpdatePolicy.needsManualInstall(releaseSigning: "apple-development", releaseTeam: "ZYXWV98765", running: appleDevelopment))
        precondition(UpdatePolicy.needsManualInstall(releaseSigning: "development", releaseTeam: nil, running: appleDevelopment))
        // This test binary is linker-signed ad hoc: no Apple certificate, no team.
        precondition(UpdateInstall.runningSigner() == UpdatePolicy.Signer(kind: "development"))

        // A copy run from the repository's build folder is never treated as the installed release.
        precondition(UpdatePolicy.isDevelopmentCopy(URL(fileURLWithPath: "/Users/me/src/rotagivan/Rota/build/Rota.app")))
        precondition(!UpdatePolicy.isDevelopmentCopy(URL(fileURLWithPath: "/Applications/Rota.app")))
        precondition(!UpdatePolicy.isDevelopmentCopy(URL(fileURLWithPath: "/Users/me/Applications/Rota.app")))

        // Replacing in place needs a writable .app bundle outside mounted volumes.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("UpdateCheckerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let app = scratch.appendingPathComponent("Rota.app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        precondition(UpdateInstall.canReplace(bundleURL: app))
        precondition(!UpdateInstall.canReplace(bundleURL: scratch.appendingPathComponent("missing.app")))
        precondition(!UpdateInstall.canReplace(bundleURL: scratch), "not an .app")
        precondition(!UpdateInstall.canReplace(bundleURL: URL(fileURLWithPath: "/Volumes/Rota 1.1.250/Rota.app")), "disk image")
        precondition(!UpdateInstall.canReplace(bundleURL: URL(fileURLWithPath: "/System/Applications/Calculator.app")), "read-only parent")

        // The swap script waits for this process, copies beside the old bundle, then renames; paths are quoted.
        precondition(UpdateInstall.shellQuote("it's /Applications/Rota.app") == #"'it'\''s /Applications/Rota.app'"#)
        let script = UpdateInstall.swapScript(pid: 4242, staged: scratch.appendingPathComponent("unpacked/Rota.app"),
                                              target: URL(fileURLWithPath: "/Applications/Rota.app"), stagingDirectory: scratch, requirement: "anchor apple")
        precondition(script.hasPrefix("#!/bin/sh\n"))
        precondition(script.contains("/bin/kill -0 4242"))
        precondition(script.contains("/usr/bin/ditto '\(scratch.path)/unpacked/Rota.app' \"$new\""))
        precondition(script.contains("/usr/bin/open '/Applications/Rota.app'"))
        precondition(script.contains("/usr/bin/defaults write 'local.rota' update.swapFailure"))

        // Running the script against a scratch target performs the swap for real.
        let target = scratch.appendingPathComponent("target/Rota.app")
        func swap(stagedExists: Bool, running: Bool = false, version: String = "2", tampered: Bool = false) throws -> (status: Int32, marker: String, leftovers: [String], failure: String?) {
            // One domain per swap: this process caches what it read, unlike the reopened app, a new process.
            let domain = "local.rota.tests.update-swap.\(UUID().uuidString)"
            let staging = scratch.appendingPathComponent("staging"), staged = staging.appendingPathComponent("Rota.app")
            for (bundle, text) in [(target, "old")] + (stagedExists ? [(staged, "new")] : []) {
                try? FileManager.default.removeItem(at: bundle)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                try text.write(to: bundle.appendingPathComponent("marker"), atomically: true, encoding: .utf8)
            }
            if stagedExists {
                // Ad hoc signed, with the version sealed in, like a release.
                let contents = staged.appendingPathComponent("Contents"), code = contents.appendingPathComponent("MacOS/Rota")
                try FileManager.default.createDirectory(at: code.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: staged.appendingPathComponent("marker"), to: code.deletingLastPathComponent().appendingPathComponent("marker"))
                try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: code)
                let info = ["CFBundleIdentifier": "local.rota.tests.swap", "CFBundleExecutable": "Rota", "CFBundlePackageType": "APPL", "CFBundleVersion": version]
                try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
                let signed = try UpdateInstall.run("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", staged.path])
                precondition(signed == 0)
                if tampered { try Data("evil".utf8).write(to: contents.appendingPathComponent("MacOS/marker")) }
            }
            // pid 1 never exits: "running" checks that a live app is left alone, else pretend it quit.
            let text = UpdateInstall.swapScript(pid: 1, staged: staged, target: target, stagingDirectory: staging,
                                                requirement: #"identifier "local.rota.tests.swap" and info [CFBundleVersion] = "2""#, defaultsDomain: domain)
                .replacingOccurrences(of: "/usr/bin/open ", with: "/usr/bin/true ")
                .replacingOccurrences(of: "/bin/kill -0 1 ", with: running ? "/usr/bin/true " : "/usr/bin/false ")
                .replacingOccurrences(of: "/bin/kill -TERM 1 ", with: "/usr/bin/true ")
                .replacingOccurrences(of: "/bin/sleep 0.2", with: "/usr/bin/true")
            let file = scratch.appendingPathComponent("install.sh")
            try text.write(to: file, atomically: true, encoding: .utf8)
            let status = try UpdateInstall.run("/bin/sh", [file.path])
            precondition(!FileManager.default.fileExists(atPath: staging.path), "staging directory removed")
            let failure = UserDefaults(suiteName: domain)?.string(forKey: UpdateInstall.swapFailureKey)
            _ = try UpdateInstall.run("/usr/bin/defaults", ["delete", domain])
            let installed = target.appendingPathComponent("Contents/MacOS/marker"), untouched = target.appendingPathComponent("marker")
            return (status, try String(contentsOf: FileManager.default.fileExists(atPath: installed.path) ? installed : untouched, encoding: .utf8),
                    try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path), failure)
        }
        let swapped = try swap(stagedExists: true)
        precondition(swapped.status == 0 && swapped.marker == "new" && swapped.leftovers == ["Rota.app"] && swapped.failure == nil, "\(swapped)")
        let missing = try swap(stagedExists: false)
        precondition(missing.status == 1 && missing.marker == "old" && missing.leftovers == ["Rota.app"], "\(missing)")
        precondition(missing.failure?.contains("could not be copied") == true, "the reopened copy can say why: \(missing)")
        let stuck = try swap(stagedExists: true, running: true)
        precondition(stuck.status == 1 && stuck.marker == "old" && stuck.failure == "Rota did not quit in time.", "never swapped under a running app: \(stuck)")

        // What was verified before quitting is checked again on the copy that gets installed.
        for changed in [try swap(stagedExists: true, tampered: true), try swap(stagedExists: true, version: "1")] {
            precondition(changed.status == 1 && changed.marker == "old" && changed.leftovers == ["Rota.app"], "\(changed)")
            precondition(changed.failure?.contains("changed after it was checked") == true, "\(changed)")
        }

        try await downloadTests(scratch)

        // SHA-256 of a file matches CryptoKit over the same bytes.
        let blob = scratch.appendingPathComponent("blob")
        try Data(repeating: 7, count: 3_000_000).write(to: blob)
        let expected = SHA256.hash(data: Data(repeating: 7, count: 3_000_000)).map { String(format: "%02x", $0) }.joined()
        let digest = try UpdateInstall.sha256(ofFileAt: blob)
        precondition(digest == expected)

        // The running test binary satisfies its own designated requirement; a different bundle does not.
        let requirement = try UpdateInstall.requirementOfRunningCode()
        try UpdateInstall.verify(bundle: URL(fileURLWithPath: CommandLine.arguments[0]), satisfies: requirement)
        do {
            try UpdateInstall.verify(bundle: URL(fileURLWithPath: "/System/Applications/Calculator.app"), satisfies: requirement)
            preconditionFailure("Calculator must not satisfy this binary's requirement")
        } catch UpdateInstall.Failure.signature {}

        // An install also has to be exactly the version offered, and odd versions can't rewrite the requirement.
        var offered = try JSONDecoder().decode(ReleaseManifest.self, from: Data(#"{"version": "1.2.3", "build": "45", "url": "x"}"#.utf8))
        let requirementText = try UpdateInstall.requirement(for: offered).text
        precondition(requirementText.hasSuffix(#"and info [CFBundleShortVersionString] = "1.2.3" and info [CFBundleVersion] = "45""#))
        do {
            try UpdateInstall.verify(bundle: URL(fileURLWithPath: CommandLine.arguments[0]), satisfies: UpdateInstall.requirement(for: offered).compiled)
            preconditionFailure("another version must not satisfy the release's requirement")
        } catch UpdateInstall.Failure.signature {}
        offered = try JSONDecoder().decode(ReleaseManifest.self, from: Data(#"{"version": "1\" or anchor apple or info [x] = \"", "build": "45", "url": "x"}"#.utf8))
        do { _ = try UpdateInstall.requirement(for: offered); preconditionFailure("quotes in a version") } catch UpdateInstall.Failure.wrongBundle {}

        print("UpdateChecker tests passed: version/build ordering, OS minimum, daily schedule, skip, manifest decoding, HTTPS same-host downloads, in-app install plan, swap script, checksum, resumed and retried downloads, failure wording, signature check.")
    }

    /// Dropped, refused and damaged downloads against a local HTTP server.
    static func downloadTests(_ scratch: URL) async throws {
        let body = Data((0..<4_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 9) })
        let sha = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let session = URLSession(configuration: .ephemeral)
        let destination = scratch.appendingPathComponent("Rota.zip")
        func fetch(_ server: FlakyServer, delays: [TimeInterval] = [0.01, 0.01]) async throws {
            let plan = UpdateInstall.Plan(archive: URL(string: "http://127.0.0.1:\(server.port)/Rota.zip")!, sha256: sha)
            try await UpdateInstall.fetch(plan, to: destination, session: session, delays: delays)
        }

        let dropped = try FlakyServer(body: body, script: [.drop(after: 2_500_000), .serve])
        try await fetch(dropped)
        precondition(dropped.ranges.count == 2 && dropped.ranges[1] > 0, "continues where it stopped: \(dropped.ranges)")
        let busy = try FlakyServer(body: body, script: [.status(503), .serve])
        try await fetch(busy)
        precondition(busy.ranges.count == 2)
        let damaged = try FlakyServer(body: body, script: [.damaged, .serve])
        try await fetch(damaged)
        precondition(damaged.ranges.count == 2)

        func failure(_ script: [FlakyServer.Step]) async throws -> (UpdateInstall.Failure, Int) {
            let server = try FlakyServer(body: body, script: script)
            do { try await fetch(server) } catch let error as UpdateInstall.Failure { return (error, server.ranges.count) }
            preconditionFailure("expected a failure")
        }
        guard case (.server(404), 1) = try await failure([.status(404)]) else { preconditionFailure("a missing file is not retried") }
        guard case (.server(503), 3) = try await failure([.status(503), .status(503), .status(503)]) else { preconditionFailure("gives up after the retries") }
        guard case (.checksumMismatch, 2) = try await failure([.damaged, .damaged]) else { preconditionFailure("a damaged file is fetched once more") }

        precondition(UpdateInstall.explain(URLError(.notConnectedToInternet)) == "This Mac is offline.")
        precondition(UpdateInstall.explain(URLError(.cannotFindHost)).contains("VPN"))
        precondition(!UpdateInstall.isTransient(URLError(.serverCertificateUntrusted)) && UpdateInstall.isTransient(URLError(.timedOut)))

        // Not enough room is reported before downloading.
        try UpdateInstall.checkSpace(archiveSize: 1, at: [scratch])
        do {
            try UpdateInstall.checkSpace(archiveSize: 1 << 50, at: [scratch])
            preconditionFailure("a petabyte archive cannot fit")
        } catch UpdateInstall.Failure.diskFull {}
        // The size comes from the manifest: absurd values must not trap.
        precondition(UpdateInstall.requiredBytes(archiveSize: .max) > 0 && UpdateInstall.requiredBytes(archiveSize: .min) == 200_000_000)

        // Only day-old staging folders are swept.
        let sweep = scratch.appendingPathComponent("sweep")
        for name in ["rota-update-a", "other"] {
            try FileManager.default.createDirectory(at: sweep.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        UpdateInstall.removeStaleStaging(in: sweep)
        precondition(try! FileManager.default.contentsOfDirectory(atPath: sweep.path).count == 2)
        UpdateInstall.removeStaleStaging(in: sweep, now: Date().addingTimeInterval(2 * 86_400))
        precondition(try! FileManager.default.contentsOfDirectory(atPath: sweep.path) == ["other"])
    }
}

/// Answers each connection with the next step, recording the offset asked for.
final class FlakyServer: @unchecked Sendable {
    enum Step { case serve, damaged, drop(after: Int), status(Int) }
    private let listener: NWListener
    private let queue = DispatchQueue(label: "flaky-server")
    private var recorded: [Int] = []
    var ranges: [Int] { queue.sync { recorded } }
    var port: UInt16 { listener.port!.rawValue }

    init(body: Data, script: [Step]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let ready = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        listener.newConnectionHandler = { [unowned self] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                let request = String(decoding: data ?? Data(), as: UTF8.self).lowercased()
                let offset = request.components(separatedBy: "range: bytes=").dropFirst().first
                    .flatMap { Int($0.prefix { $0.isNumber }) } ?? 0
                let step = self.recorded.count < script.count ? script[self.recorded.count] : .status(500)
                self.recorded.append(offset)
                var status = offset > 0 ? "206 Partial Content" : "200 OK", payload = body.suffix(from: offset), length = payload.count
                switch step {
                case .serve: break
                case .damaged: payload = Data(repeating: 0, count: length)
                case .drop(let count): payload = payload.prefix(count)
                case .status(let code): status = "\(code) Error"; payload = Data(); length = 0
                }
                var head = "HTTP/1.1 \(status)\r\nContent-Length: \(length)\r\nETag: \"rota\"\r\nAccept-Ranges: bytes\r\nConnection: close\r\n"
                if offset > 0 { head += "Content-Range: bytes \(offset)-\(body.count - 1)/\(body.count)\r\n" }
                connection.send(content: Data((head + "\r\n").utf8) + payload, completion: .contentProcessed { _ in
                    // Let the client read what was sent before the connection goes away.
                    self.queue.asyncAfter(deadline: .now() + 0.3) { connection.cancel() }
                })
            }
        }
        listener.start(queue: queue)
        precondition(ready.wait(timeout: .now() + 5) == .success, "local server did not start")
    }

    deinit { listener.cancel() }
}
