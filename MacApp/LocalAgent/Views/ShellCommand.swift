import Foundation

/// What a shell command mainly does, so `bash` rows are not all "명령 실행".
enum ShellCommand {
    /// Listed by priority: a command doing several things takes the first match.
    enum Kind: Int {
        case install, script, git, web, change, search, read, explore, other

        var label: String {
            switch self {
            case .install: return "패키지 설치 중"
            case .script: return "스크립트 실행 중"
            case .git: return "Git 작업 중"
            case .web: return "웹 요청 중"
            case .change: return "파일 변경 중"
            case .search: return "내용 검색 중"
            case .read: return "파일 읽는 중"
            case .explore: return "파일 탐색 중"
            case .other: return "명령 실행 중"
            }
        }
    }

    static func kind(of command: String) -> Kind {
        var text = command
        // Heredoc bodies and quoted strings are data, not commands.
        if let heredoc = text.range(of: "<<") { text = String(text[..<heredoc.lowerBound]) }
        text = text.replacingOccurrences(
            of: #""(\\.|[^"\\])*"|'[^']*'"#, with: "_", options: .regularExpression
        )
        text = text.replacingOccurrences(of: "&&", with: "\n")
            .replacingOccurrences(of: "||", with: "\n")
            .replacingOccurrences(of: ";", with: "\n")

        var best = Kind.other
        for statement in text.split(separator: "\n") {
            // Only the start of a pipeline: `find … | grep …` is still a file listing.
            let head = statement.split(separator: "|").first.map(String.init) ?? ""
            let found = classify(head)
            if found.rawValue < best.rawValue { best = found }
        }
        return best
    }

    private static func classify(_ statement: String) -> Kind {
        var words = statement.split(whereSeparator: \.isWhitespace).map(String.init)
        // Skip shell keywords, wrappers and `NAME=value` prefixes.
        while let first = words.first,
              ["do", "then", "else", "time", "timeout", "sudo", "env", "nohup"].contains(first)
                || first.contains("=") || Int(first) != nil {
            words.removeFirst()
        }
        guard let first = words.first else { return .other }
        let program = (first as NSString).lastPathComponent
        let args = words.dropFirst()

        if ["npm", "pnpm", "yarn", "pip", "pip3", "brew", "apt", "apt-get"].contains(program) {
            return args.contains(where: { ["install", "i", "ci", "add"].contains($0) }) ? .install : .script
        }
        if program.hasPrefix("python") || ["node", "npx", "bash", "sh", "zsh", "swift", "make", "pytest"].contains(program)
            || first.hasPrefix("./") {
            return args.contains("pip") && args.contains("install") ? .install : .script
        }
        switch program {
        case "git", "gh": return .git
        case "curl", "wget": return .web
        case "rm", "mv", "cp", "mkdir", "touch", "chmod", "ln", "tee", "unzip": return .change
        case "grep", "rg": return .search
        case "sed": return args.contains(where: { $0.hasPrefix("-i") }) ? .change : .read
        case "cat", "head", "tail", "less", "wc", "awk":
            return args.contains(where: { $0.hasPrefix(">") }) ? .change : .read
        case "ls", "find", "tree", "du", "stat": return .explore
        default: return .other
        }
    }
}
