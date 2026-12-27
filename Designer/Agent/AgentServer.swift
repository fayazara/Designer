//  The app side of the agent (MCP) server. Listens on a Unix socket only this user can open,
//  speaks newline-delimited JSON-RPC 2.0, and hands tool calls to `AgentTools` on the main actor,
//  where the documents live. Each request runs in its own task so a slow export never blocks a
//  read, and `notifications/cancelled` cancels it.
//
//  Two protocol eras are served side by side:
//  - 2026-07-28 (stateless): no handshake. Clients probe with `server/discover`, and every request
//    carries its protocol version and capabilities in `_meta`. What the user says is pushed to
//    clients that subscribe with `events/stream` (see AgentEvents).
//  - 2025-11-25 and earlier: `initialize` / `notifications/initialized` / `ping`, which current
//    clients still send. Nothing here depends on that handshake having happened, so both work on
//    one connection.

import AppKit
import Darwin
import Foundation
import OSLog

/// JSON-RPC dispatch, independent of the socket so it can be tested directly.
@MainActor
enum AgentProtocol {
    /// The stateless revision, then the legacy ones `initialize` may negotiate.
    static let modernVersion = "2026-07-28"
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
    static var supportedVersions: [String] { [modernVersion] + legacyVersions }

    static let versionKey = "io.modelcontextprotocol/protocolVersion"
    static let serverInfoKey = "io.modelcontextprotocol/serverInfo"

    static var serverInfo: JSONValue {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return ["name": "designer", "title": "Designer", "version": .string(version)]
    }

    /// The reply to one request, or nil for a notification. Tool calls are async.
    static func handle(_ message: JSONValue, as agent: AgentParticipant = AgentParticipant(), notify: ((JSONValue) -> Void)? = nil) async -> JSONValue? {
        guard let method = message["method"]?.stringValue else { return nil }
        let params = message["params"] ?? [:]
        guard let id = message["id"] else { return nil }

        // A modern request names its version on every call; refuse ones we don't speak.
        if let requested = params["_meta"]?[versionKey]?.stringValue, !supportedVersions.contains(requested) {
            return error(id, code: -32022, message: "Unsupported protocol version",
                         data: ["supported": .array(supportedVersions.map { .string($0) }), "requested": .string(requested)])
        }

        agent.introduce(params["clientInfo"] ?? params["_meta"]?["io.modelcontextprotocol/clientInfo"])

        switch method {
        case "server/discover":
            return reply(id, [
                "supportedVersions": .array(supportedVersions.map { .string($0) }),
                // Events exist from this revision on.
                "capabilities": .object((capabilities.objectValue ?? [:]).merging(["extensions": [AgentEvents.extensionID: [:]]]) { $1 }),
                "instructions": .string(AgentGuide.instructions),
                "ttlMs": 3_600_000,
                "cacheScope": "public",
                "_meta": [serverInfoKey: serverInfo],
            ])
        case "initialize":
            let requested = params["protocolVersion"]?.stringValue ?? ""
            let version = legacyVersions.contains(requested) ? requested : legacyVersions[0]
            return reply(id, [
                "protocolVersion": .string(version),
                "capabilities": capabilities,
                "serverInfo": serverInfo,
                "instructions": .string(AgentGuide.instructions),
            ])
        case "ping":
            return reply(id, [:])
        case "tools/list":
            return reply(id, ["tools": .array(AgentTools.definitions), "ttlMs": 3_600_000, "cacheScope": "public"])
        case "resources/list":
            return reply(id, ["resources": .array(AgentGuide.resources)])
        case "resources/templates/list":
            return reply(id, ["resourceTemplates": []])
        case "resources/read":
            let uri = params["uri"]?.stringValue ?? ""
            guard let text = AgentGuide.resourceText(uri) else {
                return error(id, code: -32602, message: "Unknown resource: \(uri)")
            }
            return reply(id, ["contents": [["uri": .string(uri), "mimeType": "text/markdown", "text": .string(text)]]])
        case "prompts/list":
            return reply(id, ["prompts": []])
        case "events/list":
            return reply(id, ["events": .array(AgentEvents.definitions)])
        case "events/poll":
            return AgentEvents.shared.refusal(id, params) ?? reply(id, AgentEvents.shared.poll(params, as: agent))
        case "events/stream":
            if let refusal = AgentEvents.shared.refusal(id, params) { return refusal }
            guard let notify else { return error(id, code: -32026, message: "This connection can't push events; poll instead.", data: ["feature": "push"]) }
            await AgentEvents.shared.stream(id, params, as: agent, notify: notify)
            return reply(id, ["_meta": [AgentEvents.subscriptionKey: id]])
        case "tools/call":
            let name = params["name"]?.stringValue ?? ""
            guard AgentTools.names.contains(name) else {
                return error(id, code: -32602, message: "Unknown tool: \(name)")
            }
            return reply(id, await callTool(name, arguments: params["arguments"] ?? [:], as: agent))
        default:
            return error(id, code: -32601, message: "Method not found: \(method)")
        }
    }

    static var capabilities: JSONValue {
        ["tools": ["listChanged": false], "resources": ["listChanged": false]]
    }

    static func callTool(_ name: String, arguments: JSONValue, as agent: AgentParticipant = AgentParticipant()) async -> JSONValue {
        do {
            let content = try await AgentTools.call(name, AgentArguments(arguments), as: agent)
            return ["content": .array(content), "isError": false]
        } catch is CancellationError {
            return toolError("Cancelled.")
        } catch {
            // Tool failures go back as results, not protocol errors, so the model reads the
            // reason and can correct itself.
            return toolError(error.localizedDescription)
        }
    }

    static func toolError(_ message: String) -> JSONValue {
        ["content": [["type": "text", "text": .string(message)]], "isError": true]
    }

    private static func reply(_ id: JSONValue, _ result: JSONValue) -> JSONValue {
        var result = result.objectValue ?? [:]
        // Required on every result from 2026-07-28; older clients ignore it.
        if result["resultType"] == nil { result["resultType"] = "complete" }
        return ["jsonrpc": "2.0", "id": id, "result": .object(result)]
    }

    nonisolated static func error(_ id: JSONValue, code: Int, message: String, data: JSONValue? = nil) -> JSONValue {
        var error: [String: JSONValue] = ["code": .number(Double(code)), "message": .string(message)]
        if let data { error["data"] = data }
        return ["jsonrpc": "2.0", "id": id, "error": .object(error)]
    }
}

@MainActor
final class AgentServer {
    static let shared = AgentServer()

    private static let logger = Logger(subsystem: "com.fayazahmed.Designer", category: "AgentServer")

    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var connections: [ObjectIdentifier: AgentConnection] = [:]

    /// The socket file this copy of the app made. All copies share one path, and the last one
    /// started has it.
    private struct FileID: Equatable { var device: dev_t, inode: ino_t }
    private var ownFile: FileID?
    private var folderWatch: DispatchSourceFileSystemObject?
    private var activation: NSObjectProtocol?
    private let url: URL

    init(url: URL = AgentSocket.url) { self.url = url }

    private var currentFile: FileID? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? FileID(device: info.st_dev, inode: info.st_ino) : nil
    }
    /// Agents that connect now reach this copy.
    var isReachable: Bool { listenFD >= 0 && ownFile != nil && ownFile == currentFile }

    var isRunning: Bool { listenFD >= 0 }
    /// Agents connected right now, for Settings.
    private(set) var connectionCount = 0 { didSet { NotificationCenter.default.post(name: .agentConnectionsChanged, object: nil) } }

    /// Starts or stops listening to match the setting.
    func updateForPreference() {
        if AgentPreferences.isEnabled { start() } else { stop() }
    }

    func start() {
        guard listenFD < 0 else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A socket file left by a crash refuses the bind; nobody is behind it.
        unlink(url.path)
        listenForAgents()
        watchFile()
    }

    private func listenForAgents() {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        // Created owner-only, so no other account on this Mac can connect.
        let previousMask = umask(0o077)
        let bound = AgentSocket.withAddress(of: url) { bind(fd, $0, $1) }
        umask(previousMask)
        guard bound == 0, listen(fd, 8) == 0 else {
            Self.logger.error("Agent socket bind failed errno=\(errno)")
            close(fd)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        // A listener whose file is gone hears nobody any more. Its connections go on.
        acceptSource?.cancel()
        listenFD = fd
        ownFile = currentFile
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptPending() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
        Self.logger.info("Agent server listening")
    }

    /// Another copy of Designer that started later takes the socket over, and leaves none behind
    /// when it quits. Then this one steps in, so agents always reach a copy that is running.
    private func watchFile() {
        let folder = open(url.deletingLastPathComponent().path, O_EVTONLY)
        if folder >= 0 {
            let watch = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: .write, queue: .main)
            watch.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.takeOver() } }
            watch.setCancelHandler { close(folder) }
            watch.resume()
            folderWatch = watch
        }
        // One that crashed leaves its file.
        activation = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.takeOver(checkingForLife: true) }
        }
    }

    func takeOver(checkingForLife: Bool = false) {
        guard listenFD >= 0, !isReachable else { return }
        if checkingForLife, currentFile != nil {
            if let other = AgentSocket.connect(to: url) { close(other); return }
            unlink(url.path)
        }
        // With several copies left, the first to bind wins.
        if currentFile == nil { listenForAgents() }
    }

    func stop() {
        guard listenFD >= 0 else { return }
        folderWatch?.cancel()
        folderWatch = nil
        activation.map(NotificationCenter.default.removeObserver)
        activation = nil
        // Another copy's agents still need its file.
        if isReachable { unlink(url.path) }
        ownFile = nil
        acceptSource?.cancel()
        acceptSource = nil
        listenFD = -1
        for connection in connections.values { connection.close() }
        connections.removeAll()
        connectionCount = 0
    }

    private func acceptPending() {
        while true {
            let client = accept(listenFD, nil, nil)
            guard client >= 0 else { return }
            // Same-user check on top of the file mode, in case the socket's folder permissions
            // were ever loosened.
            var uid: uid_t = 0
            var gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid() else {
                Darwin.close(client)
                continue
            }
            var on: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))

            let connection = AgentConnection(fd: client)
            let key = ObjectIdentifier(connection)
            let session = AgentSession(connection: connection)
            connection.onMessage = { message in
                Task { @MainActor in session.handle(message) }
            }
            connection.onClose = { [weak self] in
                Task { @MainActor in
                    session.cancelAll()
                    guard let server = self else { return }
                    server.connections.removeValue(forKey: key)
                    server.connectionCount = server.connections.count
                }
            }
            connections[key] = connection
            connectionCount = connections.count
            connection.start()
        }
    }
}

extension Notification.Name {
    static let agentConnectionsChanged = Notification.Name("DesignerAgentConnectionsChanged")
}

/// One client's socket: reads lines off the main thread and writes replies in order on its own queue.
nonisolated final class AgentConnection: @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "com.fayazahmed.Designer.agent-connection")
    private var readSource: DispatchSourceRead?
    private var buffer = Data()
    /// How much of `buffer` is known to hold no line end, so a long message isn't rescanned per chunk.
    private var scanned = 0
    private var isClosed = false

    var onMessage: (@Sendable (JSONValue) -> Void)?
    var onClose: (@Sendable () -> Void)?

    init(fd: Int32) {
        self.fd = fd
    }

    func start() {
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { [fd] in Darwin.close(fd) }
        source.resume()
        readSource = source
    }

    func send(_ message: JSONValue) {
        guard let data = try? message.encodedLine() else { return }
        queue.async { [weak self] in
            guard let self, !self.isClosed else { return }
            // The socket is non-blocking for reads; flip it for the duration of a write so a
            // large reply (a screenshot) goes out whole.
            let flags = fcntl(self.fd, F_GETFL)
            _ = fcntl(self.fd, F_SETFL, flags & ~O_NONBLOCK)
            let ok = AgentSocket.writeAll(data, to: self.fd)
            _ = fcntl(self.fd, F_SETFL, flags)
            if !ok { self.closeOnQueue() }
        }
    }

    func close() {
        queue.async { [weak self] in self?.closeOnQueue() }
    }

    private func readAvailable() {
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                continue
            }
            if count < 0, errno == EAGAIN || errno == EINTR { break }
            closeOnQueue()
            return
        }
        var start = buffer.startIndex
        while let newline = buffer[(max(start, buffer.startIndex + scanned))...].firstIndex(of: 0x0A) {
            let line = Data(buffer[start..<newline])
            start = newline + 1
            guard !line.isEmpty else { continue }
            if let message = try? JSONValue.decoder.decode(JSONValue.self, from: line) {
                onMessage?(message)
            } else {
                send(AgentProtocol.error(.null, code: -32700, message: "Parse error"))
            }
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        scanned = buffer.count
    }

    private func closeOnQueue() {
        guard !isClosed else { return }
        isClosed = true
        readSource?.cancel()
        readSource = nil
        onClose?()
        // Both hold the session, which holds this connection.
        onMessage = nil
        onClose = nil
    }
}

/// The JSON-RPC conversation with one client: runs each request in its own task.
@MainActor
final class AgentSession {
    private let connection: AgentConnection
    private let agent = AgentParticipant()
    private var tasks: [JSONValue: Task<Void, Never>] = [:]

    init(connection: AgentConnection) {
        self.connection = connection
    }

    func cancelAll() {
        tasks.values.forEach { $0.cancel() }
        tasks.removeAll()
        AgentEvents.shared.disconnect(agent)
        agent.leave()
    }

    func handle(_ message: JSONValue) {
        guard message["method"] != nil else { return }   // a response to nothing we sent
        guard let id = message["id"] else {
            if message["method"]?.stringValue == AgentSocket.introduction {
                agent.introduce(message["params"]?["clientInfo"])
                AgentEvents.shared.connect(agent)
            }
            if message["method"]?.stringValue == "notifications/cancelled", let requestID = message["params"]?["requestId"] {
                tasks.removeValue(forKey: requestID)?.cancel()
            }
            return
        }
        agent.introduce(message["params"]?["clientInfo"] ?? message["params"]?["_meta"]?["io.modelcontextprotocol/clientInfo"])
        AgentEvents.shared.connect(agent)
        tasks[id] = Task { [weak self] in
            guard let agent = self?.agent else { return }
            let response = await AgentProtocol.handle(message, as: agent) { [weak self] in self?.connection.send($0) }
            guard !Task.isCancelled, let self else { return }
            if let response { self.connection.send(response) }
            self.tasks.removeValue(forKey: id)
        }
    }
}

nonisolated enum AgentPreferences {
    static let enabledKey = "agentServerEnabled"

    /// On unless the user turned it off: the socket is reachable only by this user, and nothing
    /// talks to it until an agent is set up to.
    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) == nil || UserDefaults.standard.bool(forKey: enabledKey)
    }
}
