import Foundation

/// All URLs are intercepted, including unexpected hosts; no socket is opened.
private final class VoiceFixtureProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var requests: [URLRequest] = []
    private static var held: VoiceFixtureProtocol?
    private static var stops = 0
    private static var holdNumber: Int?
    private static var status = 200, drops = 0
    static func answer(status: Int = 200, drops: Int = 0) { lock.lock(); self.status = status; self.drops = drops; lock.unlock() }
    static func reset(hold: Int? = nil) {
        lock.lock(); defer { lock.unlock() }
        requests = []; held = nil; stops = 0; holdNumber = hold
    }
    static func snapshot() -> ([URLRequest], Int) {
        lock.lock(); defer { lock.unlock() }; return (requests, stops)
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.url?.host == "openrouter.ai", "Unexpected destination intercepted")
        let payload: [String: Any]
        do { payload = try Self.payload(request) }
        catch { client?.urlProtocol(self, didFailWithError: error); return }
        var recorded = request
        recorded.httpBody = try! JSONSerialization.data(withJSONObject: payload)
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer offline-fixture-not-a-credential")
        precondition(request.httpMethod == "POST")
        Self.lock.lock()
        Self.requests.append(recorded)
        let hold = Self.requests.count == Self.holdNumber
        if hold { Self.held = self }
        let status = Self.status, drop = Self.drops > 0
        if drop { Self.drops -= 1 }
        Self.lock.unlock()
        if drop { client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost)); return }
        if hold { return }
        do {
            let body: Data
            if request.url!.path.hasSuffix("transcriptions") {
                precondition(payload["model"] as? String == "x-ai/grok-stt-1.0")
                let audio = payload["input_audio"] as! [String: Any]
                precondition(audio["format"] as? String == "wav")
                precondition(Data(base64Encoded: audio["data"] as! String) != nil)
                precondition(payload["response_format"] as? String == "json")
                body = Data(#"{"text":"fixture command"}"#.utf8)
            } else {
                let questions = payload["questions"] as! [String: Any]
                let question = questions["action"] as! [String: Any]
                let criteria = question["criteria"] as! [String: Any]
                precondition(payload["model"] as? String == "typesafe/jev-1.13")
                precondition(criteria.count <= 255 && criteria["none"] != nil)
                let winner = criteria.keys.filter { $0 != "none" }.sorted().first!
                let probabilities = Dictionary(uniqueKeysWithValues: criteria.keys.map { ($0, $0 == winner ? 1.0 : 0.0) })
                body = try JSONSerialization.data(withJSONObject: ["answers": ["action": ["type": "choice", "choice": winner,
                    "confidence": 1.0, "probabilities": probabilities]]])
            }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {
        Self.lock.lock(); Self.stops += 1
        if Self.held === self { Self.held = nil }
        Self.lock.unlock()
    }
    static func payload(_ request: URLRequest) throws -> [String: Any] {
        let data: Data
        if let body = request.httpBody { data = body }
        else if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var collected = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }; collected.append(contentsOf: buffer.prefix(count))
            }
            data = collected
        } else { preconditionFailure("Missing request body") }
        return try JSONSerialization.jsonObject(with: data) as! [String: Any]
    }
}

private func transportEventually(_ condition: () -> Bool) async {
    for _ in 0..<500 {
        if condition() { return }
        try? await Task.sleep(nanoseconds: 2_000_000)
    }
    preconditionFailure("Offline transport fixture did not reach expected state")
}

@main struct VoiceTransportTests {
    static func cloud() -> OpenRouterVoiceCloud {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [VoiceFixtureProtocol.self]
        return OpenRouterVoiceCloud(key: "offline-fixture-not-a-credential", session: OpenRouterVoiceCloud.makeSession(configuration))
    }
    static func localMatching() {
        func action(_ title: String, app: Bool = true, words: [[String]] = [], enabled: Bool = true) -> VoiceRegisteredAction {
            VoiceRegisteredAction(action: app ? .openApp(bundleID: "fixture." + title, name: title) : .media(.mute),
                detail: "Fixture", actionName: app ? nil : title, keywordSets: words, enabled: enabled)
        }
        let slack = action("Slack", words: [["team chat", "messages"]]), cafe = action("Café-Pro")
        let mute = action("Mute", app: false), stop = action("Stop", app: false)
        let catalog = [slack, cafe, mute, stop, action("Hidden", enabled: false)]
        for (spoken, expected) in [("Open Slack.", slack), ("slack", slack), ("Please launch Slack", slack), ("switch to slack please", slack),
            ("Team chat", slack), ("open cafe pro", cafe), ("mute", mute)] {
            precondition(VoiceLocalMatcher.match(spoken, catalog: catalog)?.matches.map(\.id) == [expected.id], "Must match locally: \(spoken)")
        }
        for spoken in ["", "open", "open slack settings", "don't open Slack", "stop", "cancel", "hidden", "launch mute"] {
            precondition(VoiceLocalMatcher.match(spoken, catalog: catalog) == nil, "Must be left to Jev: \(spoken)")
        }
        precondition(VoiceLocalMatcher.match("mute", catalog: [mute, action("Mute")]) == nil, "Two exact names are ambiguous")
        let large = (0..<1000).map { action("Fixture \($0)") }
        let started = Date()
        for _ in 0..<20 { precondition(VoiceLocalMatcher.match("nothing like it", catalog: large) == nil) }
        print("Local match over 1000 actions: \(Date().timeIntervalSince(started) * 50) ms")
    }
    static func main() async throws {
        localMatching()
        VoiceFixtureProtocol.reset(hold: 1)
        let client = cloud()
        let first = Task { try await client.transcribe(Data([1, 2])) }
        await transportEventually { VoiceFixtureProtocol.snapshot().0.count == 1 }
        do { _ = try await client.transcribe(Data([9])); preconditionFailure("Overlapping transport admitted") }
        catch { precondition((error as? VoiceError)?.errorDescription?.contains("still stopping") == true) }
        precondition(VoiceFixtureProtocol.snapshot().0.count == 1)
        client.cancelRequests()
        do { _ = try await first.value; preconditionFailure("Cancelled request succeeded") } catch {}
        // The URLProtocol acknowledges stopLoading on its own thread; give it a moment.
        await transportEventually { VoiceFixtureProtocol.snapshot().1 >= 1 }
        precondition(VoiceFixtureProtocol.snapshot().1 >= 1,
            "Admitted call completion must follow URLProtocol cancellation acknowledgement")
        let finalText = try await client.transcribe(Data([3, 4]))
        precondition(finalText == "fixture command", "Cancel must preserve session for final upload")
        let countBeforeClose = VoiceFixtureProtocol.snapshot().0.count
        client.close()
        do { _ = try await client.transcribe(Data()); preconditionFailure("Closed client accepted work") } catch {}
        precondition(VoiceFixtureProtocol.snapshot().0.count == countBeforeClose)

        let next = URLSessionConfiguration.ephemeral
        next.protocolClasses = [VoiceFixtureProtocol.self]
        let pool = OpenRouterVoiceCloud.makeSession(next)
        let earlier = OpenRouterVoiceCloud(key: "offline-fixture-not-a-credential", session: pool)
        earlier.close()
        let later = OpenRouterVoiceCloud(key: "offline-fixture-not-a-credential", session: pool)
        VoiceFixtureProtocol.reset(); VoiceFixtureProtocol.answer(drops: 1)
        let recovered = try await later.transcribe(Data([1]))
        precondition(recovered == "fixture command" && VoiceFixtureProtocol.snapshot().0.count == 2,
            "Closing one client must keep the shared pool usable, and a dropped idle connection must be retried once")
        VoiceFixtureProtocol.reset(); VoiceFixtureProtocol.answer(drops: 2)
        do { _ = try await later.transcribe(Data([1])); preconditionFailure("Repeated drops must fail") }
        catch { precondition(VoiceError.describe(error, fallback: "").contains("Could not reach")) }
        for (status, expected) in [(401, "rejected the API key"), (402, "out of credits"), (429, "limiting"), (503, "having trouble")] {
            VoiceFixtureProtocol.answer(status: status)
            do { _ = try await later.transcribe(Data([1])); preconditionFailure("HTTP \(status) must fail") }
            catch { precondition(VoiceError.describe(error, fallback: "").contains(expected)) }
        }
        VoiceFixtureProtocol.answer()

        let catalog = (0..<300).map { index in
            VoiceRegisteredAction(action: .openApp(bundleID: "fixture.app.\(index)", name: "Fixture \(index)"), detail: "Offline fixture")
        }
        VoiceFixtureProtocol.reset()
        let privateMarker = "PRIVATE_INTENTION_NEVER_SENT_72E1"
        try TemporaryIntentionStore.shared.set(text: privateMarker)
        let batches = cloud()
        let result = try await batches.classify("fixture", catalog: catalog)
        precondition(result.shortlisted)
        let requests = VoiceFixtureProtocol.snapshot().0
        precondition(requests.count == 3, "Two batches plus one finalists decision expected")
        for request in requests {
            let payload = try VoiceFixtureProtocol.payload(request)
            precondition(Set((payload["state"] as! [String: Any]).keys) == ["transcript"],
                "Private intention must never add remote state fields, including finalist batches")
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            precondition(!String(decoding: bytes, as: UTF8.self).contains(privateMarker))
        }
        TemporaryIntentionStore.shared.clear()
        var seen = Set<String>()
        for request in requests.prefix(2) {
            let payload = try VoiceFixtureProtocol.payload(request)
            let question = (payload["questions"] as! [String: Any])["action"] as! [String: Any]
            let criteria = question["criteria"] as! [String: Any]
            seen.formUnion(criteria.keys.filter { $0 != "none" })
        }
        precondition(seen == Set(catalog.map(\.id)), "Every registered ID must participate")
        batches.close()

        VoiceFixtureProtocol.reset(hold: 2)
        let cancelledBatches = cloud()
        let classification = Task { try await cancelledBatches.classify("fixture", catalog: catalog) }
        await transportEventually { VoiceFixtureProtocol.snapshot().0.count == 2 }
        let stopsBeforeCancellation = VoiceFixtureProtocol.snapshot().1
        classification.cancel()
        do { _ = try await classification.value; preconditionFailure("Cancelled batches succeeded") } catch {}
        precondition(VoiceFixtureProtocol.snapshot().1 > stopsBeforeCancellation,
            "Held second batch must acknowledge cancellation, not merely a prior completed request")
        precondition(VoiceFixtureProtocol.snapshot().0.count == 2, "Cancellation must suppress finalists request")
        cancelledBatches.close()
        // Holding the first batch must not hold back the second.
        VoiceFixtureProtocol.reset(hold: 1)
        let parallel = cloud()
        let parallelBatches = Task { try await parallel.classify("fixture", catalog: catalog) }
        await transportEventually { VoiceFixtureProtocol.snapshot().0.count == 2 }
        parallel.close()
        do { _ = try await parallelBatches.value; preconditionFailure("Closed batches succeeded") } catch {}
        print("Offline actual URLSession cancellation/drain, reuse, close, and Jev batching: PASS")
    }
}
