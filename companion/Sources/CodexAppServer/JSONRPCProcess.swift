import Darwin
import Foundation

public protocol CodexRPCClient: AnyObject {
    func start() throws
    func request(method: String, params: [String: Any]) throws -> [String: Any]
    func approvalID(thread: String, turn: String) -> String?
    func respond(thread: String, turn: String, request: String, approved: Bool) throws
}

public extension CodexRPCClient {
    func approvalID(thread: String, turn: String) -> String? { nil }
    func respond(thread: String, turn: String, request: String, approved: Bool) throws {
        throw JSONRPCProcessError.invalidTarget
    }
}

public enum JSONRPCProcessError: Error {
    case notRunning
    case malformedResponse
    case remoteError(String)
    case responseTooLarge
    case timedOut
    case invalidTarget
}

public final class JSONRPCProcess: CodexRPCClient {
    private struct Approval {
        let id: Any
        let thread: String
        let turn: String
        // RPC IDs may be reused after reconnect. Snapshots carry a per-request handle.
        let handle = UUID().uuidString
    }

    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private let executable: String
    private let timeout: TimeInterval
    private var buffer = Data()
    private var nextID = 1
    private var approvals: [Data: Approval] = [:]
    private var retryAfter: TimeInterval = 0
    private var backoff: TimeInterval = 0.25
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public init(codexExecutable: String = "codex", timeout: TimeInterval = 8) {
        executable = codexExecutable
        self.timeout = timeout
    }

    deinit { close() }

    private func close() {
        try? input?.close()
        try? output?.close()
        input = nil
        output = nil
        buffer = Data()
        approvals.removeAll()
        if let process, process.isRunning {
            _ = Darwin.kill(process.processIdentifier, SIGKILL)
        }
        process = nil
    }

    private func failed() {
        close()
        retryAfter = now + backoff
        backoff = min(backoff * 2, 15)
    }

    public func start() throws {
        guard process?.isRunning != true else { return }
        guard now >= retryAfter else { throw JSONRPCProcessError.notRunning }
        close()
        let child = Process()
        let stdin = Pipe()
        let stdout = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        child.arguments = [executable, "app-server", "--listen", "stdio://"]
        child.standardInput = stdin
        child.standardOutput = stdout
        child.standardError = FileHandle.nullDevice
        do {
            try child.run()
            process = child
            input = stdin.fileHandleForWriting
            output = stdout.fileHandleForReading
            let fd = stdin.fileHandleForWriting.fileDescriptor
            guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
                throw JSONRPCProcessError.notRunning
            }
            _ = try requestOnce(method: "initialize", params: [
                "clientInfo": [
                    "name": "cardputer-companion",
                    "title": "Cardputer Codex Companion",
                    "version": "1.5.0"
                ],
                "capabilities": ["experimentalApi": false]
            ])
            try send(["jsonrpc": "2.0", "method": "initialized", "params": [:]], by: now + timeout)
        } catch {
            failed()
            throw error
        }
    }

    public func request(method: String, params: [String: Any]) throws -> [String: Any] {
        // Never start a replacement server to issue a command from an old snapshot.
        if method == "turn/interrupt" {
            guard process?.isRunning == true else { throw JSONRPCProcessError.invalidTarget }
        } else {
            try start()
        }
        do {
            let result = try requestOnce(method: method, params: params)
            backoff = 0.25
            return result
        } catch JSONRPCProcessError.remoteError(let message) {
            throw JSONRPCProcessError.remoteError(message)
        } catch {
            failed()
            throw error
        }
    }

    private func requestOnce(method: String, params: [String: Any]) throws -> [String: Any] {
        let deadline = now + timeout
        let id = nextID
        nextID += 1
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params], by: deadline)
        while true {
            let object = try readObject(by: deadline)
            if let event = object["method"] as? String {
                try observe(event, object)
                continue
            }
            guard object["id"] as? Int == id else { continue }
            if let error = object["error"] as? [String: Any] {
                throw JSONRPCProcessError.remoteError(String(describing: error["code"] ?? "unknown"))
            }
            guard let result = object["result"] as? [String: Any] else {
                throw JSONRPCProcessError.malformedResponse
            }
            return result
        }
    }

    private func observe(_ method: String, _ object: [String: Any]) throws {
        let params = object["params"] as? [String: Any] ?? [:]
        let thread = params["threadId"] as? String ?? ""
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval":
            guard let id = object["id"], id is Int || id is String,
                  let turn = params["turnId"] as? String, !thread.isEmpty, !turn.isEmpty,
                  approvals.count < 128 else { throw JSONRPCProcessError.invalidTarget }
            let key = try JSONSerialization.data(withJSONObject: [id])
            guard approvals[key] == nil else { throw JSONRPCProcessError.invalidTarget }
            approvals[key] = Approval(id: id, thread: thread, turn: turn)
        case "serverRequest/resolved":
            if let id = params["requestId"] {
                let key = try JSONSerialization.data(withJSONObject: [id])
                approvals.removeValue(forKey: key)
            }
        case "turn/completed":
            let turn = (params["turn"] as? [String: Any])?["id"] as? String
            approvals = approvals.filter { $0.value.thread != thread || $0.value.turn != turn }
        default: break
        }
    }

    public func approvalID(thread: String, turn: String) -> String? {
        let matches = approvals.values.filter { $0.thread == thread && $0.turn == turn }
        return matches.count == 1 ? matches.first?.handle : nil
    }

    public func respond(thread: String, turn: String, request: String, approved: Bool) throws {
        guard process?.isRunning == true, approvalID(thread: thread, turn: turn) == request,
              let key = approvals.first(where: { $0.value.handle == request })?.key,
              let pending = approvals.removeValue(forKey: key) else {
            throw JSONRPCProcessError.invalidTarget
        }
        do {
            try send(["jsonrpc": "2.0", "id": pending.id,
                      "result": ["decision": approved ? "accept" : "decline"]], by: now + timeout)
        } catch {
            failed()
            throw error
        }
    }

    private func wait(_ fd: Int32, for events: Int16, by deadline: TimeInterval) throws {
        var descriptor = pollfd(fd: fd, events: events, revents: 0)
        while true {
            let remaining = deadline - now
            guard remaining > 0 else { throw JSONRPCProcessError.timedOut }
            let result = poll(&descriptor, 1, Int32(min(remaining * 1000 + 1, 60_000)))
            if result == 0 { throw JSONRPCProcessError.timedOut }
            if result < 0 && errno == EINTR { continue }
            guard result > 0, descriptor.revents & events != 0 else {
                throw JSONRPCProcessError.notRunning
            }
            return
        }
    }

    private func send(_ object: [String: Any], by deadline: TimeInterval) throws {
        guard let fd = input?.fileDescriptor else { throw JSONRPCProcessError.notRunning }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                try wait(fd, for: Int16(POLLOUT), by: deadline)
                let result = Darwin.write(fd, bytes.baseAddress! + offset, bytes.count - offset)
                if result < 0 && (errno == EAGAIN || errno == EINTR) { continue }
                guard result > 0 else { throw JSONRPCProcessError.notRunning }
                offset += result
            }
        }
    }

    private func readObject(by deadline: TimeInterval) throws -> [String: Any] {
        guard let fd = output?.fileDescriptor else { throw JSONRPCProcessError.notRunning }
        let maximum = 4 * 1024 * 1024
        var offset = buffer.startIndex
        var bytes = [UInt8](repeating: 0, count: 64 * 1024)
        while now < deadline {
            if let end = buffer[offset...].firstIndex(of: 10) {
                guard end - buffer.startIndex <= maximum else { throw JSONRPCProcessError.responseTooLarge }
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                offset = buffer.startIndex
                if line.isEmpty { continue }
                guard let result = try JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                    throw JSONRPCProcessError.malformedResponse
                }
                return result
            }
            guard buffer.count <= maximum else { throw JSONRPCProcessError.responseTooLarge }
            let count = buffer.count
            try wait(fd, for: Int16(POLLIN), by: deadline)
            let length = Darwin.read(fd, &bytes, bytes.count)
            if length < 0 && errno == EINTR { continue }
            guard length > 0 else { throw JSONRPCProcessError.notRunning }
            buffer.append(contentsOf: bytes.prefix(length))
            offset = buffer.startIndex + count
        }
        throw JSONRPCProcessError.timedOut
    }
}
