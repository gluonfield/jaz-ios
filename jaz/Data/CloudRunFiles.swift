import CryptoKit
import Foundation

/// Pure path, digest, and URL validation helpers for Cloud run uploads and 0-pod file previews.
enum CloudRunFilePath {
    nonisolated static let maxUploadSizeBytes = 100 * 1024 * 1024
    static let filePreviewReadLimit = 1024 * 1024

    private static let segmentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))

    static func normalizeUploadRelpath(_ rawName: String) throws -> String {
        let candidate = rawName.trimmed.isEmpty ? "attachment" : rawName
        return try normalizeRelpath(candidate)
    }

    static func normalizeRelpath(_ rawPath: String, runID: String? = nil) throws -> String {
        guard !rawPath.contains("\0") else {
            throw APIError.http(status: 400, message: "Invalid file path.")
        }
        var value = rawPath.trimmed
        // A '?' or '#' in a filesystem path belongs to the filename. Only
        // URL destinations have a query or fragment, and decode them once.
        if let url = URLComponents(string: value) {
            let scheme = url.scheme?.lowercased()
            if scheme == "file" {
                value = url.path
            } else if scheme == "http" || scheme == "https" || value.hasPrefix("/v1/runs/") {
                guard let file = extractRunFileComponents(from: url.percentEncodedPath), file.runID == runID else {
                    throw APIError.http(status: 400, message: "Invalid file path.")
                }
                value = file.relpath
            }
        }
        value = value.replacingOccurrences(of: "\\", with: "/")
        guard !value.contains("\0") else {
            throw APIError.http(status: 400, message: "Invalid file path.")
        }
        if value == "/workspace" {
            value = ""
        } else if value.hasPrefix("/workspace/") {
            value = String(value.dropFirst("/workspace/".count))
        }
        var parts: [String] = []
        for rawSegment in value.drop(while: { $0 == "/" }).split(separator: "/", omittingEmptySubsequences: false) {
            let segment = String(rawSegment)
            if segment.isEmpty || segment == "." {
                continue
            }
            if segment == ".." {
                guard !parts.isEmpty else {
                    throw APIError.http(status: 400, message: "Invalid file path.")
                }
                parts.removeLast()
                continue
            }
            parts.append(segment)
        }
        guard !parts.isEmpty else {
            throw APIError.http(status: 400, message: "File path is required.")
        }
        return parts.joined(separator: "/")
    }

    static func runFilePath(runID: String, relpath: String) throws -> String {
        let normalized = try normalizeRelpath(relpath, runID: runID)
        let encodedRun = runID.addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? runID
        let encodedPath = normalized
            .split(separator: "/")
            .map { String($0).addingPercentEncoding(withAllowedCharacters: segmentAllowed) ?? String($0) }
            .joined(separator: "/")
        return "/v1/runs/\(encodedRun)/files/\(encodedPath)"
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func resolveExternalURL(_ raw: String, relativeTo base: URL?, errorMessage: String) throws -> URL {
        let trimmed = raw.trimmed
        guard !trimmed.isEmpty, !trimmed.contains("\0") else {
            throw APIError.http(status: 502, message: errorMessage)
        }
        let resolved: URL?
        if trimmed.hasPrefix("/") {
            guard !trimmed.hasPrefix("//"), !trimmed.hasPrefix("/\\") else {
                throw APIError.http(status: 502, message: errorMessage)
            }
            resolved = URL(string: trimmed, relativeTo: base)?.absoluteURL
        } else {
            resolved = URL(string: trimmed)
        }
        guard let url = resolved,
              BackendSettings.isSecureConnection(url.absoluteString),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.user == nil,
              components.password == nil
        else {
            throw APIError.http(status: 502, message: errorMessage)
        }
        return url
    }

    static func decodeFilePreview(data: Data, relpath: String) -> SessionFileRead {
        let truncated = data.count > filePreviewReadLimit
        let sample = truncated ? data.prefix(filePreviewReadLimit) : data[...]
        var isBinary = sample.contains(0)
        var content: String?
        if !isBinary {
            if let decoded = String(bytes: sample, encoding: .utf8) {
                content = decoded
            } else {
                isBinary = true
            }
        }
        return SessionFileRead(
            path: "/workspace/\(relpath)",
            relativePath: relpath,
            content: isBinary ? nil : content,
            size: data.count,
            binary: isBinary,
            truncated: truncated
        )
    }

    static func extractRunFileComponents(from path: String) -> (runID: String, relpath: String)? {
        let prefix = "/v1/runs/"
        guard path.hasPrefix(prefix) else { return nil }
        let remainder = path.dropFirst(prefix.count)
        guard let marker = remainder.range(of: "/files/") else { return nil }
        let rawRunID = String(remainder[..<marker.lowerBound])
        let rawRelpath = String(remainder[marker.upperBound...])
        let runID = (rawRunID.removingPercentEncoding ?? rawRunID).trimmed
        let relpath = rawRelpath.removingPercentEncoding ?? rawRelpath
        guard !runID.isEmpty, !relpath.isEmpty, runID != ".", runID != "..",
              !runID.contains("/"), !runID.contains("\\") else { return nil }
        return (runID, relpath)
    }
}

extension CloudSessionRepository {
    func uploadAttachment(
        sessionID: String, attachment: AttachmentUpload, progress: @escaping UploadProgress
    ) async throws -> Attachment {
        guard attachment.data.count <= CloudRunFilePath.maxUploadSizeBytes else {
            throw APIError.http(status: 413, message: "Upload exceeds 100 MiB limit.")
        }
        let runID = await resolveRunID(for: sessionID)
        let relpath = try CloudRunFilePath.normalizeUploadRelpath(attachment.name)
        let contentType = attachment.mimeType?.trimmed.nilIfEmpty ?? "application/octet-stream"
        let sha256 = CloudRunFilePath.sha256Hex(attachment.data)

        let presigned: CloudPresignUploadResponse = try await client.post(
            Self.pathComponentPath(["v1", "runs", runID, "uploads", "presign"]),
            body: CloudPresignUploadRequest(
                relpath: relpath,
                contentType: contentType,
                sha256: sha256,
                sizeBytes: attachment.data.count
            )
        )
        let putURL = try CloudRunFilePath.resolveExternalURL(
            presigned.putURL,
            relativeTo: URL(string: client.baseURL),
            errorMessage: "Upload presign URL must use HTTPS or loopback."
        )
        let uploadContentType = presigned.contentType?.trimmed.nilIfEmpty ?? contentType
        var putRequest = URLRequest(url: putURL)
        putRequest.httpMethod = "PUT"
        putRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        putRequest.httpShouldHandleCookies = false
        var hasContentType = false
        for (header, value) in presigned.headers ?? [:] {
            if header.caseInsensitiveCompare("Authorization") == .orderedSame ||
                header.caseInsensitiveCompare("Cookie") == .orderedSame {
                continue
            }
            if header.caseInsensitiveCompare("Content-Type") == .orderedSame {
                hasContentType = true
            }
            putRequest.setValue(value, forHTTPHeaderField: header)
        }
        if !hasContentType {
            putRequest.setValue(uploadContentType, forHTTPHeaderField: "Content-Type")
        }

        let (putResponseData, putResponse) = try await client.uploadSession.upload(
            for: putRequest,
            from: attachment.data,
            delegate: UploadProgressDelegate(progress)
        )
        guard let putHTTP = putResponse as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        guard (200..<300).contains(putHTTP.statusCode) else {
            let detail = Self.httpErrorMessage(from: putResponseData, response: putHTTP)
            throw APIError.http(status: putHTTP.statusCode, message: "Upload storage rejected file (\(detail)).")
        }

        let finalRelpath = try CloudRunFilePath.normalizeRelpath(
            presigned.relpath.trimmed.nilIfEmpty ?? relpath,
            runID: runID
        )
        let committed: CloudCommitUploadResponse = try await client.post(
            Self.pathComponentPath(["v1", "runs", runID, "uploads", "commit"]),
            body: CloudCommitUploadRequest(
                inputID: presigned.inputID,
                relpath: finalRelpath,
                objectKey: presigned.objectKey,
                sha256: sha256,
                sizeBytes: attachment.data.count,
                contentType: uploadContentType
            )
        )
        let committedRelpath = try CloudRunFilePath.normalizeRelpath(committed.relpath, runID: runID)
        recordAttachmentRelpath(committedRelpath, for: sessionID, attachmentID: committed.inputID)
        return Attachment(
            id: committed.inputID,
            name: attachment.name,
            mimeType: committed.contentType,
            size: committed.sizeBytes,
            uri: try CloudRunFilePath.runFilePath(runID: runID, relpath: committedRelpath),
            serverPath: "/workspace/\(committedRelpath)"
        )
    }

    func sessionFile(sessionID: String, path: String) async throws -> SessionFileRead {
        let (data, cleanRelpath) = try await fetchCloudRunFileData(sessionID: sessionID, path: path)
        return CloudRunFilePath.decodeFilePreview(data: data, relpath: cleanRelpath)
    }

    func attachmentData(sessionID: String, attachmentID: String, uri: String? = nil) async throws -> Data {
        // Room events and cached messages may render before a history request
        // has populated the repository. Their run-file URI is self-contained.
        if let uri, let url = URLComponents(string: uri),
           let file = CloudRunFilePath.extractRunFileComponents(from: url.percentEncodedPath) {
            return try await fetchRunFile(runID: file.runID, relpath: file.relpath, inputID: attachmentID)
        }
        guard let path = attachmentRelpath(for: sessionID, attachmentID: attachmentID) ?? uri?.trimmed.nilIfEmpty else {
            throw APIError.http(status: 404, message: "Attachment not found.")
        }
        let runID = await resolveRunID(for: sessionID)
        return try await fetchRunFile(runID: runID, relpath: path, inputID: attachmentID)
    }

    func sessionFileData(sessionID: String, path: String) async throws -> Data {
        try await fetchCloudRunFileData(sessionID: sessionID, path: path).data
    }

    func authenticatedData(for url: URL) async throws -> Data {
        guard let relativePath = APIClient.sameOriginPath(for: url, baseURL: client.baseURL) else {
            throw APIError.invalidURL(url.absoluteString)
        }
        if let address = URLComponents(string: relativePath),
           let file = CloudRunFilePath.extractRunFileComponents(from: address.percentEncodedPath) {
            let inputID = address.queryItems?.first { $0.name == "input_id" }?.value
            return try await fetchRunFile(runID: file.runID, relpath: file.relpath, inputID: inputID)
        }
        return try await fetchAuthenticatedBytes(path: relativePath)
    }

    private func fetchCloudRunFileData(sessionID: String, path: String) async throws -> (data: Data, relpath: String) {
        let runID = await resolveRunID(for: sessionID)
        let cleanRelpath = try CloudRunFilePath.normalizeRelpath(path, runID: runID)
        let data = try await fetchRunFile(runID: runID, relpath: cleanRelpath)
        return (data, cleanRelpath)
    }

    private func fetchRunFile(runID: String, relpath: String, inputID: String? = nil) async throws -> Data {
        let basePath = try CloudRunFilePath.runFilePath(runID: runID, relpath: relpath)
        func download(ticket: String?) async throws -> Data {
            // The upload ID selects the immutable attachment even after a
            // different file has replaced it at the same workspace path.
            let query = [
                inputID?.nilIfEmpty.map { URLQueryItem(name: "input_id", value: $0) },
                ticket?.nilIfEmpty.map { URLQueryItem(name: "ticket", value: $0) }
            ].compactMap { $0 }
            return try await fetchAuthenticatedBytes(path: Self.queryPath(basePath, queryItems: query))
        }

        let ticket = await ensureFreshResourceTicket()
        do {
            return try await download(ticket: ticket)
        } catch let APIError.http(status, _) where status == 401 {
            let refreshed = await refreshResourceTicket(replacing: ticket)
            guard refreshed != ticket else {
                throw APIError.http(status: 401, message: "File preview authorization expired.")
            }
            return try await download(ticket: refreshed)
        }
    }

    private func fetchAuthenticatedBytes(path: String) async throws -> Data {
        let (data, http) = try await client.getResource(path)
        if (200..<300).contains(http.statusCode) {
            return data
        }
        if [301, 302, 303, 307, 308].contains(http.statusCode),
           TeleportTransport.loginURL(in: http) == nil,
           let location = http.value(forHTTPHeaderField: "Location")?.trimmed,
           !location.isEmpty {
            let redirectURL = try CloudRunFilePath.resolveExternalURL(
                location,
                relativeTo: http.url ?? URL(string: client.baseURL),
                errorMessage: "File preview redirect URL must use HTTPS or loopback."
            )
            // Never forward Jaz Bearer credentials or session cookies to object storage.
            var redirectRequest = URLRequest(url: redirectURL)
            redirectRequest.httpMethod = "GET"
            redirectRequest.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            redirectRequest.httpShouldHandleCookies = false
            let (finalData, finalResponse) = try await client.session.data(
                for: redirectRequest,
                delegate: BackendRedirectDelegate.shared
            )
            guard let finalHTTP = finalResponse as? HTTPURLResponse else {
                throw APIError.invalidResponse
            }
            guard (200..<300).contains(finalHTTP.statusCode) else {
                throw APIError.http(status: finalHTTP.statusCode, message: Self.httpErrorMessage(from: finalData, response: finalHTTP))
            }
            return finalData
        }
        throw APIError.http(status: http.statusCode, message: Self.httpErrorMessage(from: data, response: http))
    }

    private static func httpErrorMessage(from data: Data, response: HTTPURLResponse) -> String {
        if let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = body["error"] as? String,
           !error.isEmpty {
            return error
        }
        return "\(response.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))"
    }
}
