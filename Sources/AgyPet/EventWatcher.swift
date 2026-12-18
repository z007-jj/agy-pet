import Foundation

struct AskQuestionItem: Codable {
    let question: String
    let options: [String]
}

struct PetHookEvent: Codable {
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
    let timestamp: Double?
}

struct ApprovalReply: Codable {
    let decision: String
}

final class EventWatcher {
    static let eventsDir = "/tmp/agy-pet-events"
    static let pidFile = "/tmp/agy-pet-events/.pid"
    static let bubbleAuthFlagFile = "/tmp/agy-pet-events/.bubble_auth_enabled"

    private let onEvent: (PetHookEvent) -> Void
    private var dirFD: Int32 = -1
    private var source: DispatchSourceFileSystemObject?
    private var fallbackTimer: Timer?
    private let queue = DispatchQueue(label: "agy.pet.eventwatcher", qos: .utility)

    init(onEvent: @escaping (PetHookEvent) -> Void) {
        self.onEvent = onEvent
    }

    static func setBubbleAuthEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
        let val = enabled ? "1\n" : "0\n"
        try? val.write(toFile: bubbleAuthFlagFile, atomically: true, encoding: .utf8)
    }

    static func writeApprovalReply(requestId: String, decision: String) {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: eventsDir, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(ApprovalReply(decision: decision)) else { return }
        let tmpPath = "\(eventsDir)/.reply-\(requestId).tmp"
        let finalPath = "\(eventsDir)/reply-\(requestId).json"
        do {
            try data.write(to: URL(fileURLWithPath: tmpPath))
            try fm.moveItem(atPath: tmpPath, toPath: finalPath)
        } catch {
            try? fm.removeItem(atPath: tmpPath)
        }
    }

    func start() {
        let fm = FileManager.default
        try? fm.createDirectory(atPath: Self.eventsDir, withIntermediateDirectories: true)

        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        try? pidStr.write(toFile: Self.pidFile, atomically: true, encoding: .utf8)

        drainEvents(ignoreStale: true)

        dirFD = open(Self.eventsDir, O_EVTONLY)
        if dirFD >= 0 {
            let src = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: dirFD,
                eventMask: [.write, .extend, .rename],
                queue: queue
            )
            src.setEventHandler { [weak self] in
                self?.drainEvents(ignoreStale: false)
            }
            src.setCancelHandler { [weak self] in
                if let fd = self?.dirFD, fd >= 0 {
                    close(fd)
                    self?.dirFD = -1
                }
            }
            src.resume()
            self.source = src
        }

        DispatchQueue.main.async { [weak self] in
            self?.fallbackTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                self?.queue.async {
                    self?.drainEvents(ignoreStale: false)
                }
            }
        }
    }

    func stop() {
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        source?.cancel()
        source = nil
        try? FileManager.default.removeItem(atPath: Self.pidFile)
    }

    private func drainEvents(ignoreStale: Bool) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: Self.eventsDir) else { return }
        let jsonFiles = files.filter { $0.hasSuffix(".json") && !$0.hasPrefix("reply-") && !$0.hasPrefix(".") }.sorted()
        let now = Date().timeIntervalSince1970

        for name in jsonFiles {
            let fullPath = (Self.eventsDir as NSString).appendingPathComponent(name)
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: fullPath)) else { continue }
            try? fm.removeItem(atPath: fullPath)

            if let event = try? JSONDecoder().decode(PetHookEvent.self, from: data) {
                if ignoreStale, let ts = event.timestamp, (now - ts) > 10.0 {
                    continue
                }
                DispatchQueue.main.async { [weak self] in
                    self?.onEvent(event)
                }
            }
        }
    }
}
