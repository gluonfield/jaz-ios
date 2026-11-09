import Foundation

enum DeviceAuthError: LocalizedError, Equatable {
    case invalidResponse
    case decoding(String)
    case http(status: Int, message: String)
    case pairingExpired
    case malformedRegisterResponse

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The server returned an invalid response."
        case let .decoding(message):
            return "Could not parse the server response: \(message)"
        case let .http(_, message):
            return message
        case .pairingExpired:
            return "Pairing request expired. Scan a fresh QR code from your other Jaz device."
        case .malformedRegisterResponse:
            return "Server returned an unexpected device registration response."
        }
    }
}

/// Outcome of `POST /v1/devices/register` or `POST /v1/devices/pairing-requests`.
enum DeviceRegistrationOutcome: Equatable {
    /// Authorized root-key registration: token issued immediately.
    case approved(token: String, deviceID: String)
    /// A pairing request was created and must be approved from another device.
    /// `secret` is the one-shot pairing secret to be used for polling and discarded.
    case pending(pairingID: String, secret: String, deviceID: String)
}

/// Result of `GET /v1/devices/pairing-requests/{id}?secret=...`.
enum DevicePairingPollOutcome: Equatable {
    case approved(token: String)
    case pending
    case expired
    case rejected
}

/// Talks to the jaz device-auth endpoints. Does NOT use `APIClient` because:
/// - register requires the root key as bearer, only for that one path
/// - pairing-requests is fully unauthenticated
/// - X-Jaz-* identity headers must only be attached to these endpoints
final class DeviceAuthService {
    private let session: URLSession
    private let headers: [String: String]

    init(identityHeaders: [String: String], session: URLSession? = nil) {
        self.headers = identityHeaders
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            configuration.waitsForConnectivity = true
            self.session = URLSession(configuration: configuration, delegate: BackendRedirectDelegate.shared, delegateQueue: nil)
        }
    }

    /// Registers this device with the server.
    ///
    /// When `rootKey` is provided, calls `POST /v1/devices/register` with it as the bearer.
    /// The server returns `200 {device, token}` for an authorized root key.
    ///
    /// When `rootKey` is nil, falls back to the public `POST /v1/devices/pairing-requests`
    /// which always creates a pairing request needing approval.
    func register(baseURL: String, rootKey: String?) async throws -> DeviceRegistrationOutcome {
        if let rootKey, !rootKey.isEmpty {
            return try await postRegister(baseURL: baseURL, rootKey: rootKey)
        }
        return try await postPairingRequest(baseURL: baseURL)
    }

    func pollPairing(baseURL: String, pairingID: String, secret: String) async throws -> DevicePairingPollOutcome {
        let normalized = BackendSettings.normalizeBaseURL(baseURL)
        guard let components = URLComponents(string: normalized + "/v1/devices/pairing-requests/\(pairingID)") else {
            throw DeviceAuthError.invalidResponse
        }
        guard let url = components.url else { throw DeviceAuthError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(secret, forHTTPHeaderField: "X-Jaz-Pairing-Secret")
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)

        let (data, response) = try await session.backendData(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceAuthError.invalidResponse }

        switch http.statusCode {
        case 200:
            let dto = try decode(PollResponseDTO.self, from: data)
            if dto.pairing?.status == "rejected" {
                return .rejected
            }
            if dto.pairing?.status == "expired" {
                return .expired
            }
            if let token = dto.token, !token.isEmpty {
                return .approved(token: token)
            }
            return .pending
        case 202:
            return .pending
        case 410:
            return .expired
        default:
            throw DeviceAuthError.http(status: http.statusCode, message: errorMessage(from: data, response: http))
        }
    }

    // MARK: - Internal

    private func postRegister(baseURL: String, rootKey: String) async throws -> DeviceRegistrationOutcome {
        var request = try makeRequest(baseURL: baseURL, path: "/v1/devices/register")
        request.setValue("Bearer \(rootKey)", forHTTPHeaderField: "Authorization")
        return try await performRegistration(request: request)
    }

    private func postPairingRequest(baseURL: String) async throws -> DeviceRegistrationOutcome {
        let request = try makeRequest(baseURL: baseURL, path: "/v1/devices/pairing-requests")
        return try await performRegistration(request: request)
    }

    private func makeRequest(baseURL: String, path: String) throws -> URLRequest {
        guard let url = URL(string: BackendSettings.normalizeBaseURL(baseURL) + path) else {
            throw DeviceAuthError.invalidResponse
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(ClientPlatformHeader.mobile, forHTTPHeaderField: ClientPlatformHeader.name)
        request.httpBody = Data("{}".utf8)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return request
    }

    private func performRegistration(request: URLRequest) async throws -> DeviceRegistrationOutcome {
        let (data, response) = try await session.backendData(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeviceAuthError.invalidResponse }
        guard http.statusCode == 200 || http.statusCode == 202 else {
            throw DeviceAuthError.http(status: http.statusCode, message: errorMessage(from: data, response: http))
        }
        let dto = try decode(RegisterResponseDTO.self, from: data)
        if let token = dto.token, !token.isEmpty, let device = dto.device {
            return .approved(token: token, deviceID: device.id)
        }
        if let pairing = dto.pairing,
           let secret = dto.pairing_secret,
           !secret.isEmpty,
           let deviceID = pairing.device_id ?? pairing.device?.id ?? dto.device?.id {
            return .pending(pairingID: pairing.id, secret: secret, deviceID: deviceID)
        }
        throw DeviceAuthError.malformedRegisterResponse
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw DeviceAuthError.decoding(error.localizedDescription)
        }
    }

    private func errorMessage(from data: Data, response: HTTPURLResponse) -> String {
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let message = body["error"] as? String,
           !message.isEmpty {
            return message
        }
        return "\(response.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))"
    }
}

// MARK: - Wire DTOs

private struct RegisterResponseDTO: Decodable {
    let device: DeviceDTO?
    let token: String?
    let pairing: PairingDTO?
    let pairing_secret: String?
}

private struct PollResponseDTO: Decodable {
    let pairing: PairingDTO?
    let token: String?
}

private struct DeviceDTO: Decodable {
    let id: String
}

private struct PairingDTO: Decodable {
    let id: String
    let status: String?
    let device_id: String?
    let device: DeviceDTO?
}
