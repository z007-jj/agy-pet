import Foundation

struct AskQuestionItem: Codable {
    let question: String
    let options: [String]
}

struct OutgoingEvent: Codable {
    let event: String
    let requestId: String?
    let toolCallId: String?
    let conversationId: String?
    let workspaceName: String?
    let tool: String?
    let detail: String?
    let commandLine: String?
    let error: String?
    let terminationReason: String?
    let invocationNum: Int?
    let lastUserInput: String?
    let message: String?
    let questions: [AskQuestionItem]?
    let isQuestion: Bool?
    let needsApproval: Bool?
    let fullyIdle: Bool?
    let timestamp: Double
}

struct ApprovalReply: Codable {
    let decision: String
}

let eventsDir = "/tmp/agy-pet-events"
let pidFile = "/tmp/agy-pet-events/.pid"
let bubbleAuthFlagFile = "/tmp/agy-pet-events/.bubble_auth_enabled"
let lsEnvFile = "/tmp/agy-pet-events/.ls_env.json"

func saveLSEnvIfPresent() {
    let env = ProcessInfo.processInfo.environment
    if let addr = env["ANTIGRAVITY_LS_ADDRESS"], !addr.isEmpty,
       let token = env["ANTIGRAVITY_CSRF_TOKEN"], !token.isEmpty {
        let payload = ["address": addr, "token": token]
        if let data = try? JSONSerialization.data(withJSONObject: payload) {
            try? FileManager.default.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
            try? data.write(to: URL(fileURLWithPath: lsEnvFile))
        }
    }
}

saveLSEnvIfPresent()

func isPetAlive() -> Bool {
    guard let pidStr = try? String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          let pid = Int32(pidStr), pid > 0 else {
        return false
    }
    return kill(pid, 0) == 0
}

func isBubbleAuthEnabled() -> Bool {
    guard let val = try? String(contentsOfFile: bubbleAuthFlagFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines) else {
        return true
    }
    return val == "1" || val.lowercased() == "true"
}

func emitEvent(_ ev: OutgoingEvent) {
    guard isPetAlive() else { return }
    let fm = FileManager.default
    try? fm.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
    guard let data = try? JSONEncoder().encode(ev) else { return }
    let stamp = Int64(ev.timestamp * 1_000_000)
    let filename = "\(stamp)-\(ProcessInfo.processInfo.processIdentifier).json"
    let tmpPath = "\(eventsDir)/.\(filename).tmp"
    let finalPath = "\(eventsDir)/\(filename)"
    do {
        try data.write(to: URL(fileURLWithPath: tmpPath))
        try fm.moveItem(atPath: tmpPath, toPath: finalPath)
    } catch {
        try? fm.removeItem(atPath: tmpPath)
    }
}

func waitForApprovalReply(requestId: String, timeoutSeconds: TimeInterval) -> String {
    let replyPath = "\(eventsDir)/reply-\(requestId).json"
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    let fm = FileManager.default

    while Date() < deadline {
        if !isPetAlive() {
            return "force_ask"
        }
        if fm.fileExists(atPath: replyPath),
           let data = try? Data(contentsOf: URL(fileURLWithPath: replyPath)),
           let reply = try? JSONDecoder().decode(ApprovalReply.self, from: data) {
            try? fm.removeItem(atPath: replyPath)
            return reply.decision
        }
        usleep(80_000) // 80ms polling
    }
    try? fm.removeItem(atPath: replyPath)
    return "force_ask"
}

func cleanText(_ raw: String, maxLen: Int) -> String {
    var s = raw
    if let regex = try? NSRegularExpression(pattern: "\\[([^\\]]+)\\]\\([^\\)]+\\)") {
        s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
    }
    s = s.replacingOccurrences(of: "**", with: "")
        .replacingOccurrences(of: "`", with: "")
        .replacingOccurrences(of: "\r\n", with: "\n")
    let lines = s.components(separatedBy: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("```") }
    let joined = lines.joined(separator: " ")
    if joined.count <= maxLen { return joined }
    return String(joined.prefix(maxLen)) + "…"
}

func isPathOutsideAllowedRoots(_ rawPath: String, workspacePaths: [String]?, artifactDir: String?) -> Bool {
    let target = URL(fileURLWithPath: rawPath).standardizedFileURL.path
    var allowedRoots: [String] = ["/tmp", "/private/tmp"]
    if let wsList = workspacePaths {
        for ws in wsList where !ws.isEmpty {
            allowedRoots.append(URL(fileURLWithPath: ws).standardizedFileURL.path)
        }
    }
    if let art = artifactDir, !art.isEmpty {
        allowedRoots.append(URL(fileURLWithPath: art).standardizedFileURL.path)
    }
    let defaultScratch = NSString(string: "~/.gemini/antigravity/scratch").expandingTildeInPath
    allowedRoots.append(URL(fileURLWithPath: defaultScratch).standardizedFileURL.path)

    for root in allowedRoots {
        let normalizedRoot = root.hasSuffix("/") ? root : root + "/"
        if target == root || target.hasPrefix(normalizedRoot) {
            return false
        }
    }
    return true
}

func extractWorkspaceName(workspacePaths: [String]?, cwd: String?) -> String? {
    if let first = workspacePaths?.first, !first.isEmpty {
        return URL(fileURLWithPath: first).lastPathComponent
    }
    if let c = cwd, !c.isEmpty {
        let name = URL(fileURLWithPath: c).lastPathComponent
        if name != "scratch" && name != "/" {
            return name
        }
    }
    return nil
}

func appendTraceLog(_ line: String) {
    let logPath = "\(eventsDir)/.hook_trace.log"
    let fm = FileManager.default
    try? fm.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
    let entry = "\(line)\n"
    if let attrs = try? fm.attributesOfItem(atPath: logPath),
       let size = attrs[.size] as? UInt64, size > 12000 {
        try? entry.write(toFile: logPath, atomically: true, encoding: .utf8)
        return
    }
    if let fh = FileHandle(forWritingAtPath: logPath) {
        _ = try? fh.seekToEnd()
        if let d = entry.data(using: .utf8) { try? fh.write(contentsOf: d) }
        try? fh.close()
    } else {
        try? entry.write(toFile: logPath, atomically: true, encoding: .utf8)
    }
}

func extractLastAssistantReply(from transcriptPath: String?) -> String? {
    guard let path = transcriptPath, !path.isEmpty,
          let fh = FileHandle(forReadingAtPath: path) else {
        return nil
    }
    defer { try? fh.close() }
    let fileSize = (try? fh.seekToEnd()) ?? 0
    let readLen: UInt64 = min(fileSize, 65536)
    try? fh.seek(toOffset: fileSize - readLen)
    let tailData = fh.readDataToEndOfFile()
    guard let tailStr = String(data: tailData, encoding: .utf8) else {
        return nil
    }

    let lines = tailStr.components(separatedBy: "\n").reversed()
    for line in lines {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"),
              let data = trimmed.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            continue
        }
        let type = obj["type"] as? String ?? ""
        if type == "PLANNER_RESPONSE", let content = obj["content"] as? String, !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
            let contentLines = trimmedContent.components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            let previewSource = contentLines.first ?? trimmedContent
            return cleanText(previewSource, maxLen: 76)
        }
    }
    return nil
}

func extractAskQuestions(from args: [String: Any]?) -> [AskQuestionItem]? {
    guard let qList = args?["questions"] as? [[String: Any]], !qList.isEmpty else { return nil }
    var items: [AskQuestionItem] = []
    for q in qList.prefix(2) {
        let text = q["question"] as? String ?? ""
        let opts = q["options"] as? [String] ?? []
        if !text.isEmpty {
            items.append(AskQuestionItem(question: cleanText(text, maxLen: 96), options: Array(opts.prefix(4))))
        }
    }
    return items.isEmpty ? nil : items
}

let cliArgs = CommandLine.arguments
if cliArgs.count >= 3 && cliArgs[1] == "--notify" {
    let msg = cliArgs.dropFirst(2).joined(separator: " ")
    emitEvent(OutgoingEvent(
        event: "Custom",
        requestId: nil,
        toolCallId: nil,
        conversationId: "custom-notice",
        workspaceName: nil,
        tool: nil,
        detail: nil,
        commandLine: nil,
        error: nil,
        terminationReason: nil,
        invocationNum: nil,
        lastUserInput: nil,
        message: msg,
        questions: nil,
        isQuestion: false,
        needsApproval: false,
        fullyIdle: nil,
        timestamp: Date().timeIntervalSince1970
    ))
    exit(0)
}

let stdinData = FileHandle.standardInput.readDataToEndOfFile()
var hookEventName = ""
var preToolDecision: String? = nil
var preToolReason: String? = nil

if let obj = try? JSONSerialization.jsonObject(with: stdinData) as? [String: Any] {
    hookEventName = obj["hookEventName"] as? String ?? ""
    let conversationId = obj["conversationId"] as? String
    let workspacePaths = obj["workspacePaths"] as? [String]
    let artifactDir = obj["artifactDirectoryPath"] as? String
    let cwd = obj["cwd"] as? String
    let transcriptPath = obj["transcriptPath"] as? String
    let workspaceName = extractWorkspaceName(workspacePaths: workspacePaths, cwd: cwd)

    let toolCall = obj["toolCall"] as? [String: Any]
    let toolCallId = toolCall?["id"] as? String
    let toolName = toolCall?["name"] as? String
    let toolArgs = toolCall?["args"] as? [String: Any]
    let errorStr = obj["error"] as? String
    let terminationReason = obj["terminationReason"] as? String
    let fullyIdle = obj["fullyIdle"] as? Bool
    let invocationNum = obj["invocationNum"] as? Int
    let rawUserInput = obj["lastUserInput"] as? String
    let cleanUserInput = rawUserInput.map { cleanText($0, maxLen: 22) }

    var detail: String? = nil
    var commandLine: String? = nil
    var questions: [AskQuestionItem]? = nil
    var needsApproval: Bool = false
    var requestId: String? = nil
    var message: String? = nil
    var isQuestion: Bool = false

    if hookEventName == "PreToolUse" {
        let lowerTool = (toolName ?? "").lowercased()
        if lowerTool == "ask_question" || lowerTool == "notify_user" || lowerTool == "request_user_input" || lowerTool.contains("ask_user") {
            questions = extractAskQuestions(from: toolArgs)
            if questions == nil, let msg = toolArgs?["Message"] as? String ?? toolArgs?["message"] as? String ?? toolArgs?["question"] as? String {
                detail = cleanText(msg, maxLen: 96)
            }
            isQuestion = true
        } else if toolName == "run_command" {
            if let summary = toolArgs?["toolSummary"] as? String, !summary.isEmpty {
                detail = cleanText(summary, maxLen: 52)
            }
            if let cmd = toolArgs?["CommandLine"] as? String, !cmd.isEmpty {
                commandLine = cleanText(cmd, maxLen: 90)
                if detail == nil { detail = cleanText(cmd, maxLen: 52) }
            }
            if let bypass = toolArgs?["BypassSandbox"] as? Bool, bypass {
                if isPetAlive() && isBubbleAuthEnabled() {
                    needsApproval = true
                    requestId = UUID().uuidString
                } else {
                    // Fail-safe: if AgyPet isn't running or bubble auth is off, force native prompt
                    preToolDecision = "force_ask"
                }
            }
        } else if toolName == "edit_file" || toolName == "write_file" {
            if let path = toolArgs?["Path"] as? String, !path.isEmpty {
                let fileName = URL(fileURLWithPath: path).lastPathComponent
                detail = fileName
                if isPathOutsideAllowedRoots(path, workspacePaths: workspacePaths, artifactDir: artifactDir) {
                    if isPetAlive() && isBubbleAuthEnabled() {
                        needsApproval = true
                        requestId = UUID().uuidString
                        detail = (toolName == "write_file") ? "请求写入工作区外文件" : "请求修改工作区外文件"
                        commandLine = cleanText(path, maxLen: 90)
                    } else {
                        // Fail-safe: force Antigravity native prompt
                        preToolDecision = "force_ask"
                    }
                }
            }
        } else if toolName == "read_file" {
            if let path = toolArgs?["Path"] as? String, !path.isEmpty {
                detail = URL(fileURLWithPath: path).lastPathComponent
            }
        } else if toolName == "search_web" {
            if let q = toolArgs?["query"] as? String, !q.isEmpty {
                detail = cleanText(q, maxLen: 44)
            }
        } else if toolName == "invoke_subagent" {
            if let role = toolArgs?["Role"] as? String, !role.isEmpty {
                detail = cleanText(role, maxLen: 36)
            }
        }
    } else if hookEventName == "Stop" && (terminationReason ?? "NO_TOOL_CALL") == "NO_TOOL_CALL" {
        message = extractLastAssistantReply(from: transcriptPath)
        isQuestion = false
    }

    if !hookEventName.isEmpty {
        let shortConv = String((conversationId ?? "none").prefix(8))
        appendTraceLog("\(Int(Date().timeIntervalSince1970)) | \(hookEventName) | \(shortConv) | tool=\(toolName ?? "-") | reason=\(terminationReason ?? "-") | idle=\(fullyIdle.map(String.init) ?? "-") | ask=\(isQuestion) | auth=\(needsApproval)")
        emitEvent(OutgoingEvent(
            event: hookEventName,
            requestId: requestId,
            toolCallId: toolCallId,
            conversationId: conversationId,
            workspaceName: workspaceName,
            tool: toolName,
            detail: detail,
            commandLine: commandLine,
            error: errorStr,
            terminationReason: terminationReason,
            invocationNum: invocationNum,
            lastUserInput: cleanUserInput,
            message: message,
            questions: questions,
            isQuestion: isQuestion,
            needsApproval: needsApproval,
            fullyIdle: fullyIdle,
            timestamp: Date().timeIntervalSince1970
        ))
    }

    // If this is an interactive bubble approval request, wait until user clicks Approve or Deny in AgyPet
    if hookEventName == "PreToolUse", needsApproval, let reqId = requestId {
        let decision = waitForApprovalReply(requestId: reqId, timeoutSeconds: 3590.0)
        preToolDecision = decision
        if decision == "deny" {
            preToolReason = "用户在 AgyPet 气泡中拒绝了本次操作。"
        }
    }
}

switch hookEventName {
case "PreToolUse":
    if let dec = preToolDecision {
        if let reason = preToolReason {
            let escaped = reason.replacingOccurrences(of: "\"", with: "\\\"")
            print("{\"decision\":\"\(dec)\",\"reason\":\"\(escaped)\"}")
        } else {
            print("{\"decision\":\"\(dec)\"}")
        }
    } else {
        print("{\"decision\":\"allow\"}")
    }
case "Stop":
    print("{\"decision\":\"stop\"}")
default:
    print("{}")
}
