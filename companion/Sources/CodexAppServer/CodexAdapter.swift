import Foundation
import ProductContracts

public final class CodexAdapter {
    private let rpc: CodexRPCClient
    private let telemetryReader: CodexTelemetryReader
    private var threads: [[String: Any]] = []
    private var selectedIndex = 0
    private var manualThread: String?
    private var sequence: UInt64 = 0
    private var turnCache: (id: String, updated: Int?, expires: ContinuousClock.Instant, turn: String?)?

    public init(rpc: CodexRPCClient = JSONRPCProcess()) {
        self.rpc = rpc
        self.telemetryReader = CodexTelemetryReader(rpc: rpc)
    }

    public func start() throws {
        try rpc.start()
    }

    public func snapshot() throws -> CompanionSnapshot {
        let result = try rpc.request(
            method: "thread/list",
            params: [
                "limit": 50,
                "sortKey": "updated_at",
                "sortDirection": "desc"
            ]
        )
        threads = result["data"] as? [[String: Any]] ?? []
        if let manualThread,
           let index = threads.firstIndex(where: { $0["id"] as? String == manualThread }) {
            selectedIndex = index
        } else {
            manualThread = nil
            selectedIndex = threads.firstIndex(where: {
                (($0["status"] as? [String: Any])?["type"] as? String) == "active"
            }) ?? 0
        }
        sequence += 1
        guard !threads.isEmpty else {
            turnCache = nil
            return CompanionSnapshot(
                sequence: sequence,
                sessionID: "",
                title: "NO SESSION",
                cwd: "-",
                state: "idle",
                approvals: 0,
                inputs: 0
            )
        }
        let selected = threads[selectedIndex]
        let telemetry = try? telemetryReader.read(
            thread: selected,
            now: Date()
        )
        return normalize(selected, telemetry: telemetry)
    }

    public func perform(_ action: RemoteAction) throws {
        switch action {
        case .none:
            return
        case .selectNext, .selectPrevious:
            guard !threads.isEmpty else { throw JSONRPCProcessError.invalidTarget }
            let delta = action == .selectNext ? 1 : -1
            selectedIndex = (selectedIndex + threads.count + delta) % threads.count
            manualThread = threads[selectedIndex]["id"] as? String
        case .interrupt, .approve, .reject, .newSession, .provideInput:
            throw JSONRPCProcessError.invalidTarget
        }
    }

    public func performBound(
        _ action: RemoteAction,
        snapshot: CompanionSnapshot,
        deadline: ContinuousClock.Instant? = nil
    ) throws {
        turnCache = nil
        let id = snapshot.sessionID
        guard !id.isEmpty, threads.indices.contains(selectedIndex),
              threads[selectedIndex]["id"] as? String == id,
              let turn = snapshot.turnID, !turn.isEmpty,
              try currentTurn(id) == turn,
              deadline.map({ ContinuousClock.now < $0 }) ?? true else {
            throw JSONRPCProcessError.invalidTarget
        }
        switch action {
        case .interrupt:
            _ = try rpc.request(
                method: "turn/interrupt", params: ["threadId": id, "turnId": turn]
            )
        case .approve, .reject:
            guard snapshot.approvals == 1, let handle = snapshot.requestID, !handle.isEmpty,
                  rpc.approvalID(thread: id, turn: turn) == handle else {
                throw JSONRPCProcessError.invalidTarget
            }
            try rpc.respond(thread: id, turn: turn, request: handle, approved: action == .approve)
        default:
            throw JSONRPCProcessError.invalidTarget
        }
    }

    private func normalize(
        _ thread: [String: Any],
        telemetry: CodexTelemetry?
    ) -> CompanionSnapshot {
        let status = thread["status"] as? [String: Any] ?? [:]
        let flags = status["activeFlags"] as? [String] ?? []
        let title = (thread["name"] as? String).flatMap {
            $0.isEmpty ? nil : $0
        } ?? (thread["preview"] as? String) ?? "Codex session"
        let id = thread["id"] as? String ?? ""
        let turn: String?
        if status["type"] as? String == "active", !id.isEmpty {
            let updated = thread["updatedAt"] as? Int
            if let cached = turnCache, cached.id == id, cached.updated == updated,
               ContinuousClock.now < cached.expires {
                turn = cached.turn
            } else {
                // thread/read includes history. Cache only the display hint, never authorization.
                turn = try? currentTurn(id)
                turnCache = (id, updated, .now.advanced(by: .seconds(10)), turn)
            }
        } else {
            turnCache = nil
            turn = nil
        }
        let approval = turn.flatMap { rpc.approvalID(thread: id, turn: $0) }
        return CompanionSnapshot(
            sequence: sequence,
            sessionID: thread["id"] as? String ?? "",
            title: title,
            cwd: thread["cwd"] as? String ?? "-",
            state: status["type"] as? String ?? "unknown",
            approvals: flags.contains("waitingOnApproval") ? 1 : 0,
            inputs: flags.contains("waitingOnUserInput") ? 1 : 0,
            petState: PetState.resolve(
                sessionState: status["type"] as? String ?? "unknown",
                flags: flags
            ),
            model: telemetry?.model,
            thinkingLevel: telemetry?.thinkingLevel,
            fast: telemetry?.fast,
            limits: telemetry?.limits,
            turnID: turn,
            requestID: flags.contains("waitingOnApproval") ? approval : nil
        )
    }

    private func currentTurn(_ id: String) throws -> String {
        let result = try rpc.request(
            method: "thread/read", params: ["threadId": id, "includeTurns": true]
        )
        guard let thread = result["thread"] as? [String: Any],
              thread["id"] as? String == id,
              let turns = thread["turns"] as? [[String: Any]] else {
            throw JSONRPCProcessError.invalidTarget
        }
        let active = turns.filter { $0["status"] as? String == "inProgress" }
        guard active.count == 1, let turn = active[0]["id"] as? String, !turn.isEmpty else {
            throw JSONRPCProcessError.invalidTarget
        }
        return turn
    }
}
