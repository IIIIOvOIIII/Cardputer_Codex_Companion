import Foundation

public enum PetState: String, Codable, CaseIterable, Sendable {
    case idle
    case working
    case waiting
    case review
    case failed

    public static func resolve(
        sessionState: String,
        flags: [String]
    ) -> PetState {
        let normalized = sessionState
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
        if ["failed", "error", "cancelled"].contains(normalized) {
            return .failed
        }
        if normalized == "notloaded" ||
            flags.contains("waitingOnApproval") ||
            flags.contains("waitingOnUserInput") {
            return .waiting
        }
        if normalized == "review" || flags.contains("review") {
            return .review
        }
        if ["active", "running", "inprogress"].contains(normalized) {
            return .working
        }
        return .idle
    }
}

public struct CompanionSnapshot: Codable, Equatable, Sendable {
    public var turnID: String?
    public var requestID: String?
    public var instanceID: String?
    public var actionAck: UInt32?
    public var actionOK: Bool?
    public let type: String
    public let sequence: UInt64
    public let sessionID: String
    public let title: String
    public let cwd: String
    public let state: String
    public let approvals: UInt8
    public let inputs: UInt8
    public let petID: String
    public let petDigest: String
    public let petState: PetState
    public let model: String?
    public let thinkingLevel: String?
    public let fast: Bool?
    public let limits: [CodexLimitUsage]?

    enum CodingKeys: String, CodingKey {
        case turnID = "turn_id"
        case requestID = "request_id"
        case instanceID = "instance_id"
        case actionAck = "action_ack"
        case actionOK = "action_ok"
        case type, sequence, title, cwd, state, approvals, inputs
        case sessionID = "session_id"
        case petID = "pet_id"
        case petDigest = "pet_digest"
        case petState = "pet_state"
        case model, fast, limits
        case thinkingLevel = "thinking_level"
    }

    public init(
        sequence: UInt64,
        sessionID: String,
        title: String,
        cwd: String,
        state: String,
        approvals: UInt8,
        inputs: UInt8,
        petID: String = "",
        petDigest: String = "",
        petState: PetState = .idle,
        model: String? = nil,
        thinkingLevel: String? = nil,
        fast: Bool? = nil,
        limits: [CodexLimitUsage]? = nil,
        turnID: String? = nil,
        requestID: String? = nil
    ) {
        self.type = "snapshot"
        self.turnID = turnID
        self.requestID = requestID
        self.sequence = sequence
        self.sessionID = sessionID
        self.title = title
        self.cwd = cwd
        self.state = state
        self.approvals = approvals
        self.inputs = inputs
        self.petID = petID
        self.petDigest = petDigest
        self.petState = petState
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.fast = fast
        self.limits = limits.map { Array($0.prefix(4)) }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decodeIfPresent(String.self, forKey: .type)
            ?? "snapshot"
        turnID = try values.decodeIfPresent(String.self, forKey: .turnID)
        requestID = try values.decodeIfPresent(String.self, forKey: .requestID)
        instanceID = try values.decodeIfPresent(String.self, forKey: .instanceID)
        actionAck = try values.decodeIfPresent(UInt32.self, forKey: .actionAck)
        actionOK = try values.decodeIfPresent(Bool.self, forKey: .actionOK)
        sequence = try values.decode(UInt64.self, forKey: .sequence)
        sessionID = try values.decode(String.self, forKey: .sessionID)
        title = try values.decode(String.self, forKey: .title)
        cwd = try values.decode(String.self, forKey: .cwd)
        state = try values.decode(String.self, forKey: .state)
        approvals = try values.decode(UInt8.self, forKey: .approvals)
        inputs = try values.decode(UInt8.self, forKey: .inputs)
        petID = try values.decodeIfPresent(String.self, forKey: .petID) ?? ""
        petDigest = try values.decodeIfPresent(String.self, forKey: .petDigest)
            ?? ""
        petState = try values.decodeIfPresent(PetState.self, forKey: .petState)
            ?? .idle
        model = try values.decodeIfPresent(String.self, forKey: .model)
        thinkingLevel = try values.decodeIfPresent(
            String.self,
            forKey: .thinkingLevel
        )
        fast = try values.decodeIfPresent(Bool.self, forKey: .fast)
        limits = try values.decodeIfPresent(
            [CodexLimitUsage].self,
            forKey: .limits
        ).map { Array($0.prefix(4)) }
    }

    public func hasSameContent(as other: CompanionSnapshot) -> Bool {
        turnID == other.turnID && requestID == other.requestID &&
        sessionID == other.sessionID &&
            title == other.title &&
            cwd == other.cwd &&
            state == other.state &&
            approvals == other.approvals &&
            inputs == other.inputs &&
            petID == other.petID &&
            petDigest == other.petDigest &&
            petState == other.petState &&
            model == other.model &&
            thinkingLevel == other.thinkingLevel &&
            fast == other.fast &&
            limits == other.limits
    }

    public func withSequence(_ value: UInt64) -> CompanionSnapshot {
        CompanionSnapshot(
            sequence: value,
            sessionID: sessionID,
            title: title,
            cwd: cwd,
            state: state,
            approvals: approvals,
            inputs: inputs,
            petID: petID,
            petDigest: petDigest,
            petState: petState,
            model: model,
            thinkingLevel: thinkingLevel,
            fast: fast,
            limits: limits,
            turnID: turnID,
            requestID: requestID
        )
    }

    public func withPet(id: String, digest: String) -> CompanionSnapshot {
        CompanionSnapshot(
            sequence: sequence,
            sessionID: sessionID,
            title: title,
            cwd: cwd,
            state: state,
            approvals: approvals,
            inputs: inputs,
            petID: id,
            petDigest: digest,
            petState: petState,
            model: model,
            thinkingLevel: thinkingLevel,
            fast: fast,
            limits: limits,
            turnID: turnID,
            requestID: requestID
        )
    }
}

public enum RemoteAction: String, Codable, Sendable {
    case none
    case selectNext = "select_next"
    case selectPrevious = "select_previous"
    case newSession = "new"
    case interrupt
    case approve
    case reject
    case provideInput = "provide_input"
}

public struct RemoteActionEnvelope: Codable, Sendable {
    public let sequence: UInt64
    public let targetSequence: UInt64?
    public let instanceID: String?
    public let remainingMS: Int?
    public let action: RemoteAction
    public let needsSnapshot: Bool
    public let nextPairing: String?
    public let pinRevision: UInt32?

    enum CodingKeys: String, CodingKey {
        case instanceID = "instance_id"
        case targetSequence = "target_sequence"
        case remainingMS = "remaining_ms"
        case sequence, action
        case needsSnapshot = "needs_snapshot"
        case nextPairing = "next_pairing"
        case pinRevision = "pin_revision"
    }

    public var pairingMigration: PairingMigration? {
        guard let nextPairing, let pinRevision else {
            return nil
        }
        return PairingMigration(
            nextPairing: nextPairing,
            pinRevision: pinRevision
        )
    }
}

// Only a receipt for the exact snapshot on screen authorizes a side effect.
// Record the outcome before doing more I/O so loss of the reply never repeats it.
public struct CompanionDelivery {
    public let instance = UUID().uuidString
    public private(set) var confirmed: CompanionSnapshot?
    private var sequence: UInt64 = 0
    private var receipt: (id: UInt32, success: Bool)?
    private var force = false

    public init() {}

    public mutating func handle(
        _ command: RemoteActionEnvelope,
        elapsed: Duration,
        execute: (RemoteAction, CompanionSnapshot?) throws -> Void
    ) {
        force = force || command.needsSnapshot
        guard command.action != .none else { return }
        let navigation = command.action == .selectNext || command.action == .selectPrevious
        if command.instanceID == nil && navigation {
            try? execute(command.action, nil)
            return
        }
        guard let id = UInt32(exactly: command.sequence), id != 0 else { return }
        force = true
        if receipt?.id == id { return }
        receipt = (id, false)
        guard let target = confirmed, command.instanceID == instance,
              command.targetSequence == target.sequence,
              let ttl = command.remainingMS, (1...8000).contains(ttl),
              elapsed < .milliseconds(ttl) else { return }
        do {
            try execute(command.action, navigation ? nil : target)
            receipt = (id, true)
        } catch {
            // The negative receipt is sent on the next successful snapshot.
        }
    }

    public mutating func outgoing(_ value: CompanionSnapshot) -> CompanionSnapshot? {
        if !force, let confirmed, confirmed.hasSameContent(as: value) { return nil }
        sequence += 1
        var next = value.withSequence(sequence)
        next.instanceID = instance
        next.actionAck = receipt?.id
        next.actionOK = receipt?.success
        force = true
        return next
    }

    public mutating func accepted(_ value: CompanionSnapshot) {
        confirmed = value
        force = false
    }
}
