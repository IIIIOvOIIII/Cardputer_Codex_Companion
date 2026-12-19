import Darwin
import Foundation
import ProductContracts

public final class CodexTelemetryReader {
    private let rpc: CodexRPCClient
    private var cachedConfig: (time: Date, values: [String: Any])?
    private var tail: RolloutTail?
    private var lastRateAttempt: Date?
    private var lastRateSuccess: Date?
    private var cachedLimits: [CodexLimitUsage] = []

    public init(rpc: CodexRPCClient) {
        self.rpc = rpc
    }

    public func read(
        thread: [String: Any],
        now: Date
    ) throws -> CodexTelemetry {
        let config: [String: Any]
        if let cachedConfig, (0..<30).contains(now.timeIntervalSince(cachedConfig.time)) {
            config = cachedConfig.values
        } else {
            let result = try rpc.request(method: "config/read", params: [:])
            config = result["config"] as? [String: Any] ?? result
            cachedConfig = (now, config)
        }
        let context = readLatestTurnContext(path: thread["path"] as? String)
        let model = context.model
            ?? config["model"] as? String
            ?? ""
        let thinking = context.effort
            ?? config["model_reasoning_effort"] as? String
            ?? ""
        let tier = (config["service_tier"] as? String)?.lowercased() ?? ""

        if shouldRefresh(now: now) {
            lastRateAttempt = now
            do {
                let result = try rpc.request(
                    method: "account/rateLimits/read",
                    params: [:]
                )
                cachedLimits = classify(result)
                lastRateSuccess = now
            } catch {
                // Session telemetry remains useful when the optional account
                // quota endpoint is temporarily unavailable.
            }
        }

        let limits: [CodexLimitUsage]
        if let success = lastRateSuccess,
           now.timeIntervalSince(success) <= 120 {
            limits = cachedLimits
        } else {
            limits = []
        }
        return CodexTelemetry(
            model: model,
            thinkingLevel: thinking,
            fast: tier == "priority" || tier == "fast",
            limits: limits
        )
    }

    private func shouldRefresh(now: Date) -> Bool {
        guard let lastRateAttempt else { return true }
        return now.timeIntervalSince(lastRateAttempt) >= 60
    }

    private func classify(_ result: [String: Any]) -> [CodexLimitUsage] {
        let raw = result["rateLimitsByLimitId"] as? [String: Any]
            ?? result["rateLimitsByLimitID"] as? [String: Any]
            ?? [:]
        var candidates: [Slot: [UInt8]] = [:]
        for value in raw.values {
            guard let bucket = value as? [String: Any],
                  let scope = classifyScope(bucket) else {
                continue
            }
            for key in ["primary", "secondary"] {
                guard let window = bucket[key] as? [String: Any],
                      let minutes = integer(window["windowDurationMins"]),
                      let limitWindow = classifyWindow(minutes),
                      let percent = integer(window["usedPercent"]),
                      (0...100).contains(percent) else {
                    continue
                }
                candidates[Slot(scope: scope, window: limitWindow), default: []]
                    .append(UInt8(percent))
            }
        }
        let order: [Slot] = [
            Slot(scope: .codex, window: .fiveHours),
            Slot(scope: .codex, window: .weekly),
            Slot(scope: .spark, window: .fiveHours),
            Slot(scope: .spark, window: .weekly)
        ]
        return order.compactMap { slot in
            guard let values = candidates[slot], values.count == 1,
                  let value = values.first else {
                return nil
            }
            return CodexLimitUsage(
                scope: slot.scope,
                window: slot.window,
                usedPercent: value
            )
        }
    }

    private func classifyScope(
        _ bucket: [String: Any]
    ) -> CodexLimitScope? {
        let identity = [
            bucket["limitId"] as? String,
            bucket["limitName"] as? String
        ]
        .compactMap { $0 }
        .map(normalizeIdentity)
        .joined(separator: " ")
        if identity.contains("gpt53codexspark") {
            return .spark
        }
        if identity.contains("codex") && !identity.contains("spark") {
            return .codex
        }
        return nil
    }

    private func classifyWindow(_ minutes: Int) -> CodexLimitWindow? {
        switch minutes {
        case 300:
            return .fiveHours
        case 10080:
            return .weekly
        default:
            return nil
        }
    }

    private func normalizeIdentity(_ value: String) -> String {
        String(
            value.lowercased().unicodeScalars.filter {
                CharacterSet.alphanumerics.contains($0)
            }
        )
    }

    private func integer(_ value: Any?) -> Int? {
        if let value = value as? Int {
            return value
        }
        if let value = value as? NSNumber {
            return value.intValue
        }
        return nil
    }

    private typealias TurnContext = (model: String?, effort: String?)

    private struct RolloutTail {
        let path: String
        let info: stat
        let resume: Int64
        let context: TurnContext
    }

    private func readLatestTurnContext(path: String?) -> TurnContext {
        guard let path, !path.isEmpty,
              let handle = FileHandle(forReadingAtPath: path) else {
            return (nil, nil)
        }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0 else { return (nil, nil) }
        let end = info.st_size
        let start = max(0, end - 8 * 1024 * 1024)
        var offset = start
        var skipFirst = start > 0
        var context: TurnContext = (nil, nil)
        if let tail, tail.path == path, tail.info.st_dev == info.st_dev,
           tail.info.st_ino == info.st_ino {
            if end == tail.info.st_size,
               info.st_mtimespec.tv_sec == tail.info.st_mtimespec.tv_sec,
               info.st_mtimespec.tv_nsec == tail.info.st_mtimespec.tv_nsec {
                return tail.context
            }
            if end > tail.info.st_size && tail.resume >= start {
                offset = tail.resume
                skipFirst = false
                context = tail.context
            }
        }
        do {
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: Int(end - offset)) ?? Data()
            guard data.count == Int(end - offset) else { return (nil, nil) }
            // The final line can be mid-write, even mid-codepoint. Re-read it on append.
            let complete = data.lastIndex(of: 10).map { $0 + 1 } ?? 0
            let begin = skipFirst ? (data.firstIndex(of: 10).map { $0 + 1 } ?? 0) : 0
            var cursor = complete
            while cursor > begin {
                let lineEnd = cursor - 1
                cursor = data[begin..<lineEnd].lastIndex(of: 10).map { $0 + 1 } ?? begin
                guard let event = try? JSONSerialization.jsonObject(
                    with: data[cursor..<lineEnd]
                ) as? [String: Any],
                event["type"] as? String == "turn_context",
                let payload = event["payload"] as? [String: Any] else { continue }
                context = (payload["model"] as? String, payload["effort"] as? String)
                break
            }
            tail = RolloutTail(
                path: path, info: info, resume: offset + Int64(complete), context: context
            )
            return context
        } catch {
            return (nil, nil)
        }
    }

    private struct Slot: Hashable {
        let scope: CodexLimitScope
        let window: CodexLimitWindow
    }
}
