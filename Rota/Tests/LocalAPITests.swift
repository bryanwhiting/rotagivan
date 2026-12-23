import AppKit
import SwiftUI

/// Drives the real `rota-mcp` binary (argv[1]) against a bridge on a private
/// socket. Tools are discovered from the catalogue, so none are named here.
@main struct LocalAPITests {
    struct Run { var status: Int32; var out: String; var err: String }

    @MainActor static func run(_ arguments: [String], input: String? = "", socket: URL, executable: String = CommandLine.arguments[1]) throws -> Run {
        let process = Process(), out = Pipe(), err = Pipe(), stdin = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["ROTA_SOCKET": socket.path]
        process.standardOutput = out; process.standardError = err; process.standardInput = stdin
        nonisolated(unsafe) var outData: Data?
        nonisolated(unsafe) var errData: Data?
        try process.run()
        // Drained off the main thread, which has to stay free to answer the bridge.
        let outHandle = out.fileHandleForReading, errHandle = err.fileHandleForReading, inHandle = stdin.fileHandleForWriting
        Thread.detachNewThread { let data = outHandle.readDataToEndOfFile(); DispatchQueue.main.async { outData = data } }
        Thread.detachNewThread { let data = errHandle.readDataToEndOfFile(); DispatchQueue.main.async { errData = data } }
        if let input {
            Thread.detachNewThread { try? inHandle.write(contentsOf: Data(input.utf8)); try? inHandle.close() }
        }
        wait("rota-mcp \(arguments)") { outData != nil && errData != nil && !process.isRunning }
        try? inHandle.close()
        return Run(status: process.terminationStatus, out: String(decoding: outData!, as: UTF8.self), err: String(decoding: errData!, as: UTF8.self))
    }

    @MainActor static func wait(_ what: String, until done: () -> Bool) {
        let deadline = Date().addingTimeInterval(20)
        while !done() {
            precondition(Date() < deadline, "Timed out: \(what)")
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
    }

    static func json(_ text: String) -> Any? { try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .fragmentsAllowed) }

    @MainActor static func main() throws {
        signal(SIGPIPE, SIG_IGN)
        let suite = "Rota.LocalAPITests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = URL(fileURLWithPath: "/private/tmp/rapi-" + String(UUID().uuidString.prefix(8)), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socket = directory.appendingPathComponent("bridge.sock")
        let bridge = MCPBridgeServer(defaults: defaults, socketURL: socket)
        bridge.attach(store: SettingsStore(defaults: defaults))

        func schema(_ tool: [String: Any]) -> [String: Any] { tool["inputSchema"] as! [String: Any] }
        func properties(_ tool: [String: Any]) -> [String: Any] { schema(tool)["properties"] as? [String: Any] ?? [:] }
        let plain = MCPToolCatalog.tools.first { properties($0).isEmpty }!["name"] as! String
        let demanding = MCPToolCatalog.tools.first { !(schema($0)["required"] as? [String] ?? []).isEmpty }!["name"] as! String

        // Discovery and usage work while the app is closed.
        let listing = try run(["tools"], socket: socket)
        precondition(listing.status == 0 && MCPToolCatalog.names.allSatisfy(listing.out.contains), listing.err)
        let all = try run(["tools", "--json"], socket: socket)
        precondition((json(all.out) as? [[String: Any]])?.count == MCPToolCatalog.tools.count)
        let one = try run(["tools", demanding], socket: socket)
        precondition((json(one.out) as? [String: Any])?["name"] as? String == demanding)
        let help = try run(["--help"], socket: socket)
        precondition(help.status == 0 && help.out.contains("Usage:"))
        for bad in [["bogus"], ["call"], ["call", "no_such_tool"], ["tools", "no_such_tool"],
                    ["call", demanding, "{oops"], ["call", demanding, "[1]"], ["call", demanding, "{}", "extra"]] {
            let result = try run(bad, socket: socket)
            precondition(result.status == 2 && result.out.isEmpty && result.err.hasPrefix("rota-mcp: "), "\(bad): \(result)")
        }
        let huge = try run(["call", demanding], input: String(repeating: " ", count: MCPBridgeEndpoint.maximumLineBytes + 1), socket: socket)
        precondition(huge.status == 2 && huge.err.contains("1 MB"), "\(huge)")

        // Off by default.
        let off = try run(["call", plain], socket: socket)
        precondition(off.status == 3 && off.err.contains(MCPBridgeEndpoint.unavailableMessage) && off.out.isEmpty)
        precondition(!FileManager.default.fileExists(atPath: socket.path))

        bridge.setEnabled(true)
        precondition(bridge.isListening && bridge.lastRequest == nil && bridge.lastClient == nil, bridge.error ?? "")
        let called = try run(["call", plain], socket: socket)
        precondition(called.status == 0 && json(called.out) is [String: Any] && called.err.isEmpty, "\(called)")
        precondition(bridge.lastRequest != nil && bridge.lastClient == nil)
        // An inherited stdin that never closes must not hang a tool without arguments.
        let open = try run(["call", plain], input: nil, socket: socket)
        precondition(open.status == 0)
        // The app validates arguments however they arrive.
        for (arguments, input) in [(["call", demanding, #"{"bogus_argument":1}"#], ""),
                                   (["call", demanding], #"{"bogus_argument":1}"#),
                                   (["call", demanding, "-"], #"{"bogus_argument":1}"#)] {
            let refused = try run(arguments, input: input, socket: socket)
            precondition(refused.status == 1 && refused.out.isEmpty && refused.err.contains("bogus_argument"), "\(refused)")
        }

        // No arguments still means MCP stdio, and the handshake names the client.
        let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"test-agent","version":"1"}}}"#
        let call = #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"\#(plain)"}}"#
        let stdio = try run([], input: initialize + "\n" + call + "\n", socket: socket)
        let replies = stdio.out.split(separator: "\n").compactMap { json(String($0)) as? [String: Any] }
        precondition(stdio.status == 0 && replies.count == 2 && replies[0]["id"] as? Int == 1, stdio.out)
        precondition((replies[1]["result"] as? [String: Any])?["isError"] as? Bool == false)
        wait("client name") { bridge.lastClient == "test-agent" }

        // The documented raw socket request, and a bounded one-line label.
        let nc = try run(["-U", socket.path], input: "{\"tool\":\"tools/list\"}\n", socket: socket, executable: "/usr/bin/nc")
        let raw = json(nc.out) as? [String: Any]
        precondition(raw?["ok"] as? Bool == true, "\(nc)")
        precondition(((json(raw?["text"] as? String ?? "") as? [String: Any])?["tools"] as? [Any])?.count == MCPToolCatalog.tools.count)
        precondition(bridge.perform("hello", arguments: ["client": "a\nb" + String(repeating: "x", count: 99)]).ok)
        precondition(bridge.lastClient?.hasPrefix("a bx") == true && bridge.lastClient?.count == 40)

        // The card's status line.
        let now = Date()
        func status(_ error: String? = nil, listening: Bool = true, client: String? = nil, ago: TimeInterval? = nil) -> String {
            MCPSettingsCard.statusText(error: error, isListening: listening, client: client,
                                       lastRequest: ago.map { now.addingTimeInterval(-$0) }, now: now)
        }
        precondition(status("Broken") == "Broken" && status(listening: false).hasPrefix("Not listening"))
        precondition(status().hasPrefix("Ready."))
        precondition(status(ago: 5) == "Working. Last request just now.")
        precondition(status(client: "Agent", ago: 180).hasPrefix("Agent connected. Last request ") && !status(ago: 180).contains("just now"))

        // Optional argv[2]: a directory for screenshots of the card.
        if CommandLine.arguments.count > 2 { render(bridge, to: CommandLine.arguments[2]) }

        bridge.setEnabled(false)
        precondition(bridge.lastRequest == nil && bridge.lastClient == nil && !bridge.isListening)
        precondition(bridge.perform("tools/list", arguments: [:]).ok == false, "Nothing is answered while off")
        if CommandLine.arguments.count > 2 { render(bridge, to: CommandLine.arguments[2]) }

        // A socket that accepts but never answers is reported as unavailable.
        let listener = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        var address = MCPSocket.address(socket.path)!
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        precondition(bound == 0 && listen(listener, 1) == 0)
        Thread.detachNewThread { let client = accept(listener, nil, nil); close(client) }
        let silent = try run(["call", plain], socket: socket)
        precondition(silent.status == 3 && silent.err.contains(MCPBridgeEndpoint.noAnswerMessage), "\(silent)")
        close(listener)
        print("LocalAPITests passed")
    }

    @MainActor static func render(_ bridge: MCPBridgeServer, to directory: String) {
        let view = NSHostingView(rootView: MCPSettingsCard(bridge: bridge).padding(16).frame(width: 640))
        view.appearance = NSAppearance(named: .darkAqua)
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        let window = NSWindow(contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.backgroundColor = .windowBackgroundColor
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        try! image.representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: directory).appendingPathComponent("card-\(bridge.isEnabled ? "on" : "off").png"))
    }
}
