//
//  PairingService.swift
//  BabyMonitor
//
//  The token server's API, and the only place the app talks HTTP. The LiveKit
//  API secret lives on the far end of these calls and never in the app.
//

import Foundation

/// What the app needs to join its room. Fetched, never typed.
struct SessionCredentials: Equatable {
    let url: String
    let token: String
    let room: String
}

struct PairingToken: Equatable {
    let token: String
    let expiresAt: Date
}

struct PairingStatus: Equatable {
    let isPaired: Bool
    /// Changes on every successful pair. The baby's pairing screen watches this
    /// rather than `isPaired`, because re-pairing from the nursery starts from
    /// an already-paired device.
    let pairingID: String?
    /// True exactly once, on the poll that first sees a pairing that displaced a
    /// different parent device.
    let replacedPrevious: Bool
}

enum PairingError: LocalizedError, Equatable {
    /// The server has no pairing for this device — it was replaced, or never made.
    case unpaired
    /// The scanned code was superseded or timed out.
    case codeExpired
    /// The scanned QR isn't one of ours at all.
    case notAPairingCode
    case serverUnreachable
    case serverNotConfigured
    case server(String)

    var errorDescription: String? {
        switch self {
        case .unpaired:
            "This device is no longer paired — scan to pair again."
        case .codeExpired:
            "Code expired — scan the fresh one on the baby device."
        case .notAPairingCode:
            "That isn't a Laylay pairing code."
        case .serverUnreachable:
            "Can't reach the server. Check your internet, then try again."
        case .serverNotConfigured:
            "No server address set. Put the deployed URL in ServerConfig.swift."
        case let .server(code):
            "The server refused the request (\(code))."
        }
    }
}

struct PairingService: Sendable {
    let baseURL: URL

    init(baseURL: URL = ServerConfig.baseURL) {
        self.baseURL = baseURL
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        // Short enough that "server unreachable" appears while the parent is still
        // looking at the screen, long enough for a cold Railway container.
        configuration.timeoutIntervalForRequest = 12
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }()

    // MARK: - Endpoints

    /// Called on every launch. The server upserts, so a reinstall re-registers the
    /// same UUID and walks straight back into its existing pairing.
    func register(deviceID: String, role: AppRole) async throws {
        _ = try await post(
            "/register",
            body: ["device_id": deviceID, "role": role.rawValue],
            as: OKResponse.self
        )
    }

    /// Baby side. Issuing supersedes every older token for this device.
    func issuePairingToken(deviceID: String) async throws -> PairingToken {
        let response = try await post(
            "/pairing-token",
            body: ["device_id": deviceID],
            as: PairingTokenResponse.self
        )
        return PairingToken(
            token: response.token,
            expiresAt: Date(timeIntervalSince1970: response.expires_at / 1000)
        )
    }

    /// Baby side, polled while the pairing screen is open — how the nursery phone
    /// learns it was paired without the parent phone ever talking to it directly.
    func pairingStatus(deviceID: String) async throws -> PairingStatus {
        let response = try await post(
            "/pairing-status",
            body: ["device_id": deviceID],
            as: PairingStatusResponse.self
        )
        return PairingStatus(
            isPaired: response.paired,
            pairingID: response.pairing_id,
            replacedPrevious: response.replaced_previous
        )
    }

    /// Parent side, once, with a token just read off the nursery screen.
    @discardableResult
    func pair(token: String, parentID: String) async throws -> Bool {
        let response = try await post(
            "/pair",
            body: ["token": token, "parent_id": parentID],
            as: PairResponse.self
        )
        return response.replaced
    }

    /// Both roles, from Settings. Deletes the pairing record. Idempotent — a
    /// device that already holds no pairing has got what it asked for.
    func unpair(deviceID: String) async throws {
        _ = try await post("/unpair", body: ["device_id": deviceID], as: OKResponse.self)
    }

    /// Both roles. `PairingError.unpaired` means "go back to pairing".
    func sessionToken(deviceID: String) async throws -> SessionCredentials {
        let response = try await post(
            "/session-token",
            body: ["device_id": deviceID],
            as: SessionTokenResponse.self
        )
        return SessionCredentials(url: response.url, token: response.token, room: response.room)
    }

    // MARK: - Transport

    private func post<Response: Decodable>(
        _ path: String,
        body: [String: String],
        as _: Response.Type
    ) async throws -> Response {
        guard ServerConfig.isConfigured else { throw PairingError.serverNotConfigured }
        guard let url = URL(string: baseURL.absoluteString + path) else {
            throw PairingError.serverNotConfigured
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch {
            throw PairingError.serverUnreachable
        }

        guard let http = response as? HTTPURLResponse else { throw PairingError.serverUnreachable }

        guard (200 ..< 300).contains(http.statusCode) else {
            throw Self.error(status: http.statusCode, body: data)
        }

        do {
            return try JSONDecoder().decode(Response.self, from: data)
        } catch {
            throw PairingError.server("bad response")
        }
    }

    private static func error(status: Int, body: Data) -> PairingError {
        let code = (try? JSONDecoder().decode(ErrorResponse.self, from: body))?.error

        switch (status, code) {
        case (403, "unpaired"):
            return .unpaired
        // 410 is a real code past its life; 404 is one this server never issued.
        // The parent is told the same thing either way — go read the fresh one.
        case (410, _), (404, "invalid_token"):
            return .codeExpired
        default:
            return .server(code ?? "HTTP \(status)")
        }
    }

    // MARK: - Wire shapes

    private struct OKResponse: Decodable { let ok: Bool }
    private struct ErrorResponse: Decodable { let error: String }
    private struct PairResponse: Decodable { let replaced: Bool }
    private struct PairingStatusResponse: Decodable {
        let paired: Bool
        let pairing_id: String?
        let replaced_previous: Bool
    }

    private struct PairingTokenResponse: Decodable {
        let token: String
        /// Epoch milliseconds, as the server stores it.
        let expires_at: Double
    }

    private struct SessionTokenResponse: Decodable {
        let url: String
        let token: String
        let room: String
    }
}
