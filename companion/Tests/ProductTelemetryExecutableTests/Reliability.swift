import Foundation
import CodexAppServer
import ProductContracts

private final class Threads: CodexRPCClient {
    let active: [String: Any] = ["id":"A", "status":["type":"active","activeFlags":["waitingOnApproval"]]]
    let idle: [String: Any] = ["id":"B", "status":["type":"idle"]]
    lazy var rows = [active, idle]
    var turn = "t"
    var interrupts = 0
    var configs = 0

    func start() throws {}

    func request(method: String, params: [String: Any]) throws -> [String: Any] {
        switch method {
        case "thread/list": return ["data": rows]
        case "config/read": configs += 1
        case "thread/read":
            return ["thread":["id":"A","turns":[["id":turn,"status":"inProgress"]]]]
        case "turn/interrupt": interrupts += 1
        default: break
        }
        return [:]
    }
}

func testSessionSelection() throws {
    let client = Threads()
    let adapter = CodexAdapter(rpc: client)
    let first = try adapter.snapshot()
    try expect(first.sessionID == "A" && first.turnID == "t", "active turn")
    try adapter.perform(.selectNext)
    let next = try adapter.snapshot()
    try expect(next.sessionID == "B", "manual selection")
    client.rows.reverse()
    let reordered = try adapter.snapshot()
    try expect(reordered.sessionID == "B", "stable selection after reorder")
    do {
        try adapter.performBound(.interrupt, snapshot: first)
        throw TestFailure.assertion("wrong thread interrupted")
    } catch JSONRPCProcessError.invalidTarget {}
    client.rows = [client.active]
    let restored = try adapter.snapshot()
    try expect(restored.sessionID == "A", "resume follow after removal")
    client.turn = "new"
    do {
        try adapter.performBound(.interrupt, snapshot: first)
        throw TestFailure.assertion("new turn interrupted")
    } catch JSONRPCProcessError.invalidTarget {}
    do {
        try adapter.performBound(.interrupt, snapshot: adapter.snapshot(), deadline: .now)
        throw TestFailure.assertion("expired command")
    } catch JSONRPCProcessError.invalidTarget {}
    try expect(client.interrupts == 0, "no unbound command")
    try adapter.performBound(.interrupt, snapshot: adapter.snapshot())
    try expect(client.interrupts == 1, "targeted interrupt")
    try expect(client.configs == 1, "configuration cached")
}

func testRolloutCache() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let reader = CodexTelemetryReader(rpc: Threads())
    let thread = ["path": file.path]
    func check(_ model: String) throws {
        let value = try reader.read(thread: thread, now: Date())
        try expect(value.model == model, "rollout model \(model)")
    }
    func event(_ model: String) -> Data {
        Data("{\"type\":\"turn_context\",\"payload\":{\"model\":\"\(model)\"}}\n".utf8)
    }
    let next = event("after")
    try (event("before") + next.dropLast()).write(to: file)
    try check("before")
    try check("before")
    let handle = try FileHandle(forWritingTo: file)
    try handle.seekToEnd()
    try handle.write(contentsOf: next.suffix(1))
    try handle.close()
    try check("after")
    try event("tiny").write(to: file)
    try check("tiny")
    try event("rotated").write(to: file, options: .atomic)
    try check("rotated")
}

func testRPCRecoveryAndApprovals() throws {
    let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    let helper = #"""
    #!/usr/bin/env python3
    import json,sys,time
    responses = []
    for line in sys.stdin:
        obj = json.loads(line)
        if "id" not in obj: continue
        if "result" in obj:
            responses.append([obj["id"], obj["result"]["decision"]])
            continue
        method = obj["method"]
        if method == "test/hang":
            sys.stdout.write('{"partial":')
            sys.stdout.flush()
            time.sleep(10)
        if method == "test/exit":
            sys.exit(3)
        if method == "test/oversize":
            print("a" * (4194304 + 1),flush=True)
        if method == "test/events":
            for thread,req in (("A",17),("B","17"),("C","3"),("C","4")):
                print(json.dumps({"method":"item/fileChange/requestApproval",
                    "params":{"threadId":thread,"turnId":"T"},"id":req}))
        print(json.dumps({"id":obj["id"],"result":{"responses":responses}}),flush=True)
    """#
    try Data(helper.utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    let process = JSONRPCProcess(codexExecutable: file.path, timeout: 2)
    _ = try process.request(method: "test/events", params: [:])
    guard let a = process.approvalID(thread: "A", turn: "T"),
          let b = process.approvalID(thread: "B", turn: "T") else {
        throw TestFailure.assertion("pending requests missing")
    }
    try expect(process.approvalID(thread: "C", turn: "T") == nil, "ambiguous requests")
    do {
        try process.respond(thread: "A", turn: "T", request: b, approved: true)
        throw TestFailure.assertion("cross-thread response")
    } catch JSONRPCProcessError.invalidTarget {}
    try process.respond(thread: "B", turn: "T", request: b, approved: false)
    try process.respond(thread: "A", turn: "T", request: a, approved: true)
    let result = try process.request(method: "test/responses", params: [:])
    let replies = result["responses"] as? [[Any]] ?? []
    try expect(replies.count == 2 && replies[0][0] as? String == "17" &&
               replies[0][1] as? String == "decline" && replies[1][0] as? Int == 17 &&
               replies[1][1] as? String == "accept", "original RPC IDs and decisions")
    for method in ["test/hang", "test/exit", "test/oversize"] {
        do {
            _ = try process.request(method: method, params: [:])
            throw TestFailure.assertion("unexpected RPC success")
        } catch JSONRPCProcessError.timedOut where method == "test/hang" {
        } catch JSONRPCProcessError.notRunning where method == "test/exit" {
        } catch JSONRPCProcessError.responseTooLarge where method == "test/oversize" {}
        Thread.sleep(forTimeInterval: 0.3)
        _ = try process.request(method: "test/events", params: [:])
        let current = process.approvalID(thread: "A", turn: "T")
        try expect(current != nil && current != a, "recovered child and discarded old approvals")
    }
}
