import CryptoKit
import Security
import Foundation
import ProductContracts
import ProductPet

enum LANBridgeError: Error {
    case invalidResponse
    case rejected(Int)
    case certificateMismatch
}

// Each ephemeral session is scoped to one paired device. Only explicit first
// pairing can learn a new leaf, and subsequent challenges must match it.
private final class DeviceTrust: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var pinned: String?
    private var mismatch = false

    init(fingerprint: String?) { pinned = fingerprint }

    var fingerprint: String? { lock.withLock { pinned } }
    var rejected: Bool { lock.withLock { mismatch } }

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        let actual = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let allowed = lock.withLock {
            if pinned == nil { pinned = actual }
            mismatch = pinned != actual
            return !mismatch
        }
        if allowed {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

final class LANBridge: @unchecked Sendable, PetDeviceClient {
    private let baseURL: URL
    private let pairingLock = NSLock()
    private var pairingCode: String

    private let trust: DeviceTrust
    private let session: URLSession

    init(baseURL: URL, pairingCode: String, certificateSHA256: String) {
        self.baseURL = baseURL
        self.pairingCode = pairingCode
        trust = DeviceTrust(fingerprint: certificateSHA256)
        session = Self.makeSession(trust)
    }

    private init(firstPair baseURL: URL, pairingCode: String) {
        self.baseURL = baseURL
        self.pairingCode = pairingCode
        trust = DeviceTrust(fingerprint: nil)
        session = Self.makeSession(trust)
    }

    private static func makeSession(_ trust: DeviceTrust) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 1
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: trust, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    static func verifyDevice(_ config: Configuration) async throws -> String {
        guard let url = config.deviceURL, let pairing = config.pairingCode,
              case .verifyDevice = config.command else {
            throw ConfigurationError.usage
        }
        let client = config.certificateSHA256.map {
            LANBridge(baseURL: url, pairingCode: pairing, certificateSHA256: $0)
        } ?? LANBridge(firstPair: url, pairingCode: pairing)
        let data = try await client.request(method: "GET", path: "api/v1/status", timeout: 15)
        struct DeviceStatus: Decodable { let product: String }
        guard try JSONDecoder().decode(DeviceStatus.self, from: data).product == "Cardputer Codex Companion",
              let fingerprint = client.trust.fingerprint else {
            throw LANBridgeError.invalidResponse
        }
        return fingerprint
    }

    func updatePairing(_ pairing: String, revision: UInt32) {
        guard PairingConfigWriter.validPairing(pairing) else {
            return
        }
        pairingLock.lock()
        pairingCode = pairing
        pairingLock.unlock()
    }

    func post(_ snapshot: CompanionSnapshot) async throws {
        let data = try JSONEncoder().encode(snapshot)
        let response = try await request(
            method: "POST",
            path: "api/v1/companion/status",
            headers: ["Content-Type": "application/json"],
            body: data
        )
        struct Receipt: Decodable {
            let accepted: Bool
            let accepted_sequence: UInt64?
        }
        let receipt = try JSONDecoder().decode(Receipt.self, from: response)
        guard receipt.accepted,
              receipt.accepted_sequence == nil || receipt.accepted_sequence == snapshot.sequence else {
            throw LANBridgeError.invalidResponse
        }
    }

    func pollAction() async throws -> RemoteActionEnvelope {
        let data = try await request(
            method: "GET",
            path: "api/v1/companion/action",
            headers: ["X-Companion-Protocol": "2"]
        )
        return try JSONDecoder().decode(
            RemoteActionEnvelope.self,
            from: data
        )
    }

    func petStatus() async throws -> DevicePetStatus {
        let data = try await request(
            method: "GET",
            path: "api/v1/companion/pet"
        )
        return try JSONDecoder().decode(DevicePetStatus.self, from: data)
    }

    func beginPetUpload(_ bundle: PetBundle) async throws -> PetUploadReceipt {
        struct Request: Encodable {
            let petID: String
            let formatVersion: UInt16
            let length: Int
            let sha256: String

            enum CodingKeys: String, CodingKey {
                case length, sha256
                case petID = "pet_id"
                case formatVersion = "format_version"
            }
        }
        let body = try JSONEncoder().encode(
            Request(
                petID: bundle.petID,
                formatVersion: PetBundle.schemaVersion,
                length: bundle.data.count,
                sha256: bundle.uploadDigestHex
            )
        )
        let data = try await request(
            method: "POST",
            path: "api/v1/companion/pet/begin",
            headers: ["Content-Type": "application/json"],
            body: body,
            timeout: 15
        )
        return try JSONDecoder().decode(PetUploadReceipt.self, from: data)
    }

    func putPetChunk(
        transactionID: String,
        offset: Int,
        data: Data
    ) async throws {
        let digest = Data(SHA256.hash(data: data))
            .map { String(format: "%02x", $0) }
            .joined()
        _ = try await request(
            method: "PUT",
            path: "api/v1/companion/pet/chunk",
            headers: [
                "Content-Type": "application/octet-stream",
                "X-Pet-Transaction": transactionID,
                "X-Pet-Offset": String(offset),
                "X-Pet-Chunk-SHA256": digest
            ],
            body: data,
            timeout: 15
        )
    }

    func commitPetUpload(
        transactionID: String
    ) async throws -> DevicePetStatus {
        let body = try JSONEncoder().encode(
            ["transaction_id": transactionID]
        )
        let data = try await request(
            method: "POST",
            path: "api/v1/companion/pet/commit",
            headers: ["Content-Type": "application/json"],
            body: body,
            timeout: 15
        )
        return try JSONDecoder().decode(DevicePetStatus.self, from: data)
    }

    private func request(
        method: String,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 5
    ) async throws -> Data {
        guard baseURL.scheme?.lowercased() == "https" else {
            throw ConfigurationError.invalidDeviceURL
        }
        var request = URLRequest(url: baseURL.appending(path: path), timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        request.allHTTPHeaderFields = headers
        request.setValue(pairingLock.withLock { pairingCode }, forHTTPHeaderField: "X-Cardputer-Pairing")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw LANBridgeError.invalidResponse
            }
            guard (200..<300).contains(http.statusCode) else {
                throw LANBridgeError.rejected(http.statusCode)
            }
            return data
        } catch where trust.rejected {
            throw LANBridgeError.certificateMismatch
        }
    }
}
