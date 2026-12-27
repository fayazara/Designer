//  `Designer --mcp`: the process an agent (Claude Code, Codex, Cursor…) launches as its MCP
//  server. It never starts the UI. It connects to the running app over a Unix socket, opening
//  Designer in the background first if needed, and copies newline-delimited JSON-RPC between
//  the agent's stdio and that socket. Everything else happens in the app, so changes land in
//  the documents the user has open, live, and on their undo stack.
//
//  Designer is sandboxed. Run from a terminal, this binary gets the same container as the app,
//  so both find the socket at the same path and nothing outside the container can reach it.

import AppKit
import Darwin
import Foundation

nonisolated enum AgentSocket {
    static let relayArgument = "--mcp"
    /// What the relay sends on a new connection to say who has been there all along.
    static let introduction = "notifications/designer/introduce"
    /// Passed when the relay opens the app, so it doesn't come to the front over the user's work.
    static let launchedByAgentArgument = "--launched-by-agent"

    /// In the app's container when sandboxed, so only Designer can reach it.
    static var url: URL {
        URL.applicationSupportDirectory
            .appending(path: "Designer", directoryHint: .isDirectory)
            .appending(path: "agent.sock")
    }

    /// Runs `body` with an address for the socket. A sandbox container's path is often longer
    /// than a socket address holds (104 bytes), so then the address is the bare file name,
    /// relative to its folder for the duration of the call.
    static func withAddress<T>(of url: URL = AgentSocket.url, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        let path = url.path
        if let result = withAddress(path: path, body) { return result }
        let directory = url.deletingLastPathComponent().path
        let previous = open(".", O_RDONLY)
        guard previous >= 0, chdir(directory) == 0 else {
            if previous >= 0 { close(previous) }
            return nil
        }
        defer {
            fchdir(previous)
            close(previous)
        }
        return withAddress(path: url.lastPathComponent, body)
    }

    private static func withAddress<T>(path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    /// A connected socket, or nil when nothing is listening.
    static func connect(to url: URL = AgentSocket.url) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let result = withAddress(of: url) { Darwin.connect(fd, $0, $1) }
        guard result == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    @discardableResult
    static func writeAll(_ data: Data, to fd: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard var pointer = buffer.baseAddress else { return true }
            var remaining = buffer.count
            while remaining > 0 {
                let written = write(fd, pointer, remaining)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                remaining -= written
                pointer += written
            }
            return true
        }
    }
}

nonisolated enum AgentRelay {
    static var isRequested: Bool {
        CommandLine.arguments.contains(AgentSocket.relayArgument)
    }

    static func run() -> Never {
        signal(SIGPIPE, SIG_IGN)
        let relay = RelayConnection { Stdout.write($0) }
        while let line = readLine(strippingNewline: true) {
            guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
            if !relay.forward(line) {
                replyUnavailable(to: line, reason: relay.unavailableReason)
            }
        }
        exit(0)
    }

    /// Answers a request the app never saw, so the agent gets a reason instead of waiting.
    private static func replyUnavailable(to line: String, reason: String) {
        guard let message = try? JSONValue.decoder.decode(JSONValue.self, from: Data(line.utf8)),
              let id = message["id"], message["method"] != nil else {
            return
        }
        let response: JSONValue = [
            "jsonrpc": "2.0",
            "id": id,
            "error": ["code": -32000, "message": .string(reason)],
        ]
        if let data = try? response.encodedLine() {
            Stdout.write(data)
        }
    }

    private enum Stdout {
        private static let lock = NSLock()

        static func write(_ data: Data) {
            lock.withLock { _ = AgentSocket.writeAll(data, to: STDOUT_FILENO) }
        }
    }
}

/// The socket to the app, reopened (relaunching Designer if it quit) the next time the agent
/// sends something after the app goes away.
///
/// Requests don't outlive the app: ones it was working on are answered with an error, so the
/// agent isn't left waiting. Event subscriptions do: they are kept here, with heartbeats, and
/// handed to Designer when it is next open. Holding one never opens it.
nonisolated final class RelayConnection: @unchecked Sendable {
    private struct Request {
        var line: Data
        var isStream: Bool
        /// The connection it went out on; nil while a subscription waits for one.
        var fd: Int32?
    }

    /// Guards the state; never held while opening a socket, which can take as long as a launch.
    private let lock = NSLock()
    /// One opening at a time.
    private let opening = NSLock()
    private var fd: Int32 = -1
    private(set) var unavailableReason = "Designer is not running."
    /// Who the agent said it is. It says so once, so a new connection has to be told again.
    private var client: JSONValue?
    private var requests: [JSONValue: Request] = [:]
    private var isKeeping = false

    private let url: URL
    private let canLaunch: Bool
    private let retry: TimeInterval
    private let output: @Sendable (Data) -> Void
    private static let heartbeat: TimeInterval = 20

    init(url: URL = AgentSocket.url, canLaunch: Bool = true, retry: TimeInterval = 1, output: @escaping @Sendable (Data) -> Void) {
        self.url = url
        self.canLaunch = canLaunch
        self.retry = retry
        self.output = output
    }

    // MARK: From the agent

    func forward(_ line: String) -> Bool {
        let data = Data(line.utf8) + [0x0A]
        let message = try? JSONValue.decoder.decode(JSONValue.self, from: Data(line.utf8))
        let method = message?["method"]?.stringValue
        let introduces = method == "initialize"
        if introduces { client = message?["params"]?["clientInfo"] }
        // The app may be gone, and calling something off is no reason to open it.
        if method == "notifications/cancelled" {
            if let id = message?["params"]?["requestId"] { lock.withLock { _ = requests.removeValue(forKey: id) } }
            if let fd = lock.withLock({ fd >= 0 ? fd : nil }) { AgentSocket.writeAll(data, to: fd) }
            return true
        }
        let id = method == nil ? nil : message?["id"]
        if method == "events/stream", let id {
            let live = lock.withLock { () -> Int32? in
                requests[id] = Request(line: data, isStream: true, fd: fd >= 0 ? fd : nil)
                return fd >= 0 ? fd : nil
            }
            if let live, AgentSocket.writeAll(data, to: live) { return true }
            lock.withLock { requests[id]?.fd = nil }
            tell(id, "active", ["cursor": nil, "truncated": false, "heartbeatMs": 30_000])
            keepSubscriptions()
            return true
        }
        for _ in 0..<2 {
            guard let fd = currentOrNewSocket(introducing: !introduces) else {
                if let id { lock.withLock { _ = requests.removeValue(forKey: id) } }
                return false
            }
            // Noted first: the answer can be back before the write returns.
            if let id { lock.withLock { requests[id] = Request(line: Data(), isStream: false, fd: fd) } }
            if AgentSocket.writeAll(data, to: fd) { return true }
            drop(fd)
        }
        if let id { lock.withLock { _ = requests.removeValue(forKey: id) } }
        return false
    }

    // MARK: The socket

    private func currentOrNewSocket(introducing: Bool, launching: Bool = true) -> Int32? {
        opening.withLock {
            if let fd = lock.withLock({ fd >= 0 ? fd : nil }) { return fd }
            guard let fd = launching ? openSocket() : AgentSocket.connect(to: url) else { return nil }
            if introducing, let client {
                let hello: JSONValue = ["jsonrpc": "2.0", "method": .string(AgentSocket.introduction), "params": ["clientInfo": client]]
                if let data = try? hello.encodedLine() { AgentSocket.writeAll(data, to: fd) }
            }
            let waiting = lock.withLock { () -> [Data] in
                self.fd = fd
                let ids = requests.filter { $0.value.isStream }.keys
                for id in ids { requests[id]?.fd = fd }
                return ids.compactMap { requests[$0]?.line }
            }
            let reader = Thread { [weak self] in self?.pump(from: fd) }
            reader.name = "Designer MCP relay"
            reader.start()
            for line in waiting { AgentSocket.writeAll(Self.restarted(line), to: fd) }
            return fd
        }
    }

    /// A subscription for a new launch of the app, where its old place means nothing.
    private static func restarted(_ line: Data) -> Data {
        guard var message = (try? JSONValue.decoder.decode(JSONValue.self, from: line))?.objectValue,
              var params = message["params"]?.objectValue else { return line }
        params["cursor"] = .null
        message["params"] = .object(params)
        return (try? JSONValue.object(message).encodedLine()) ?? line
    }

    private func drop(_ dead: Int32) {
        lock.withLock {
            guard fd == dead else { return }
            // Its reader wakes up and closes it.
            shutdown(dead, SHUT_RDWR)
            fd = -1
        }
    }

    /// Copies whole lines from the app to the agent. A line cut off by the app quitting is
    /// thrown away rather than glued to the next one.
    private func pump(from fd: Int32) {
        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(fd, &chunk, chunk.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { break }
            let isWhole = chunk[0..<count].contains(0x0A)
            pending.append(contentsOf: chunk[0..<count])
            guard isWhole, let lastNewline = pending.lastIndex(of: 0x0A) else { continue }
            let lines = Data(pending[...lastNewline])
            pending = Data(pending[pending.index(after: lastNewline)...])
            for line in lines.split(separator: 0x0A) {
                if let id = Self.answered(line) { lock.withLock { _ = requests.removeValue(forKey: id) } }
            }
            output(lines)
        }
        drop(fd)
        let (unanswered, hasStreams) = lock.withLock { () -> ([JSONValue], Bool) in
            let mine = requests.filter { $0.value.fd == fd }
            for (id, r) in mine { if r.isStream { requests[id]?.fd = nil } else { requests[id] = nil } }
            return (mine.filter { !$0.value.isStream }.map(\.key), mine.contains { $0.value.isStream })
        }
        // Only now may the number be used again.
        close(fd)
        for id in unanswered {
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": "Designer quit before it answered. Try again; it opens by itself."]])
        }
        if hasStreams { keepSubscriptions() }
    }

    /// The request a line from the app answers. Replies can be megabytes of picture, and their id
    /// comes first (keys are sorted), so only the start is read.
    static func answered(_ line: Data) -> JSONValue? {
        if line.starts(with: Data("{\"id\":".utf8)) {
            let start = line.startIndex + 6
            guard let end = line[start..<min(line.endIndex, start + 4096)].range(of: Data(",\"jsonrpc\":".utf8)) else { return nil }
            return try? JSONValue.decoder.decode(JSONValue.self, from: Data(line[start..<end.lowerBound]))
        }
        guard line.starts(with: Data("{\"error\":".utf8)) else { return nil }
        return (try? JSONValue.decoder.decode(JSONValue.self, from: Data(line)))?["id"]
    }

    // MARK: Subscriptions without an app

    private func keepSubscriptions() {
        guard lock.withLock({ if isKeeping { return false }; isKeeping = true; return true }) else { return }
        let keeper = Thread { [weak self] in
            var beat = Date()
            while let self {
                let waiting = self.lock.withLock { () -> [JSONValue] in
                    let ids = self.requests.filter { $0.value.isStream && $0.value.fd == nil }.map(\.key)
                    if ids.isEmpty { self.isKeeping = false }
                    return ids
                }
                if waiting.isEmpty { return }
                if self.currentOrNewSocket(introducing: true, launching: false) != nil { continue }
                if Date().timeIntervalSince(beat) >= Self.heartbeat {
                    beat = Date()
                    for id in waiting { self.tell(id, "heartbeat", ["cursor": nil]) }
                }
                Thread.sleep(forTimeInterval: self.retry)
            }
        }
        keeper.name = "Designer MCP subscriptions"
        keeper.start()
    }

    private func tell(_ id: JSONValue, _ kind: String, _ values: [String: JSONValue]) {
        send(["jsonrpc": "2.0", "method": .string("notifications/events/\(kind)"),
              "params": .object(values.merging(["_meta": ["io.modelcontextprotocol/subscriptionId": id]]) { $1 })])
    }

    private func send(_ message: JSONValue) { if let data = try? message.encodedLine() { output(data) } }

    // MARK: Opening the app

    private func openSocket() -> Int32? {
        if let fd = AgentSocket.connect(to: url) { return fd }
        guard canLaunch else { return nil }

        let bundleID = Bundle.main.bundleIdentifier ?? "com.fayazahmed.Designer"
        let alreadyRunning = !NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID).isEmpty
        if !alreadyRunning {
            launchApp()
        }
        // A running app with no socket has the agent server switched off; give it a
        // moment in case it is still starting up.
        let deadline = Date().addingTimeInterval(alreadyRunning ? 2 : 30)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.2)
            if let fd = AgentSocket.connect(to: url) { return fd }
        }
        unavailableReason = alreadyRunning
            ? "Designer is running but its agent server is off. Turn on \"Allow AI agents\" in Designer ▸ Settings ▸ Agents."
            : "Designer could not be opened."
        return nil
    }

    private func launchApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.arguments = [AgentSocket.launchedByAgentArgument]
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            done.signal()
        }
        _ = done.wait(timeout: .now() + 30)
    }
}
