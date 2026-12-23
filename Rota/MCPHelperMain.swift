import Foundation

/// `Contents/MacOS/rota-mcp`: with no arguments, the stdio MCP server agents
/// launch; with arguments, a command line for the same tools. It holds no
/// settings and never runs actions; tool calls go to the running app.
/// stdout carries protocol messages or results only; diagnostics go to stderr.
@main enum RotaMCPHelper {
    /// ROTA_SOCKET points at another copy's socket (tests, development builds).
    static let socketPath = ProcessInfo.processInfo.environment["ROTA_SOCKET"].flatMap { $0.isEmpty ? nil : $0 }
        ?? MCPBridgeEndpoint.socketURL.path
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"

    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.isEmpty { serveStdio() } else { exit(RotaCommandLine.run(arguments).rawValue) }
    }

    static func serveStdio() {
        signal(SIGPIPE, SIG_IGN)
        let server = MCPStdioServer(version: version) { tool, arguments in
            MCPBridgeClient.call(tool: tool, arguments: arguments, socketPath: socketPath)
        }
        var announced = false
        var pending = Data()
        var discarding = false
        var buffer = [UInt8](repeating: 0, count: 65_536)
        func emit(_ line: String) {
            guard MCPSocket.writeAll(STDOUT_FILENO, Data((line + "\n").utf8)) else { exit(0) }
        }
        while true {
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { return }
            var chunk = buffer[0..<count][...]
            while let newline = chunk.firstIndex(of: 10) {
                if discarding {
                    discarding = false
                    emit(MCPStdioServer.encode(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32600, "message": "Request exceeds 1 MB."]]))
                } else {
                    pending.append(contentsOf: chunk[chunk.startIndex..<newline])
                    if !pending.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) {
                        if !announced { announced = announce(pending) }
                        if let reply = server.handle(line: pending) { emit(reply) }
                    }
                }
                pending.removeAll(keepingCapacity: true)
                chunk = chunk[(newline + 1)...]
            }
            if !discarding { pending.append(contentsOf: chunk) }
            if pending.count > MCPBridgeEndpoint.maximumLineBytes {
                FileHandle.standardError.write(Data("rota-mcp: dropping oversized request\n".utf8))
                pending.removeAll(); discarding = true
            }
        }
    }

    /// Tells the app which client connected, so Settings can confirm setup
    /// before the first tool call. Best effort, and never delays the handshake.
    private static func announce(_ line: Data) -> Bool {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["method"] as? String == "initialize" else { return false }
        let info = (message["params"] as? [String: Any])?["clientInfo"] as? [String: Any]
        let client = info?["title"] as? String ?? info?["name"] as? String ?? "MCP client"
        Thread.detachNewThread {
            _ = MCPBridgeClient.call(tool: "hello", arguments: ["client": client], socketPath: socketPath)
        }
        return true
    }
}

/// `rota-mcp tools` and `rota-mcp call`. Tools come from `tools/list`, so new
/// ones appear here without changes.
enum RotaCommandLine {
    enum Exit: Int32 { case success = 0, toolFailed = 1, usage = 2, unavailable = 3 }
    private struct Failure: Error { let exit: Exit; let message: String }

    static let help = """
    Usage:
      rota-mcp tools                  List tools and their arguments
      rota-mcp tools <tool>           Show one tool's JSON schema
      rota-mcp tools --json           Print every tool as JSON
      rota-mcp call <tool> ['<json>'] Call a tool; arguments may also come on stdin
      rota-mcp --version
      rota-mcp                        Run as an MCP server on stdin and stdout

    Results go to stdout and errors to stderr.
    Exit codes: 0 done, 1 the tool refused, 2 bad command or JSON, 3 Rota is unavailable.
    """

    static func run(_ arguments: [String]) -> Exit {
        do {
            let output = try output(arguments)
            guard MCPSocket.writeAll(STDOUT_FILENO, Data((output + "\n").utf8)) else {
                throw Failure(exit: .toolFailed, message: "Could not write the result.")
            }
            return .success
        } catch let failure as Failure {
            FileHandle.standardError.write(Data("rota-mcp: \(failure.message)\n".utf8))
            return failure.exit
        } catch {
            return .toolFailed
        }
    }

    private static func output(_ arguments: [String]) throws -> String {
        switch arguments[0] {
        case "help", "--help", "-h": return help
        case "--version": return RotaMCPHelper.version
        case "tools":
            guard arguments.count <= 2 else { throw usage("“tools” takes at most one tool name.") }
            guard arguments.count == 2 else { return tools().map(summary).joined(separator: "\n\n") }
            return try arguments[1] == "--json" ? pretty(tools()) : pretty(tool(arguments[1]))
        case "call":
            guard arguments.count >= 2 else { throw usage("“call” needs a tool name.") }
            guard arguments.count <= 3 else { throw usage("Pass the arguments as one quoted JSON object.") }
            return try call(tool(arguments[1]), named: arguments[1], json: arguments.count == 3 ? arguments[2] : nil)
        default: throw usage("Unknown command “\(arguments[0])”.")
        }
    }

    private static func call(_ tool: [String: Any], named name: String, json: String?) throws -> String {
        let data: Data
        if let json, json != "-" {
            data = Data(json.utf8)
        } else if json == "-" || (isatty(STDIN_FILENO) == 0 && !properties(tool).isEmpty) {
            // A tool without arguments never waits on an inherited open stdin.
            data = try readInput()
        } else {
            data = Data()
        }
        let outcome = MCPBridgeClient.call(tool: name, arguments: try object(data), socketPath: RotaMCPHelper.socketPath)
        guard outcome.ok else {
            let unavailable = [MCPBridgeEndpoint.unavailableMessage, MCPBridgeEndpoint.noAnswerMessage].contains(outcome.text)
            throw Failure(exit: unavailable ? .unavailable : .toolFailed, message: outcome.text)
        }
        return outcome.text
    }

    private static func readInput() throws -> Data {
        var data = Data()
        do {
            while let chunk = try FileHandle.standardInput.read(upToCount: 65_536), !chunk.isEmpty {
                data.append(chunk)
                guard data.count <= MCPBridgeEndpoint.maximumLineBytes else {
                    throw Failure(exit: .usage, message: "The arguments exceed 1 MB.")
                }
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure(exit: .usage, message: "Could not read the arguments from stdin.")
        }
        return data
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        if data.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return [:] }
        let parsed: Any
        do { parsed = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? "Check quotes and commas."
            throw Failure(exit: .usage, message: "The arguments are not valid JSON. \(detail)")
        }
        guard let object = parsed as? [String: Any] else {
            throw Failure(exit: .usage, message: "The arguments must be a JSON object, such as '{\"name\": \"value\"}'.")
        }
        return object
    }

    // MARK: Tools

    private static func tools() -> [[String: Any]] {
        let server = MCPStdioServer { _, _ in (false, "") }
        let reply = server.handle(line: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)) ?? ""
        let message = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any]
        return (message?["result"] as? [String: Any])?["tools"] as? [[String: Any]] ?? []
    }

    private static func tool(_ name: String) throws -> [String: Any] {
        guard let match = tools().first(where: { $0["name"] as? String == name }) else {
            throw Failure(exit: .usage, message: "Unknown tool “\(name)”. Run “rota-mcp tools” to list them.")
        }
        return match
    }

    private static func properties(_ tool: [String: Any]) -> [String: Any] {
        (tool["inputSchema"] as? [String: Any])?["properties"] as? [String: Any] ?? [:]
    }

    /// `name <required> [optional]`, then the description.
    private static func summary(_ tool: [String: Any]) -> String {
        let required = (tool["inputSchema"] as? [String: Any])?["required"] as? [String] ?? []
        let optional = properties(tool).keys.filter { !required.contains($0) }.sorted()
        let signature = [tool["name"] as? String ?? ""] + required.map { "<\($0)>" } + optional.map { "[\($0)]" }
        return signature.joined(separator: " ") + "\n    " + (tool["description"] as? String ?? "")
    }

    private static func pretty(_ value: Any) -> String {
        let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data ?? Data(), as: UTF8.self)
    }

    private static func usage(_ message: String) -> Failure {
        Failure(exit: .usage, message: message + " Run “rota-mcp --help”.")
    }
}
