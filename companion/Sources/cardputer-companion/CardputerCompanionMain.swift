import ApplicationServices
import CodexAppServer
import Foundation
import ProductContracts
import ProductAudio
import ProductGATT
import ProductPet
import ProductUnicode

@main
struct CardputerCompanionMain {
    static func main() async {
        do {
            let configuration = try Configuration.parse(
                Array(CommandLine.arguments.dropFirst())
            )
            switch configuration.command {
            case .version:
                print("cardputer-companion 1.5.0")
            case .doctor:
                doctor()
            case .doctorAudio:
                try await AudioDriverOperations.doctor()
            case .audioDeviceStatus:
                let present = CoreAudioDeviceCatalog.containsInputDevice(
                    named: "Cardputer Codex Microphone"
                )
                print(present ? "PRESENT" : "ABSENT")
                Foundation.exit(present ? 0 : 1)
            case .installAudioDriver:
                try AudioDriverOperations.install()
            case .uninstallAudioDriver:
                try AudioDriverOperations.uninstall()
            case .verifyDevice:
                print(try await LANBridge.verifyDevice(configuration))
            case .run:
                try await run(configuration)
            case .audioProbe(let duration, let metricsURL):
                try await audioProbe(
                    duration: duration,
                    metricsURL: metricsURL
                )
            }
        } catch ConfigurationError.pairingRequired {
            FileHandle.standardError.write(Data("Device pairing required. Run ./install.sh install --re-pair.\n".utf8))
            Foundation.exit(78)
        } catch LANBridgeError.certificateMismatch {
            FileHandle.standardError.write(Data("Device certificate mismatch. Verify the device before pairing again.\n".utf8))
            Foundation.exit(77)
        } catch LANBridgeError.rejected(let status) {
            FileHandle.standardError.write(Data("Device HTTP-\(status)\n".utf8))
            Foundation.exit(1)
        } catch ConfigurationError.invalidDuration {
            usage()
            Foundation.exit(64)
        } catch ConfigurationError.usage {
            usage()
            Foundation.exit(64)
        } catch AudioDriverOperationError.requiresSudo {
            FileHandle.standardError.write(
                Data(
                    (
                        "cardputer-companion: audio driver mutation " +
                            "requires sudo\n"
                    ).utf8
                )
            )
            Foundation.exit(77)
        } catch {
            let message = (error as NSError).localizedDescription
            FileHandle.standardError.write(
                Data("cardputer-companion: \(message)\n".utf8)
            )
            Foundation.exit(1)
        }
    }

    private static func run(_ configuration: Configuration) async throws {
        guard let deviceURL = configuration.deviceURL,
              let pairingCode = configuration.pairingCode,
              let certificateSHA256 = configuration.certificateSHA256 else {
            throw ConfigurationError.usage
        }
        let adapter = CodexAdapter()
        // The RPC client retries its handshake on the first subsequent read.
        do { try adapter.start() } catch {
            FileHandle.standardError.write(Data("Codex unavailable, retrying on sync\n".utf8))
        }
        let audioBridge = AudioBridgeCoordinator()
        let receiver = ProductGATTReceiver()
        let audioRecovery = AudioBridgeRecoveryPolicy()
        audioBridge.readinessHandler = { ready in
            switch audioRecovery.bridgeReadinessChanged(ready) {
            case .none:
                break
            case .restartReceiverWithAudio:
                receiver.stop()
                receiver.start(audioSink: audioBridge)
            case .suspendAudio:
                receiver.suspendAudioSink()
            case .resumeAudio:
                receiver.resumeAudioSink()
            }
        }
        _ = audioBridge.reconnectIfNeeded()
        receiver.start(
            audioSink: audioRecovery.receiverWillStart()
                ? audioBridge
                : nil
        )
        defer {
            receiver.stop()
            audioBridge.stop()
        }
        let bridge = LANBridge(
            baseURL: deviceURL,
            pairingCode: pairingCode,
            certificateSHA256: certificateSHA256
        )
        let petSync = PetSyncCoordinator(
            reader: PetSelectionReader(),
            transcoder: PetTranscoder()
        )
        var delivery = CompanionDelivery()
        var synchronizedPet = PetSyncResult(
            petID: "",
            digest: "",
            errorCode: nil
        )
        let clock = ContinuousClock()
        var petSyncCadence = PetSyncCadence()
        var pinRevision = configuration.pinRevision
        print("Cardputer Companion running for \(deviceURL.host ?? "LAN device")")
        while !Task.isCancelled {
            if !audioBridge.isReady {
                _ = audioBridge.reconnectIfNeeded()
            }
            let now = clock.now
            var petAttemptedThisLoop = false
            if petSyncCadence.shouldAttempt(
                at: now,
                forced: false,
                attemptedThisLoop: petAttemptedThisLoop
            ) {
                synchronizedPet = await petSync.synchronize(client: bridge)
                petSyncCadence.record(result: synchronizedPet, at: now)
                petAttemptedThisLoop = true
                reportPetSync(synchronizedPet)
            }
            do {
                let pollStart = clock.now
                let action = try await bridge.pollAction()
                if let migration = action.pairingMigration,
                   migration.pinRevision > pinRevision {
                    if let configURL = configuration.configURL {
                        try PairingConfigWriter.persist(
                            migration,
                            to: configURL
                        )
                    } else {
                        FileHandle.standardError.write(
                            Data(
                                (
                                    "pairing migration is process-only; " +
                                        "update the command-line config\n"
                                ).utf8
                            )
                        )
                    }
                    bridge.updatePairing(
                        migration.nextPairing,
                        revision: migration.pinRevision
                    )
                    pinRevision = migration.pinRevision
                }
                delivery.handle(action, elapsed: pollStart.duration(to: clock.now)) { kind, target in
                    if let target {
                        try adapter.performBound(
                            kind, snapshot: target,
                            deadline: pollStart.advanced(by: .milliseconds(action.remainingMS ?? 0))
                        )
                    } else {
                        try adapter.perform(kind)
                    }
                }
                if petSyncCadence.shouldAttempt(
                    at: now,
                    forced: action.needsSnapshot,
                    attemptedThisLoop: petAttemptedThisLoop
                ) {
                    synchronizedPet = await petSync.synchronize(client: bridge)
                    petSyncCadence.record(result: synchronizedPet, at: now)
                    petAttemptedThisLoop = true
                    reportPetSync(synchronizedPet)
                }
                let currentSnapshot = try adapter.snapshot().withPet(
                    id: synchronizedPet.petID,
                    digest: synchronizedPet.digest
                )
                try await postSnapshotIfChanged(
                    currentSnapshot,
                    bridge: bridge,
                    delivery: &delivery
                )
            } catch {
                FileHandle.standardError.write(
                    Data("sync warning: \(error)\n".utf8)
                )
            }
            try await Task.sleep(for: .seconds(2))
        }
        withExtendedLifetime(receiver) {}
    }

    private static func reportPetSync(_ result: PetSyncResult) {
        if let errorCode = result.errorCode {
            FileHandle.standardError.write(
                Data(
                    (
                        "pet sync warning: \(errorCode); " +
                            "retry in 5 seconds\n"
                    ).utf8
                )
            )
        } else {
            FileHandle.standardOutput.write(
                Data(
                    (
                        "pet sync: \(result.petID); " +
                            "next check in 30 seconds\n"
                    ).utf8
                )
            )
        }
    }

    private static func postSnapshotIfChanged(
        _ current: CompanionSnapshot,
        bridge: LANBridge,
        delivery: inout CompanionDelivery
    ) async throws {
        guard let snapshot = delivery.outgoing(current) else { return }
        try await bridge.post(snapshot)
        delivery.accepted(snapshot)
    }

    private static func doctor() {
        let codexAvailable = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":")
            .map(String.init)
            .contains(where: {
                FileManager.default.isExecutableFile(
                    atPath: URL(fileURLWithPath: $0)
                        .appending(path: "codex").path
                )
            }) ?? false
        let injector = UnicodeInjector()
        print("Codex CLI: \(codexAvailable ? "OK" : "MISSING")")
        print(
            "Accessibility: \(injector.accessibilityTrusted ? "OK" : "PERMISSION REQUIRED")"
        )
        print(
            "Secure Input: \(injector.secureInputActive ? "ACTIVE" : "INACTIVE")"
        )
        print("Bluetooth: checked when run starts")
        print("LAN: provide an RFC1918 or .local Cardputer URL")
    }

    private struct AudioProbeReport: Encodable {
        let durationSeconds: Int
        let capturedFrames: UInt64
        let receivedFrames: UInt64
        let decodedFrames: UInt64
        let rejectedFrames: UInt64
        let outputSamples: UInt64
        let sinkShortWrites: UInt64
        let stalledWindows: Int
        let sourceOverruns: UInt64
        let transportDrops: UInt64
        let sequenceGaps: UInt64
        let maxGapMs: UInt64
        let sampleRateHz: Int
        let bleReconnects: UInt64
        let signalPeak: Int32
        let signalRms: Double
        let nonzeroSamplePercent: Double

        enum CodingKeys: String, CodingKey {
            case durationSeconds = "duration_seconds"
            case capturedFrames = "captured_frames"
            case receivedFrames = "received_frames"
            case decodedFrames = "decoded_frames"
            case rejectedFrames = "rejected_frames"
            case outputSamples = "output_samples"
            case sinkShortWrites = "sink_short_writes"
            case stalledWindows = "stalled_windows"
            case sourceOverruns = "source_overruns"
            case transportDrops = "transport_drops"
            case sequenceGaps = "sequence_gaps"
            case maxGapMs = "max_gap_ms"
            case sampleRateHz = "sample_rate_hz"
            case bleReconnects = "ble_reconnects"
            case signalPeak = "signal_peak"
            case signalRms = "signal_rms"
            case nonzeroSamplePercent = "nonzero_sample_percent"
        }
    }

    private static func audioProbe(
        duration: Int,
        metricsURL: URL
    ) async throws {
        let receiver = ProductGATTReceiver()
        let audioBridge = AudioBridgeCoordinator()
        defer {
            receiver.stop()
            audioBridge.stop()
        }
        var sinkGate = AudioProbeSinkGate(timeoutSeconds: 30)
        bridgeLoop: while true {
            let bridgeReady = audioBridge.reconnectIfNeeded()
            switch sinkGate.observe(bridgeReady: bridgeReady) {
            case .waiting:
                try await Task.sleep(for: .seconds(1))
            case .ready:
                break bridgeLoop
            case .timedOut:
                throw AudioProbeError.audioBridgeUnavailable
            }
        }
        receiver.start(audioSink: audioBridge)
        print("Audio probe ready; USB HIL will start capture")
        var startGate = AudioProbeStartGate(timeoutSeconds: 120)
        startLoop: while true {
            try await Task.sleep(for: .seconds(1))
            let metrics = receiver.audioMetrics
            switch startGate.observe(receivedFrames: metrics.receivedFrames) {
            case .waiting:
                continue
            case .started:
                print("Audio capture started; beginning \(duration)-second gate")
                break startLoop
            case .timedOut:
                throw AudioProbeError.captureStartTimedOut
            }
        }
        let baseline = receiver.audioMetrics
        let startedAt = DispatchTime.now().uptimeNanoseconds
        let deadline = AudioProbeDeadline(
            durationSeconds: duration,
            startedAtNanoseconds: startedAt
        )
        var nextReportSecond = 5
        var lastPipeline = baseline.pipeline
        var stalledWindows = 0
        var lastWindowSecond = 0
        while true {
            let remaining = deadline.remainingNanoseconds(
                at: DispatchTime.now().uptimeNanoseconds
            )
            if remaining == 0 {
                break
            }
            try await Task.sleep(
                for: .nanoseconds(Int64(min(remaining, 1_000_000_000)))
            )
            let elapsedSeconds = Int(
                (DispatchTime.now().uptimeNanoseconds - startedAt)
                    / 1_000_000_000
            )
            let value = receiver.audioMetrics
            if elapsedSeconds > lastWindowSecond {
                if value.pipeline.outputSamples == lastPipeline.outputSamples ||
                    value.pipeline.decodedFrames == lastPipeline.decodedFrames {
                    stalledWindows += 1
                }
                lastPipeline = value.pipeline
                lastWindowSecond = elapsedSeconds
            }
            if elapsedSeconds >= nextReportSecond {
                print(
                    "audio metrics: received=" +
                    "\(value.receivedFrames - baseline.receivedFrames) " +
                    "gaps=" +
                    "\(value.pipeline.sequenceGaps - baseline.pipeline.sequenceGaps) " +
                    "max_gap_ms=\(value.maximumGapMilliseconds)"
                )
                nextReportSecond =
                    (elapsedSeconds / 5 + 1) * 5
            }
        }
        let metrics = receiver.audioMetrics
        let receivedFrames = metrics.receivedFrames - baseline.receivedFrames
        let sequenceGaps =
            metrics.pipeline.sequenceGaps - baseline.pipeline.sequenceGaps
        let signalValueCount =
            metrics.pipeline.signalValueCount -
            baseline.pipeline.signalValueCount
        let signalNonzeroValues =
            metrics.pipeline.signalNonzeroValues -
            baseline.pipeline.signalNonzeroValues
        let signalSquareSum =
            metrics.pipeline.signalSquareSum -
            baseline.pipeline.signalSquareSum
        let signalRms = signalValueCount == 0
            ? 0
            : sqrt(signalSquareSum / Double(signalValueCount))
        let nonzeroSamplePercent = signalValueCount == 0
            ? 0
            : Double(signalNonzeroValues) * 100 /
                Double(signalValueCount)
        let report = AudioProbeReport(
            durationSeconds: duration,
            capturedFrames: receivedFrames + sequenceGaps,
            receivedFrames: receivedFrames,
            decodedFrames: metrics.pipeline.decodedFrames - baseline.pipeline.decodedFrames,
            rejectedFrames: metrics.pipeline.rejectedFrames - baseline.pipeline.rejectedFrames,
            outputSamples: metrics.pipeline.outputSamples - baseline.pipeline.outputSamples,
            sinkShortWrites: metrics.pipeline.sinkShortWrites - baseline.pipeline.sinkShortWrites,
            stalledWindows: stalledWindows,
            sourceOverruns: 0,
            transportDrops: 0,
            sequenceGaps: sequenceGaps,
            maxGapMs: metrics.maximumGapMilliseconds,
            sampleRateHz: metrics.sampleRateHertz,
            bleReconnects: metrics.reconnects - baseline.reconnects,
            signalPeak: metrics.pipeline.signalPeak,
            signalRms: signalRms,
            nonzeroSamplePercent: nonzeroSamplePercent
        )
        let data = try JSONEncoder().encode(report)
        try FileManager.default.createDirectory(
            at: metricsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: metricsURL, options: .atomic)
        print("Audio probe metrics: \(metricsURL.path)")
    }

    private enum AudioProbeError: Error {
        case audioBridgeUnavailable
        case captureStartTimedOut
    }

    private static func usage() {
        FileHandle.standardError.write(
            Data(
                """
                usage:
                  cardputer-companion --version
                  cardputer-companion doctor
                  cardputer-companion doctor audio
                  cardputer-companion audio-device-status
                  sudo cardputer-companion install-audio-driver
                  sudo cardputer-companion uninstall-audio-driver
                  cardputer-companion audio-probe --duration 600 --metrics PATH
                  cardputer-companion run --config ~/Library/Application\\ Support/CardputerCodexCompanion/config.json

                """.utf8
            )
        )
    }
}
