import Foundation

enum APIError: LocalizedError {
    case invalidURL
    case http(Int, String)
    case decoding(Error)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL: return "Invalid URL"
        case .http(let code, let body): return "HTTP \(code): \(body)"
        case .decoding(let err): return "Decode error: \(err.localizedDescription)"
        case .emptyResponse: return "Empty response"
        }
    }
}

final class APIClient {
    static let shared = APIClient()

    var baseURL: URL
    private let session: URLSession
    private let decoder: JSONDecoder
    private let encoder: JSONEncoder

    init(baseURL: URL = URL(string: "http://127.0.0.1:8511")!) {
        self.baseURL = baseURL
        let config = URLSessionConfiguration.default
        config.httpCookieAcceptPolicy = .always
        config.httpShouldSetCookies = true
        config.httpCookieStorage = HTTPCookieStorage.shared
        config.timeoutIntervalForRequest = 120
        self.session = URLSession(configuration: config)
        self.decoder = JSONDecoder()
        self.encoder = JSONEncoder()
    }

    func health() async throws -> Bool {
        let (data, response) = try await session.data(from: baseURL.appendingPathComponent("api/health"))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return false }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["status"] as? String == "ok"
    }

    func setSession(userId: String) async throws -> SessionResponse {
        try await post("/api/session", body: ["user_id": userId])
    }

    func clearCookies() {
        guard let storage = session.configuration.httpCookieStorage else { return }
        let cookies = storage.cookies(for: baseURL) ?? storage.cookies ?? []
        for cookie in cookies {
            storage.deleteCookie(cookie)
        }
    }

    func getSession() async throws -> SessionResponse? {
        let url = baseURL.appendingPathComponent("api/session")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        if http.statusCode == 204 || data.isEmpty { return nil }
        if http.statusCode == 200 {
            if String(data: data, encoding: .utf8) == "null" { return nil }
            return try decoder.decode(SessionResponse.self, from: data)
        }
        throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
    }

    func getConfig() async throws -> AppConfig {
        try await get("/api/config")
    }

    func patchDefaults(_ fields: [String: Any]) async throws {
        let _: [String: Bool] = try await patch("/api/config/defaults", body: fields)
    }

    func listTasks() async throws -> [AgentTask] {
        let res: TasksResponse = try await get("/api/tasks")
        return res.tasks
    }

    func searchTasks(_ query: String) async throws -> [AgentTask] {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        let res: TasksResponse = try await get("/api/tasks/search?q=\(encoded)")
        return res.tasks
    }

    func compactTask(_ id: String) async throws -> CompactResult {
        try await post("/api/tasks/\(id)/compact", body: [:])
    }

    func cancelTask(_ id: String) async throws {
        struct Reply: Codable { var ok: Bool }
        let _: Reply = try await post("/api/tasks/\(id)/cancel", body: [:])
    }

    func createTask(
        title: String = "New task",
        modelName: String? = nil,
        skills: [String]? = nil,
        mcpServers: [String]? = nil,
        guardrailEnabled: Bool = false,
        memoryEnabled: Bool = false
    ) async throws -> AgentTask {
        var body: [String: Any] = [
            "title": title,
            "guardrail_enabled": guardrailEnabled,
            "memory_enabled": memoryEnabled,
        ]
        if let modelName { body["model_name"] = modelName }
        if let skills { body["skills"] = skills }
        if let mcpServers { body["mcp_servers"] = mcpServers }
        return try await post("/api/tasks", body: body)
    }

    func patchTask(_ id: String, fields: [String: Any]) async throws -> AgentTask {
        try await patch("/api/tasks/\(id)", body: fields)
    }

    func deleteTask(_ id: String) async throws {
        let _: [String: Bool] = try await delete("/api/tasks/\(id)")
    }

    func getMessages(_ taskId: String) async throws -> [ChatMessage] {
        let res: MessagesResponse = try await get("/api/tasks/\(taskId)/messages")
        return res.messages
    }

    func uploadImage(fileURL: URL) async throws -> FileUploadResult {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: baseURL.appendingPathComponent("api/files/upload"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let filename = fileURL.lastPathComponent
        let data = try Data(contentsOf: fileURL)
        let mime = mimeType(for: fileURL)

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (respData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
        return try decoder.decode(FileUploadResult.self, from: respData)
    }

    struct LoadFileResult: Codable {
        var fileName: String
        var workspacePath: String

        enum CodingKeys: String, CodingKey {
            case fileName = "file_name"
            case workspacePath = "workspace_path"
        }
    }

    /// Copies a file into the session storage; the agent reads it by absolute path.
    func loadFile(fileURL: URL) async throws -> LoadFileResult {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: baseURL.appendingPathComponent("api/files/load"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileURL.lastPathComponent)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mimeType(for: fileURL))\r\n\r\n".data(using: .utf8)!)
        body.append(try Data(contentsOf: fileURL))
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (respData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
        return try decoder.decode(LoadFileResult.self, from: respData)
    }

    struct RagUploadResult: Codable {
        var ok: Bool
        var fileName: String
        var s3Key: String
        var url: String?
        var message: String

        enum CodingKeys: String, CodingKey {
            case ok, message, url
            case fileName = "file_name"
            case s3Key = "s3_key"
        }
    }

    func uploadToRag(fileURL: URL) async throws -> RagUploadResult {
        let boundary = "Boundary-\(UUID().uuidString)"
        var request = URLRequest(url: baseURL.appendingPathComponent("api/rag/upload"))
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 300

        let filename = fileURL.lastPathComponent
        let data = try Data(contentsOf: fileURL)
        let mime = mimeType(for: fileURL)

        var body = Data()
        body.append("--\(boundary)\r\n".data(using: .utf8)!)
        body.append("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n".data(using: .utf8)!)
        body.append("Content-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        body.append(data)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        request.httpBody = body

        let (respData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, String(data: respData, encoding: .utf8) ?? "")
        }
        return try decoder.decode(RagUploadResult.self, from: respData)
    }

    /// Stream chat SSE events. Awaits `onEvent` so the UI can finish a turn before returning.
    func streamChat(
        taskId: String,
        prompt: String,
        files: [String],
        onEvent: @escaping (StreamEvent) async -> Void
    ) async throws {
        let url = baseURL.appendingPathComponent("api/tasks/\(taskId)/chat")
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 600
        let payload: [String: Any] = ["prompt": prompt, "files": files]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, "SSE failed")
        }

        for try await line in bytes.lines {
            if Task.isCancelled { break }
            if line.hasPrefix(":") { continue } // keepalive
            if line.hasPrefix("data:") {
                let jsonPart = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                if jsonPart.isEmpty { continue }
                guard let data = jsonPart.data(using: .utf8) else { continue }
                do {
                    let event = try decoder.decode(StreamEvent.self, from: data)
                    await onEvent(event)
                    if event.type == "done" || event.type == "error" {
                        return
                    }
                } catch {
                    // Keep reading so a later `done` can still complete the turn.
                    continue
                }
            }
        }
    }

    // MARK: - HTTP helpers

    private func get<T: Decodable>(_ path: String) async throws -> T {
        let url = try url(path)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return try await perform(request)
    }

    func mcpAppResource(server: String, uri: String) async throws -> McpAppResource {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("api/mcp-apps/resource"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "server", value: server),
            URLQueryItem(name: "uri", value: uri),
        ]
        guard let url = components?.url else { throw APIError.invalidURL }
        return try await perform(URLRequest(url: url))
    }

    func mcpAppCallTool(server: String, tool: String, arguments: [String: Any]) async throws -> Any {
        let result: AnyCodable = try await post(
            "/api/mcp-apps/call-tool",
            body: ["server": server, "tool": tool, "arguments": arguments]
        )
        return result.value
    }

    private func post<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        let url = try url(path)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await perform(request)
    }

    private func patch<T: Decodable>(_ path: String, body: [String: Any]) async throws -> T {
        let url = try url(path)
        var request = URLRequest(url: url)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await perform(request)
    }

    private func delete<T: Decodable>(_ path: String) async throws -> T {
        let url = try url(path)
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        return try await perform(request)
    }

    private func perform<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw APIError.http(http.statusCode, String(data: data, encoding: .utf8) ?? "")
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(error)
        }
    }

    private func url(_ path: String) throws -> URL {
        let trimmed = path.hasPrefix("/") ? String(path.dropFirst()) : path
        guard let url = URL(string: trimmed, relativeTo: baseURL)?.absoluteURL else {
            throw APIError.invalidURL
        }
        return url
    }

    private func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        case "txt": return "text/plain"
        case "md": return "text/markdown"
        case "csv": return "text/csv"
        case "json": return "application/json"
        case "html", "htm": return "text/html"
        case "doc": return "application/msword"
        case "docx": return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        case "ppt": return "application/vnd.ms-powerpoint"
        case "pptx": return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
        case "xls": return "application/vnd.ms-excel"
        case "xlsx": return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
        case "py": return "text/x-python"
        case "js": return "text/javascript"
        default: return "application/octet-stream"
        }
    }
}
