import Foundation
import CryptoKit
import UIKit

enum ClientPlatformHeader {
    static let name = "X-Jaz-Client-Platform"
    static let mobile = "mobile"
}

struct DeviceProfile: Hashable, Sendable {
    var name: String
    var kind: String
    var platform: String
    var family: String
    var model: String
    var appVersion: String
}

/// Ed25519-based device identity persisted in the Keychain.
///
/// The backend (jaz Go server, internal/deviceauth/service.go) requires every
/// `POST /v1/devices/register` and `POST /v1/devices/pairing-requests` call to
/// carry X-Jaz-* headers identifying the device. The Device-ID is `hex(SHA256(rawPublicKey))`
/// (lowercase) and the public key is base64.RawURLEncoding of the 32-byte Ed25519 key.
@MainActor
final class DeviceIdentity {
    private static let keychainService = "jaz.deviceIdentity"
    private static let privateKeyAccount = "ed25519.privateKey.v1"

    let privateKey: Curve25519.Signing.PrivateKey
    let publicKeyBase64URL: String
    let deviceID: String

    init() {
        let key = Self.loadOrCreatePrivateKey()
        self.privateKey = key
        let raw = key.publicKey.rawRepresentation
        self.publicKeyBase64URL = Self.base64URL(raw)
        self.deviceID = Self.hexDigest(raw)
    }

    var profile: DeviceProfile {
        let device = UIDevice.current
        let bundle = Bundle.main
        let version = (bundle.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.0.0"
        let build = (bundle.infoDictionary?["CFBundleVersion"] as? String) ?? "0"
        return DeviceProfile(
            name: device.name,
            kind: "mobile",
            platform: device.systemName,
            family: Self.familyName(device.userInterfaceIdiom),
            model: Self.hardwareIdentifier(),
            appVersion: "\(version) (\(build))"
        )
    }

    /// Headers required on `POST /v1/devices/register` and `POST /v1/devices/pairing-requests`.
    func registrationHeaders() -> [String: String] {
        let p = profile
        return [
            "X-Jaz-Device-ID": deviceID,
            "X-Jaz-Device-Public-Key": publicKeyBase64URL,
            "X-Jaz-Device-Name": p.name,
            "X-Jaz-Device-Kind": p.kind,
            "X-Jaz-Device-Platform": p.platform,
            "X-Jaz-Device-Family": p.family,
            "X-Jaz-Device-Model": p.model,
            "X-Jaz-App-Version": p.appVersion,
        ]
    }

    // MARK: - Key persistence

    private static func loadOrCreatePrivateKey() -> Curve25519.Signing.PrivateKey {
        if let stored = KeychainStore.read(service: keychainService, account: privateKeyAccount),
           let data = Data(base64Encoded: stored),
           let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: data) {
            return key
        }
        let key = Curve25519.Signing.PrivateKey()
        KeychainStore.write(
            key.rawRepresentation.base64EncodedString(),
            service: keychainService,
            account: privateKeyAccount
        )
        return key
    }

    // MARK: - Encoding helpers

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func hexDigest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func familyName(_ idiom: UIUserInterfaceIdiom) -> String {
        switch idiom {
        case .phone: return "iPhone"
        case .pad: return "iPad"
        case .mac: return "Mac"
        case .vision: return "Vision"
        case .tv: return "Apple TV"
        case .carPlay: return "CarPlay"
        case .unspecified: return "Apple"
        @unknown default: return "Apple"
        }
    }

    private static func hardwareIdentifier() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        let value = withUnsafeBytes(of: &systemInfo.machine) { buffer -> String in
            guard let pointer = buffer.baseAddress?.assumingMemoryBound(to: CChar.self)
            else { return "" }
            return String(cString: pointer)
        }
        return value.isEmpty ? "unknown" : value
    }
}
