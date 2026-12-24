import Foundation
import JavaScriptCore

/// `run_script`: JavaScript with a `designer` object whose methods are the tools.
///
/// The script runs on its own thread, so a long or runaway loop never freezes the window; each
/// `designer.*` call hops to the main actor and runs the tool there. It works on a copy of the
/// document, which arrives as one undo step at the end; if the script throws or times out the
/// copy is dropped. The user can keep working meanwhile: their edits are merged with the script's.
enum AgentScript {
    static let timeLimit: TimeInterval = 60

    /// Tools a script can't call: they'd fight the batch (undo), wait on the user, or nest.
    static let unavailable: Set<String> = ["undo", "redo", "versions", "get_changes", "run_script", "create_document", "open_document", "save_document", "list_documents",
                                            "drafts", "comments", "wait_for_user", "code_sync"]

    static func run(_ code: String, editor host: Editor, as agent: AgentParticipant = AgentParticipant()) async throws -> [JSONValue] {
        try await AgentParticipant.waitForUser(host)
        let h = AgentHandlers(editor: Editor(copying: host), host: host)
        let base = h.editor.document
        let state = ScriptState(handlers: h, toolNames: AgentTools.names.subtracting(unavailable).sorted())
        // Cancelled when the script ends, so a closed document isn't kept for the rest of the limit.
        let timer = Task { @MainActor in
            guard (try? await Task.sleep(for: .seconds(timeLimit))) != nil else { return }
            state.complete(.failure("The script ran past \(Int(timeLimit)) seconds and was stopped. Nothing was changed."))
        }
        defer { timer.cancel() }
        let outcome: ScriptOutcome = await withCheckedContinuation { continuation in
            state.finish = { continuation.resume(returning: $0) }
            let thread = Thread { evaluate(code, state: state) }
            thread.name = "Designer agent script"
            thread.stackSize = 8 << 20
            thread.start()
        }
        state.isClosed = true
        var reply: [JSONValue] = []
        switch outcome {
        case .success(let value):
            try await AgentParticipant.waitForUser(host)
            let notes = try agent.commit(h, base: base, name: "Agent: Script")
            var text = state.logs.joined(separator: "\n")
            if let value, value != "undefined" { text += (text.isEmpty ? "" : "\n") + value }
            reply.append(.text(text.isEmpty ? "Done." : text))
            reply += notes
        case .failure(let message):
            let logs = state.logs.isEmpty ? "" : "\nLogged before the error:\n" + state.logs.joined(separator: "\n")
            throw AgentError(message + logs)
        }
        return reply
    }

    enum ScriptOutcome: Sendable {
        case success(String?)
        case failure(String)
    }

    /// Shared between the script thread and the main actor.
    nonisolated final class ScriptState: @unchecked Sendable {
        let handlers: AgentHandlers
        let toolNames: [String]
        private let lock = NSLock()
        private var _logs: [String] = []
        private var done = false
        var finish: ((ScriptOutcome) -> Void)?
        var isClosed: Bool {
            get { lock.withLock { done } }
            set { lock.withLock { done = newValue } }
        }

        init(handlers: AgentHandlers, toolNames: [String]) { self.handlers = handlers; self.toolNames = toolNames }

        var logs: [String] { lock.withLock { _logs } }
        func log(_ s: String) { lock.withLock { if _logs.count < 500 { _logs.append(String(s.prefix(4000))) } } }

        /// Resumes the caller once; later calls (the timer, a late script) are ignored.
        func complete(_ outcome: ScriptOutcome) {
            let f: ((ScriptOutcome) -> Void)? = lock.withLock {
                guard !done else { return nil }
                done = true
                let f = finish
                finish = nil
                return f
            }
            f?(outcome)
        }
    }

    nonisolated private static let prelude = """
    const designer = {};
    for (const name of JSON.parse(__toolNames)) {
      const fn = (args) => {
        const r = JSON.parse(__call(name, JSON.stringify(args === undefined ? {} : args)));
        if (r.error !== undefined) throw new Error(name + ": " + r.error);
        return r.value;
      };
      designer[name] = fn;
      designer[name.replace(/_([a-z])/g, (m, c) => c.toUpperCase())] = fn;
    }
    const __fmt = (x) => typeof x === 'string' ? x : JSON.stringify(x);
    const console = { log: (...a) => __log(a.map(__fmt).join(' ')), warn: (...a) => __log(a.map(__fmt).join(' ')), error: (...a) => __log(a.map(__fmt).join(' ')) };
    """

    nonisolated private static func evaluate(_ code: String, state: ScriptState) {
        guard let context = JSContext() else {
            state.complete(.failure("JavaScript isn't available."))
            return
        }
        context.setObject(String(decoding: try! JSONEncoder().encode(state.toolNames), as: UTF8.self), forKeyedSubscript: "__toolNames" as NSString)
        let call: @convention(block) (String, String) -> String = { name, json in
            callTool(name, json, state: state)
        }
        let log: @convention(block) (String) -> Void = { state.log($0) }
        context.setObject(call, forKeyedSubscript: "__call" as NSString)
        context.setObject(log, forKeyedSubscript: "__log" as NSString)
        context.evaluateScript(prelude)

        // The body runs inside a function so `return` reports a value.
        let wrapped = "(function() {\n\(code)\n})()"
        let result = context.evaluateScript(wrapped)
        if let exception = context.exception {
            let line = exception.objectForKeyedSubscript("line")?.toInt32() ?? 0
            let where_ = line > 1 ? " (line \(line - 1))" : ""
            state.complete(.failure("Script error\(where_): \(exception.toString() ?? "unknown"). Nothing was changed."))
            return
        }
        var text: String?
        if let result, !result.isUndefined {
            if result.isString { text = result.toString() } else {
                let json = context.objectForKeyedSubscript("JSON")?.invokeMethod("stringify", withArguments: [result])
                text = json?.toString()
            }
        }
        state.complete(.success(text))
    }

    /// One `designer.*` call from the script thread: runs the tool on the main actor and
    /// returns `{value}` or `{error}` as JSON.
    nonisolated private static func callTool(_ name: String, _ json: String, state: ScriptState) -> String {
        if state.isClosed { return #"{"error":"The script was stopped."}"# }
        let reply: String = DispatchQueue.main.sync {
            MainActor.assumeIsolated {
                // The time limit may have passed while this call waited for the main thread.
                if state.isClosed { return #"{"error":"The script was stopped."}"# }
                let response: JSONValue
                do {
                    guard !unavailable.contains(name) else { throw AgentError("\(name) isn't available inside scripts.") }
                    let args = try JSONValue.decoder.decode(JSONValue.self, from: Data(json.utf8))
                    guard let content = try AgentTools.dispatch(name, AgentArguments(args), state.handlers) else {
                        throw AgentError("Unknown tool \(name).")
                    }
                    response = ["value": value(of: content)]
                } catch {
                    response = ["error": .string(error.localizedDescription)]
                }
                return response.compactString
            }
        }
        return reply
    }

    /// Tool output as a script value: JSON replies parsed back into objects, text as strings.
    @MainActor
    static func value(of content: [JSONValue]) -> JSONValue {
        let values: [JSONValue] = content.compactMap { block in
            guard block["type"]?.stringValue == "text", let text = block["text"]?.stringValue else {
                return block["type"]?.stringValue == "image" ? "[image]" : nil
            }
            if let first = text.first, first == "{" || first == "[",
               let parsed = try? JSONValue.decoder.decode(JSONValue.self, from: Data(text.utf8)) {
                return parsed
            }
            return .string(text)
        }
        return values.count == 1 ? values[0] : .array(values)
    }
}
