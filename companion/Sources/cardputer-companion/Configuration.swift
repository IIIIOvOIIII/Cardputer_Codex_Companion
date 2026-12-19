import Foundation
import ProductContracts

enum ConfigurationError: Error {
    case usage
    case invalidDeviceURL
    case invalidPairingCode
    case pairingRequired
    case invalidDuration
}

struct CompanionConfigFile: Decodable {
    let certificateSHA256: String?
    let device: String
    let pairing: String
    let pinRevision: UInt32?

    enum CodingKeys: String, CodingKey {
        case device, pairing
        case certificateSHA256 = "certificate_sha256"
        case pinRevision = "pin_revision"
    }
}

struct Configuration {
    enum Command {
        case version
        case doctor
        case doctorAudio
        case audioDeviceStatus
        case installAudioDriver
        case uninstallAudioDriver
        case run
        case verifyDevice
        case audioProbe(duration: Int, metricsURL: URL)
    }

    let command: Command
    let deviceURL: URL?
    let pairingCode: String?
    let configURL: URL?
    let pinRevision: UInt32
    var certificateSHA256: String?

    static func parse(_ arguments: [String]) throws -> Configuration {
        let productCommand: CompanionCommand
        do {
            productCommand = try CompanionCommand.parse(arguments)
        } catch {
            throw ConfigurationError.usage
        }
        if productCommand == .version {
            return Configuration(
                command: .version,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .doctor {
            return Configuration(
                command: .doctor,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .doctorAudio {
            return Configuration(
                command: .doctorAudio,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .audioDeviceStatus {
            return Configuration(
                command: .audioDeviceStatus,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .installAudioDriver {
            return Configuration(
                command: .installAudioDriver,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .uninstallAudioDriver {
            return Configuration(
                command: .uninstallAudioDriver,
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        if productCommand == .audioProbe {
            guard arguments.count == 5,
                  arguments[1] == "--duration",
                  let duration = Int(arguments[2]),
                  (10...1800).contains(duration),
                  arguments[3] == "--metrics" else {
                throw ConfigurationError.invalidDuration
            }
            return Configuration(
                command: .audioProbe(
                    duration: duration,
                    metricsURL: URL(fileURLWithPath: arguments[4])
                ),
                deviceURL: nil,
                pairingCode: nil,
                configURL: nil,
                pinRevision: 0
            )
        }
        let configURL: URL?
        let data: Data
        if productCommand == .run, arguments.count == 3, arguments[1] == "--config" {
            let file = URL(fileURLWithPath: arguments[2])
            configURL = file
            data = try Data(contentsOf: file)
        } else if productCommand == .pairDevice || productCommand == .checkDevice {
            configURL = nil
            data = FileHandle.standardInput.readDataToEndOfFile()
        } else {
            throw ConfigurationError.usage
        }
        let config = try JSONDecoder().decode(CompanionConfigFile.self, from: data)
        guard let device = URL(string: config.device), isLANDeviceURL(device) else {
            throw ConfigurationError.invalidDeviceURL
        }
        guard PairingConfigWriter.validPairing(config.pairing) else {
            throw ConfigurationError.invalidPairingCode
        }
        let fingerprint = config.certificateSHA256?.lowercased()
        if let fingerprint {
            guard fingerprint.utf8.count == 64,
                  fingerprint.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) })
            else { throw ConfigurationError.pairingRequired }
        } else if productCommand != .pairDevice {
            throw ConfigurationError.pairingRequired
        }
        return Configuration(
            command: productCommand == .run ? .run : .verifyDevice,
            deviceURL: device,
            pairingCode: config.pairing,
            configURL: configURL,
            pinRevision: config.pinRevision ?? 0,
            certificateSHA256: fingerprint
        )
    }

    private static func isLANDeviceURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              ["", "/"].contains(url.path),
              let host = url.host?.lowercased() else {
            return false
        }
        if host.hasSuffix(".local") { return true }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = labels.compactMap { UInt8($0) }
        guard labels.count == 4, parts.count == 4,
              parts.map(String.init).joined(separator: ".") == host else {
            return false
        }
        return parts[0] == 10 ||
            (parts[0] == 192 && parts[1] == 168) ||
            (parts[0] == 172 && (16...31).contains(parts[1]))
    }
}
