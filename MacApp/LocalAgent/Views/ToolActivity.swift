import Foundation

enum ToolIconKind {
    case web, search, fileRead, fileWrite, terminal, code, upload, note, memory, clock, image, load, skill, folder, generic

    var systemName: String {
        switch self {
        case .web: return "globe"
        case .search: return "magnifyingglass"
        case .fileRead: return "doc.text"
        case .fileWrite: return "square.and.pencil"
        case .terminal: return "terminal"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .upload: return "square.and.arrow.up"
        case .note: return "note.text"
        case .memory: return "brain.head.profile"
        case .clock: return "clock"
        case .image: return "photo"
        case .load: return "arrow.down.to.line"
        case .skill: return "bolt"
        case .folder: return "folder"
        case .generic: return "wrench.and.screwdriver"
        }
    }
}

struct TimelineStep: Identifiable {
    let key: String
    var call: ToolEvent?
    var result: ToolEvent?
    var info: ToolEvent?

    var id: String { key }

    var base: ToolEvent {
        call ?? result ?? info!
    }
}

enum ToolActivity {
    private static let progress: [String: String] = [
        "vault_tree": "노트 목록 확인 중",
        "vault_list": "노트 목록 확인 중",
        "vault_read": "문서 구조 검토 중",
        "vault_search": "노트 검색 중",
        "vault_graph": "그래프 관계 확인 중",
        "vault_backlinks": "백링크 확인 중",
        "vault_write": "노트 저장 중",
        "vault_append": "노트에 내용 추가 중",
        "vault_str_replace": "노트 부분 수정 중",
        "vault_upload": "이미지 업로드 중",
        "vault_delete": "노트 삭제 중",
        "vault_mkdir": "폴더 생성 중",
        "vault_move": "노트 이동 중",
        "vault_rename": "노트 이름 변경 중",
        "get_skill_instructions": "작업 지침 확인 중",
        "read_file": "파일 읽는 중",
        "write_file": "파일 작성 중",
        "execute_code": "코드 실행 중",
        "bash": "명령 실행 중",
        "upload_file_to_s3": "파일 업로드 중",
        "get_current_time": "시간 확인 중",
        "tavily_search": "웹 검색 중",
        "web_search": "웹 검색 중",
        "web_fetch": "웹 페이지 읽는 중",
        "get_markdown": "웹 페이지 읽는 중",
        "get_markdown_summary": "웹 페이지 읽는 중",
        "get_raw_text": "웹 페이지 읽는 중",
        "get_rendered_html": "웹 페이지 읽는 중",
        "tavily_web_search": "웹 검색 중",
        "websearch": "웹 검색 중",
        "search_tools": "도구 불러오는 중",
        "view_image": "이미지 확인 중",
        "grep": "내용 검색 중",
        "recall_memory": "기억 확인 중",
        "recall_wiki": "위키 검색 중",
        "wiki_search": "위키 검색 중",
    ]

    private static let icons: [String: ToolIconKind] = [
        "web_fetch": .web,
        "get_markdown": .web,
        "get_markdown_summary": .web,
        "get_raw_text": .web,
        "get_rendered_html": .web,
        "tavily_search": .search,
        "tavily_web_search": .search,
        "web_search": .search,
        "websearch": .search,
        "grep": .search,
        "wiki_search": .search,
        "recall_wiki": .search,
        "vault_search": .search,
        "read_file": .fileRead,
        "get_skill_instructions": .fileRead,
        "write_file": .fileWrite,
        "bash": .terminal,
        "execute_code": .code,
        "upload_file_to_s3": .upload,
        "vault_upload": .upload,
        "recall_memory": .memory,
        "get_current_time": .clock,
        "view_image": .image,
        "search_tools": .load,
    ]

    static func bareToolName(_ tool: String?) -> String {
        let name = (tool ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = name.range(of: "___", options: .backwards) {
            return String(name[range.upperBound...])
        }
        return name
    }

    static func skillName(from event: ToolEvent) -> String? {
        if let skill = event.skillName?.trimmingCharacters(in: .whitespacesAndNewlines), !skill.isEmpty {
            return skill
        }
        guard bareToolName(event.tool) == "get_skill_instructions" else { return nil }
        return stringField(inputRecord(event.input), "skill_name", "skillName")
    }

    static func iconKind(for event: ToolEvent) -> ToolIconKind {
        if skillName(from: event) != nil { return .skill }
        let name = bareToolName(event.tool)
        if let kind = shellKind(event) {
            switch kind {
            case .install: return .load
            case .script: return .code
            case .web: return .web
            case .change: return .fileWrite
            case .search: return .search
            case .read: return .fileRead
            case .explore: return .folder
            case .git, .other: return .terminal
            }
        }
        if let kind = icons[name] { return kind }
        if name.hasPrefix("vault_") { return .note }
        return .generic
    }

    private static func shellKind(_ event: ToolEvent) -> ShellCommand.Kind? {
        guard bareToolName(event.tool) == "bash",
              let command = stringField(inputRecord(event.input), "command") else { return nil }
        return ShellCommand.kind(of: command)
    }

    static func progressLabel(for event: ToolEvent) -> String {
        let raw = event.tool?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if raw.isEmpty { return "도구 실행 중" }
        let tool = bareToolName(raw)
        if tool == "get_skill_instructions" {
            if let skill = skillName(from: event) { return "\(skill) 지침 확인 중" }
            return progress[tool] ?? "작업 지침 확인 중"
        }
        if let kind = shellKind(event) { return kind.label }
        if let mapped = progress[tool] { return mapped }
        if event.mcpServer == "use-vault" || tool.hasPrefix("vault_") {
            return "vault 작업 중 (\(tool))"
        }
        return "\(tool) 실행 중"
    }

    static func doneLabel(_ label: String, failed: Bool) -> String {
        if failed {
            return label
                .replacingOccurrences(of: "불러오는 중", with: "불러오기 실패")
                .replacingOccurrences(of: "읽는 중", with: "읽기 실패")
                .replacingOccurrences(of: " 중", with: " 실패")
        }
        return label
            .replacingOccurrences(of: "불러오는 중", with: "불러오기 완료")
            .replacingOccurrences(of: "읽는 중", with: "읽기 완료")
            .replacingOccurrences(of: " 중", with: " 완료")
    }

    static func stepLabel(_ step: TimelineStep) -> String {
        if step.info != nil { return "정보" }
        let label = progressLabel(for: step.base)
        return step.result != nil ? doneLabel(label, failed: isError(step.result)) : label
    }

    static func target(for event: ToolEvent) -> String? {
        let tool = bareToolName(event.tool)
        let input = inputRecord(event.input)

        if tool == "search_tools" {
            return stringField(input, "server") ?? stringField(input, "query")
        }
        if let url = stringField(input, "url", "uri") {
            return shortUrl(url)
        }
        if let query = stringField(input, "query", "q", "search_query", "keyword") {
            return "“\(firstLine(query, max: 60))”"
        }
        if tool == "bash" || tool == "execute_code",
           let code = stringField(input, "command", "code") {
            return codeSummary(code)
        }
        if let path = stringField(input, "path", "file_path", "filePath", "note_path", "notePath", "filepath") {
            return shortPath(path)
        }
        if let skill = skillName(from: event) { return skill }
        if let subject = stringField(
            input,
            "location", "region", "city", "place", "area", "address",
            "symbol", "ticker", "name", "title", "topic", "id"
        ) {
            return firstLine(subject, max: 60)
        }
        if let input {
            for value in input.values {
                if let text = value as? String {
                    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty && trimmed.count <= 60 {
                        return firstLine(trimmed, max: 60)
                    }
                }
            }
        }
        if event.type == "info", let data = event.data?.trimmingCharacters(in: .whitespacesAndNewlines), !data.isEmpty {
            return firstLine(data)
        }
        return nil
    }

    static func isError(_ event: ToolEvent?) -> Bool {
        guard let event else { return false }
        let head = String((event.data ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        if head.range(of: #"^(Error\b|Error executing|\{\s*"error"\s*:)"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        return false
    }

    static func formatDuration(_ ms: Double) -> String {
        guard ms.isFinite, ms >= 0 else { return "" }
        if ms < 1000 { return "\(max(1, Int(ms.rounded())))ms" }
        let sec = ms / 1000
        if sec < 60 {
            return sec < 10 ? String(format: "%.1fs", sec) : "\(Int(sec.rounded()))s"
        }
        let minutes = Int(sec) / 60
        let seconds = Int(sec.rounded()) % 60
        return "\(minutes)분 \(String(format: "%02d", seconds))초"
    }

    static func formatToolInput(_ input: AnyCodable?) -> String {
        guard let input else { return "(매개변수 없음)" }
        if let dict = input.value as? [String: Any], dict.isEmpty {
            return "(매개변수 없음 — 기본값 사용)"
        }
        return input.displayString
    }

    static func formatToolPayload(_ data: String?) -> String {
        guard let data, !data.isEmpty else { return "" }
        if let raw = data.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: raw) {
            if let arr = parsed as? [[String: Any]] {
                let texts = arr.compactMap { block -> String? in
                    guard (block["type"] as? String) == "text" else { return nil }
                    return block["text"] as? String
                }
                if !texts.isEmpty { return texts.joined(separator: "\n\n") }
            }
            if JSONSerialization.isValidJSONObject(parsed),
               let pretty = try? JSONSerialization.data(withJSONObject: parsed, options: [.prettyPrinted, .sortedKeys]),
               let text = String(data: pretty, encoding: .utf8) {
                return text
            }
        }
        return data.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\t", with: "\t")
    }

    static func buildSteps(_ events: [ToolEvent]) -> [TimelineStep] {
        var steps: [TimelineStep] = []
        var byId: [String: Int] = [:]

        for (index, event) in events.enumerated() {
            if event.type == "text" || event.type == "context" { continue }
            if event.type == "info" {
                steps.append(TimelineStep(key: "info-\(index)", info: event))
                continue
            }
            if event.type == "tool" {
                let key = event.toolUseId?.isEmpty == false ? event.toolUseId! : "tool-\(index)"
                if let id = event.toolUseId, !id.isEmpty { byId[id] = steps.count }
                steps.append(TimelineStep(key: key, call: event))
                continue
            }
            var targetIndex: Int?
            if let id = event.toolUseId, let found = byId[id] {
                targetIndex = found
            } else if event.toolUseId == nil || event.toolUseId?.isEmpty == true {
                targetIndex = steps.lastIndex(where: { $0.call != nil && $0.result == nil && $0.call?.tool == event.tool })
            }
            if let targetIndex {
                steps[targetIndex].result = event
            } else {
                let key = (event.toolUseId?.isEmpty == false ? event.toolUseId! : "result-\(index)")
                steps.append(TimelineStep(key: key, result: event))
            }
        }
        return steps
    }

    static func summaryText(_ steps: [TimelineStep]) -> String {
        let tools = steps.filter { $0.call != nil || $0.result != nil }.count
        let skills = steps.filter { step in
            guard let base = step.call ?? step.result else { return false }
            return skillName(from: base) != nil
        }.count
        var parts = ["\(tools)개의 도구"]
        if skills > 0 { parts.append("\(skills)개의 스킬") }
        var text = "\(parts.joined(separator: " · ")) 사용됨"
        let starts = steps.compactMap { $0.call?.receivedAt }
        let ends = steps.compactMap { $0.result?.receivedAt }
        if let start = starts.min(), let end = ends.max() {
            let total = formatDuration(end - start)
            if !total.isEmpty { text += " · \(total)" }
        }
        return text
    }

    static func stepDuration(_ step: TimelineStep) -> String? {
        guard let start = step.call?.receivedAt, let end = step.result?.receivedAt else { return nil }
        let text = formatDuration(end - start)
        return text.isEmpty ? nil : text
    }

    private static func inputRecord(_ input: AnyCodable?) -> [String: Any]? {
        input?.value as? [String: Any]
    }

    private static func stringField(_ input: [String: Any]?, _ keys: String...) -> String? {
        guard let input else { return nil }
        for key in keys {
            if let value = input[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func firstLine(_ text: String, max: Int = 80) -> String {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        if line.count > max {
            return String(line.prefix(max - 1)) + "…"
        }
        return line
    }

    /// The first line that says what the code does: skips `cd …`, comments and imports.
    private static func codeSummary(_ code: String) -> String {
        var text = code.replacingOccurrences(
            of: #"^\s*cd\s+("[^"]*"|'[^']*'|[^\s;&|]+)\s*(&&|;|\n)\s*"#,
            with: "", options: .regularExpression
        )
        let meaningful = text.split(separator: "\n").first { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            return !trimmed.isEmpty
                && !["#", "import ", "from "].contains { trimmed.hasPrefix($0) }
        }
        if let meaningful { text = String(meaningful) }
        return firstLine(shortPath(text))
    }

    private static func shortPath(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private static func shortUrl(_ url: String, max: Int = 56) -> String {
        var text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = URL(string: text), let host = parsed.host {
            let path = parsed.path == "/" ? "" : parsed.path
            text = host + path + (parsed.query.map { "?\($0)" } ?? "")
        } else {
            text = text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
        }
        if text.count > max {
            return String(text.prefix(max - 1)) + "…"
        }
        return text
    }
}
