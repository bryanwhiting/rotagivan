import AppKit
import ImageIO

private actor Fixture {
    var requests: [URL] = []
    let responses: [URL: Data]
    init(_ responses: [URL: Data]) { self.responses = responses }
    func fetch(_ url: URL, _ limit: Int) async -> FaviconResponse? {
        requests.append(url)
        try? await Task.sleep(for: .milliseconds(10))
        guard let data = responses[url], data.count <= limit else { return nil }
        return FaviconResponse(data: data, url: url)
    }
}

@main struct FaviconTests {
    static func main() async {
        let origin = URL(string: "https://example.com/")!
        let privateURL = URL(string: "https://example.com:443/private?token=secret#fragment")!
        precondition(FaviconDiscovery.origin(for: privateURL) == origin)
        precondition(FaviconDiscovery.origin(for: URL(string: "file:///tmp/icon.png")!) == nil)
        precondition(FaviconDiscovery.origin(for: URL(string: "https://user:pass@example.com/")!) == nil)
        let html = Data("""
            <link href='/icon.png?a=1&amp;b=2' REL='shortcut ICON'>
            <link rel=apple-touch-icon href="//cdn.example.com/apple.png">
            <link rel=icon href='http://example.com/insecure.png'>
            <link rel=icon href='data:image/png;base64,invalid'>
            <link rel=icon href='javascript:alert(1)'>
            <link rel=icon href='/icon.svg'>
            <link rel=icon href='/icon.png?a=1&amp;b=2'>
            <link rel=stylesheet href='/style.css'>
            """.utf8)
        let candidates = FaviconDiscovery.candidates(html: html, pageURL: origin)
        precondition(candidates.map(\.absoluteString) == ["https://example.com/icon.png?a=1&b=2", "https://cdn.example.com/apple.png"])
        precondition(FaviconDiscovery.candidates(html: Data(repeating: 65, count: FaviconDiscovery.maximumHTMLBytes + 1), pageURL: origin).isEmpty)
        let many = (0..<10).map { "<link rel=icon href='/\($0).png'>" }.joined()
        precondition(FaviconDiscovery.candidates(html: Data(many.utf8), pageURL: origin).count == 4)

        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 128, pixelsHigh: 128,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let color = NSColor(deviceRed: 0.1, green: 0.7, blue: 0.7, alpha: 1)
        for y in 0..<128 { for x in 0..<128 { bitmap.setColor(color, atX: x, y: y) } }
        let png = bitmap.representation(using: .png, properties: [:])!
        let thumbnail = FaviconDiscovery.thumbnail(png)!
        let decoded = NSBitmapImageRep(data: thumbnail)!
        precondition(decoded.pixelsWide == 64 && decoded.pixelsHigh == 64)
        precondition(FaviconDiscovery.thumbnail(Data("not an image".utf8)) == nil)
        precondition(FaviconDiscovery.thumbnail(Data(repeating: 0, count: FaviconDiscovery.maximumImageBytes + 1)) == nil)

        let fixture = Fixture([origin: html, candidates[0]: png])
        let service = FaviconService(fetch: { await fixture.fetch($0, $1) })
        async let first = service.icon(for: privateURL)
        async let second = service.icon(for: origin.appendingPathComponent("another-private-page"))
        let pair = await (first, second)
        precondition(pair.0 == thumbnail && pair.1 == thumbnail)
        let cached = await service.icon(for: origin)
        precondition(cached == thumbnail)
        let requests = await fixture.requests
        precondition(requests == [origin, candidates[0]], "Concurrent requests should coalesce and cache by origin, without private paths")

        let fallbackURL = origin.appendingPathComponent("favicon.ico")
        let fallback = Fixture([fallbackURL: png])
        let fallbackService = FaviconService(fetch: { await fallback.fetch($0, $1) })
        let fallbackIcon = await fallbackService.icon(for: privateURL)
        precondition(fallbackIcon == thumbnail)
        let fallbackRequests = await fallback.requests
        precondition(fallbackRequests == [origin, fallbackURL])

        let missing = Fixture([:])
        let missingService = FaviconService(fetch: { await missing.fetch($0, $1) })
        let missingFirst = await missingService.icon(for: origin)
        let missingSecond = await missingService.icon(for: privateURL)
        precondition(missingFirst == nil && missingSecond == nil)
        let missingRequests = await missing.requests
        precondition(missingRequests.count == 3, "Missing icons should also be cached")

        // Disk cache: a second service over the same folder finds the icon without fetching,
        // reports it as known synchronously, and ignores files that are not images.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rota-favicons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let diskFixture = Fixture([origin: html, candidates[0]: png])
        let diskService = FaviconService(fetch: { await diskFixture.fetch($0, $1) }, directory: folder)
        let unknown = await diskService.cachedIcon(for: privateURL)
        precondition(unknown == nil, "Nothing is known before the first fetch")
        let diskIcon = await diskService.icon(for: privateURL)
        precondition(diskIcon == thumbnail)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        precondition(files.count == 1 && files[0].hasSuffix(".png"), "One thumbnail per origin on disk")
        let reopened = Fixture([:])
        let reopenedService = FaviconService(fetch: { await reopened.fetch($0, $1) }, directory: folder)
        let known = await reopenedService.cachedIcon(for: privateURL)
        precondition(known == .some(thumbnail), "Known from disk without any request")
        let reopenedIcon = await reopenedService.icon(for: origin)
        precondition(reopenedIcon == thumbnail)
        let reopenedRequests = await reopened.requests
        precondition(reopenedRequests.isEmpty, "A disk hit must not touch the network")
        try? Data("not an image".utf8).write(to: folder.appendingPathComponent(files[0]))
        let corrupt = Fixture([:])
        let corruptService = FaviconService(fetch: { await corrupt.fetch($0, $1) }, directory: folder)
        let damaged = await corruptService.cachedIcon(for: privateURL)
        precondition(damaged == nil, "A damaged file is not an icon")
        let corruptIcon = await corruptService.icon(for: origin)
        precondition(corruptIcon == nil)

        // Icons read from disk count toward the memory limit too, and the first
        // write of a session removes files nobody will read again.
        let crowded = FileManager.default.temporaryDirectory.appendingPathComponent("rota-favicons-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: crowded) }
        let sites = (0..<(FaviconService.maximumCached + 20)).map { URL(string: "https://site\($0).example/")! }
        let writer = FaviconService(fetch: { url, _ in url.path == "/favicon.ico" ? FaviconResponse(data: png, url: url) : nil }, directory: crowded)
        for site in sites { _ = await writer.icon(for: site) }
        let bounded = FaviconService(fetch: { _, _ in nil }, directory: crowded)
        for site in sites {
            let icon = await bounded.cachedIcon(for: site)
            precondition(icon == .some(thumbnail))
        }
        let held = await bounded.cachedCount
        precondition(held == FaviconService.maximumCached, "Disk hits stay inside the memory limit")
        let expired = crowded.appendingPathComponent("expired.png")
        try? png.write(to: expired)
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-FaviconService.diskLifetime - 60)], ofItemAtPath: expired.path)
        let cleaner = FaviconService(fetch: { url, _ in url.path == "/favicon.ico" ? FaviconResponse(data: png, url: url) : nil }, directory: crowded)
        _ = await cleaner.icon(for: URL(string: "https://new.example/")!)
        let left = (try? FileManager.default.contentsOfDirectory(atPath: crowded.path)) ?? []
        precondition(!left.contains("expired.png") && left.count == sites.count + 1, "Only expired icons are removed")
        print("Favicon discovery, image bounds, privacy, fallback, cache, disk cache and concurrent-request tests passed.")
    }
}
