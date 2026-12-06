import CryptoKit
import DeviceCheck
import Foundation

// Device proof for AI translation pages (docs/features/cloud-translation.md, 2026-12-06 (d)). The server asks for it only
// when it turns proofs on; then a device first seen after that gets its first pages once it shows it runs the real app
// (App Attest) on hardware Apple hasn't marked as already given them (DeviceCheck's two bits, kept across reinstalls).

/// What the device sends to `POST /v1/attest`.
struct DeviceProof: Sendable, Equatable {
    var challenge: String
    /// App Attest: the key's id and its attestation object, base64. Not on a Mac or in the simulator.
    var keyId: String?
    var attestation: String?
    /// DeviceCheck token, base64.
    var deviceToken: String?
    /// A build from Xcode: App Attest and DeviceCheck answer from Apple's development environment.
    var development = false

    var body: [String: Any] {
        var body: [String: Any] = ["platform": "ios", "challenge": challenge]
        if let keyId, let attestation { body["keyId"] = keyId; body["attestation"] = attestation }
        if let deviceToken { body["deviceToken"] = deviceToken }
        if development { body["development"] = true }
        return body
    }
}

protocol DeviceProver: Sendable {
    /// The device can make some proof.
    var isAvailable: Bool { get }
    func proof(for challenge: String) async throws -> DeviceProof
}

/// App Attest and DeviceCheck. A new App Attest key is made each time a proof is sent (at most once a launch, and only
/// until the server has one); the key is used for this attestation only.
struct AppleDeviceProver: DeviceProver {
    var isAvailable: Bool { DCAppAttestService.shared.isSupported || DCDevice.current.isSupported }

    func proof(for challenge: String) async throws -> DeviceProof {
        var proof = DeviceProof(challenge: challenge)
        #if DEBUG
        proof.development = true
        #endif
        if DCDevice.current.isSupported, let token = try? await DCDevice.current.generateToken() {
            proof.deviceToken = token.base64EncodedString()
        }
        let service = DCAppAttestService.shared
        if service.isSupported, let keyId = try? await service.generateKey() {
            // The server checks that the attestation's nonce carries SHA-256 of the challenge.
            let hash = Data(SHA256.hash(data: Data(challenge.utf8)))
            if let attestation = try? await service.attestKey(keyId, clientDataHash: hash) {
                proof.keyId = keyId
                proof.attestation = attestation.base64EncodedString()
            }
        }
        guard proof.deviceToken != nil || proof.attestation != nil else { throw CloudTranslationError.server }
        return proof
    }
}
