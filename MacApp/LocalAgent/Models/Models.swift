import Foundation

struct AgentTask: Identifiable, Codable, Hashable {
    let id: String
    var userId: String
    var title: String
    var runtimeSessionId: String
    var modelName: String
    var skills: [String]
    var mcpServers: [String]
    var guardrailEnabled: Bool
    var memoryEnabled: Bool
    var pinned: Bool
    var createdAt: String
    var updatedAt: String
    /// Matching message text; only search results carry it.
    var snippet: String?

    enum CodingKeys: String, CodingKey {
        case id, snippet
        case userId = "user_id"
        case title
        case runtimeSessionId = "runtime_session_id"
        case modelName = "model_name"
        case skills
        case mcpServers = "mcp_servers"
        case guardrailEnabled = "guardrail_enabled"
        case memoryEnabled = "memory_enabled"
        case pinned
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

struct ToolEvent: Identifiable, Codable, Hashable {
    var type: String
    var tool: String?
    var input: AnyCodable?
    var toolUseId: String?
    var data: String?
    var mcpServer: String?
    var skillName: String?
    /// Epoch milliseconds when the server first saw this call/result.
    var receivedAt: Double?
    var mcpApp: McpApp?

    var id: String {
        if let toolUseId, !toolUseId.isEmpty {
            return "\(type)-\(toolUseId)"
        }
        if let tool, !tool.isEmpty {
            return "\(type)-\(tool)-\(data?.count ?? 0)"
        }
        if let data, !data.isEmpty {
            return "\(type)-\(data.hashValue)"
        }
        return type
    }

    enum CodingKeys: String, CodingKey {
        case type, tool, input, data
        case toolUseId = "toolUseId"
        case mcpServer, skillName, receivedAt, mcpApp
    }

    init(
        type: String,
        tool: String? = nil,
        input: AnyCodable? = nil,
        toolUseId: String? = nil,
        data: String? = nil,
        mcpServer: String? = nil,
        skillName: String? = nil,
        receivedAt: Double? = nil,
        mcpApp: McpApp? = nil
    ) {
        self.type = type
        self.tool = tool
        self.input = input
        self.toolUseId = toolUseId
        self.data = data
        self.mcpServer = mcpServer
        self.skillName = skillName
        self.receivedAt = receivedAt
        self.mcpApp = mcpApp
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        input = try container.decodeIfPresent(AnyCodable.self, forKey: .input)
        toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
        data = try decodeFlexibleJSONString(from: container, forKey: .data)
        mcpServer = try container.decodeIfPresent(String.self, forKey: .mcpServer)
        skillName = try container.decodeIfPresent(String.self, forKey: .skillName)
        receivedAt = try decodeFlexibleMillis(from: container, forKey: .receivedAt)
        mcpApp = try? container.decodeIfPresent(McpApp.self, forKey: .mcpApp)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(tool, forKey: .tool)
        try container.encodeIfPresent(input, forKey: .input)
        try container.encodeIfPresent(toolUseId, forKey: .toolUseId)
        try container.encodeIfPresent(data, forKey: .data)
        try container.encodeIfPresent(mcpServer, forKey: .mcpServer)
        try container.encodeIfPresent(skillName, forKey: .skillName)
        try container.encodeIfPresent(receivedAt, forKey: .receivedAt)
        try container.encodeIfPresent(mcpApp, forKey: .mcpApp)
    }
}

/// A tool result that has its own UI (MCP Apps).
struct McpApp: Codable, Hashable {
    var resourceUri: String
    var mcpServer: String
    var tool: String
    var toolInput: AnyCodable?
    var toolResult: AnyCodable?

    // One result per tool call, so the (large) payload is not compared on every redraw.
    static func == (lhs: McpApp, rhs: McpApp) -> Bool {
        lhs.resourceUri == rhs.resourceUri && lhs.mcpServer == rhs.mcpServer && lhs.tool == rhs.tool
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(resourceUri)
        hasher.combine(mcpServer)
        hasher.combine(tool)
    }
}

struct McpAppResource: Codable {
    struct CSP: Codable {
        var resourceDomains: [String]?
        var connectDomains: [String]?
        var frameDomains: [String]?
    }
    var html: String
    var csp: CSP?
}

struct ChatMessage: Identifiable, Codable, Hashable {
    let id: String
    var taskId: String
    var role: String
    var content: String
    var images: [String]
    var toolEvents: [ToolEvent]
    var createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case taskId = "task_id"
        case role, content, images
        case toolEvents = "tool_events"
        case createdAt = "created_at"
    }
}

struct AppConfig: Codable {
    var projectName: String
    var skills: [String]
    var mcpServers: [String]
    var models: [String]
    var defaultModel: String
    var defaultSkills: [String]
    var defaultMcpServers: [String]

    enum CodingKeys: String, CodingKey {
        case projectName
        case skills
        case mcpServers = "mcp_servers"
        case models
        case defaultModel = "default_model"
        case defaultSkills = "default_skills"
        case defaultMcpServers = "default_mcp_servers"
    }
}

struct SessionResponse: Codable {
    var userId: String
    enum CodingKeys: String, CodingKey { case userId = "user_id" }
}

struct TasksResponse: Codable {
    var tasks: [AgentTask]
}

struct MessagesResponse: Codable {
    var messages: [ChatMessage]
}

struct FileUploadResult: Codable {
    var ok: Bool
    var fileName: String
    var path: String?
    var s3Key: String?
    var url: String
    var contentType: String?

    enum CodingKeys: String, CodingKey {
        case ok
        case fileName = "file_name"
        case path, url
        case s3Key = "s3_key"
        case contentType = "content_type"
    }
}

struct StreamEvent: Codable {
    var type: String
    var data: String?
    var content: String?
    var images: [String]?
    var toolEvents: [ToolEvent]?
    var tool: String?
    var input: AnyCodable?
    var toolUseId: String?
    var mcpServer: String?
    var skillName: String?
    var receivedAt: Double?
    var mcpApp: McpApp?

    enum CodingKeys: String, CodingKey {
        case type, data, content, images, tool, input
        case toolEvents = "tool_events"
        case toolUseId = "toolUseId"
        case mcpServer, skillName, receivedAt, mcpApp
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        type = try container.decode(String.self, forKey: .type)
        data = try decodeFlexibleJSONString(from: container, forKey: .data)
        content = try container.decodeIfPresent(String.self, forKey: .content)
        images = try container.decodeIfPresent([String].self, forKey: .images)
        toolEvents = try container.decodeIfPresent([ToolEvent].self, forKey: .toolEvents)
        tool = try container.decodeIfPresent(String.self, forKey: .tool)
        input = try container.decodeIfPresent(AnyCodable.self, forKey: .input)
        toolUseId = try container.decodeIfPresent(String.self, forKey: .toolUseId)
        mcpServer = try container.decodeIfPresent(String.self, forKey: .mcpServer)
        skillName = try container.decodeIfPresent(String.self, forKey: .skillName)
        receivedAt = try decodeFlexibleMillis(from: container, forKey: .receivedAt)
        mcpApp = try? container.decodeIfPresent(McpApp.self, forKey: .mcpApp)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        try container.encodeIfPresent(data, forKey: .data)
        try container.encodeIfPresent(content, forKey: .content)
        try container.encodeIfPresent(images, forKey: .images)
        try container.encodeIfPresent(toolEvents, forKey: .toolEvents)
        try container.encodeIfPresent(tool, forKey: .tool)
        try container.encodeIfPresent(input, forKey: .input)
        try container.encodeIfPresent(toolUseId, forKey: .toolUseId)
        try container.encodeIfPresent(mcpServer, forKey: .mcpServer)
        try container.encodeIfPresent(skillName, forKey: .skillName)
        try container.encodeIfPresent(receivedAt, forKey: .receivedAt)
        try container.encodeIfPresent(mcpApp, forKey: .mcpApp)
    }
}

private func decodeFlexibleMillis<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) throws -> Double? {
    guard container.contains(key) else { return nil }
    if try container.decodeNil(forKey: key) { return nil }
    if let value = try? container.decode(Double.self, forKey: key) { return value }
    if let value = try? container.decode(Int.self, forKey: key) { return Double(value) }
    if let raw = try? container.decode(String.self, forKey: key), let value = Double(raw) {
        return value
    }
    return nil
}

/// Decode SSE/tool `data` that may be a string or a JSON object (e.g. context breakdown).
private func decodeFlexibleJSONString<K: CodingKey>(
    from container: KeyedDecodingContainer<K>,
    forKey key: K
) throws -> String? {
    guard container.contains(key) else { return nil }
    if try container.decodeNil(forKey: key) { return nil }
    if let string = try? container.decode(String.self, forKey: key) {
        return string
    }
    let value = try container.decode(AnyCodable.self, forKey: key)
    return stringifyJSONValue(value.value)
}

private func stringifyJSONValue(_ value: Any) -> String? {
    switch value {
    case is NSNull:
        return nil
    case let string as String:
        return string
    case let bool as Bool:
        return bool ? "true" : "false"
    case let int as Int:
        return String(int)
    case let double as Double:
        return String(double)
    case let number as NSNumber:
        return number.stringValue
    default:
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let string = String(data: data, encoding: .utf8) else {
            return String(describing: value)
        }
        return string
    }
}

/// Minimal JSON value wrapper for tool inputs.
struct AnyCodable: Codable, Hashable {
    let value: Any

    init(_ value: Any) { self.value = value }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            value = NSNull()
        } else if let b = try? container.decode(Bool.self) {
            value = b
        } else if let i = try? container.decode(Int.self) {
            value = i
        } else if let d = try? container.decode(Double.self) {
            value = d
        } else if let s = try? container.decode(String.self) {
            value = s
        } else if let arr = try? container.decode([AnyCodable].self) {
            value = arr.map(\.value)
        } else if let dict = try? container.decode([String: AnyCodable].self) {
            value = dict.mapValues(\.value)
        } else {
            value = ""
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch value {
        case is NSNull:
            try container.encodeNil()
        case let b as Bool:
            try container.encode(b)
        case let i as Int:
            try container.encode(i)
        case let d as Double:
            try container.encode(d)
        case let s as String:
            try container.encode(s)
        case let arr as [Any]:
            try container.encode(arr.map { AnyCodable($0) })
        case let dict as [String: Any]:
            try container.encode(dict.mapValues { AnyCodable($0) })
        default:
            try container.encode(String(describing: value))
        }
    }

    static func == (lhs: AnyCodable, rhs: AnyCodable) -> Bool {
        String(describing: lhs.value) == String(describing: rhs.value)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(String(describing: value))
    }

    var displayString: String {
        if let s = value as? String { return s }
        if let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
           let s = String(data: data, encoding: .utf8) {
            return s
        }
        return String(describing: value)
    }
}

struct ContextUsage: Codable {
    var total: Int
    var parts: [String: Int]?
    var contextWindow: Int?
    var toolCount: Int?
    var reportedInput: Int?
    var cacheRead: Int?
    var topToolResults: [NamedTokens]?
    var topToolDefs: [NamedTokens]?

    enum CodingKeys: String, CodingKey {
        case total, parts
        case contextWindow = "context_window"
        case toolCount = "tool_count"
        case reportedInput = "reported_input"
        case cacheRead = "cache_read"
        case topToolResults = "top_tool_results"
        case topToolDefs = "top_tool_defs"
    }
}

/// Decodes the server's `["tool name", 1234]` pairs.
struct NamedTokens: Codable {
    var name: String
    var tokens: Int

    init(from decoder: Decoder) throws {
        var pair = try decoder.unkeyedContainer()
        name = try pair.decode(String.self)
        tokens = try pair.decode(Int.self)
    }

    func encode(to encoder: Encoder) throws {
        var pair = encoder.unkeyedContainer()
        try pair.encode(name)
        try pair.encode(tokens)
    }
}

struct CompactResult: Codable {
    var cleared: Int
    var before: Int
    var after: Int
    /// Messages only; system prompt and tool definitions are not recomputed.
    var breakdown: Breakdown?

    struct Breakdown: Codable {
        var parts: [String: Int]
        var topToolResults: [NamedTokens]?

        enum CodingKeys: String, CodingKey {
            case parts
            case topToolResults = "top_tool_results"
        }
    }
}

enum ServerStatus: Equatable {
    case offline
    case starting
    case ready
    case error(String)

    var label: String {
        switch self {
        case .offline: return "Offline"
        case .starting: return "Starting…"
        case .ready: return "Ready"
        case .error(let msg): return "Error: \(msg)"
        }
    }
}
