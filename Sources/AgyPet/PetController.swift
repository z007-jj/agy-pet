import Foundation
import AppKit

enum PetState {
    case idle
    case walkRight
    case walkLeft
    case wave
    case hop
    case sleep
    case thinking
    case working
    case alert

    var rowIndex: Int {
        switch self {
        case .idle: return 0
        case .walkRight: return 1
        case .walkLeft: return 2
        case .wave: return 3
        case .hop: return 4
        case .sleep: return 5
        case .thinking: return 6
        case .working: return 7
        case .alert: return 8
        }
    }

    var frameInterval: TimeInterval {
        switch self {
        case .idle: return 0.28
        case .walkRight, .walkLeft: return 0.12
        case .wave: return 0.16
        case .hop: return 0.13
        case .sleep: return 0.35
        case .thinking: return 0.24
        case .working: return 0.11
        case .alert: return 0.18
        }
    }
}

enum PetScale: CGFloat, CaseIterable {
    case small = 0.36
    case medium = 0.48
    case large = 0.62
    case xlarge = 0.72

    var label: String {
        switch self {
        case .small: return "小 (Small)"
        case .medium: return "中 (Medium)"
        case .large: return "大 (Large)"
        case .xlarge: return "特大 (XL)"
        }
    }
}

enum SessionPhase: String, Codable {
    case thinking
    case working
    case asking
    case approval
    case done
    case error
    case custom
}

struct PersistedSession: Codable {
    let id: String
    let conversationTitle: String?
    let workspaceName: String?
    let topic: String?
    let phase: SessionPhase
    let body: String
    let codePreview: String?
    let options: [String]
    let startedAt: Double
    let updatedAt: Double
    let expiresAt: Double?
}

struct ConversationSession {
    let id: String
    var conversationTitle: String?
    var workspaceName: String?
    var topic: String?
    var phase: SessionPhase
    var body: String
    var codePreview: String?
    var options: [String]
    var approvalRequestId: String?
    var startedAt: Date
    var updatedAt: Date
    var expiresAt: Date?
    let color: NSColor

    var baseConvId: String {
        id.replacingOccurrences(of: "auth::", with: "")
          .replacingOccurrences(of: "ask::", with: "")
          .components(separatedBy: "::").first ?? id
    }

    var displayHeader: String {
        if id == "custom-notice" || id == "pet-chat" {
            return "Miyabi"
        }
        if let title = conversationTitle, !title.isEmpty {
            return title
        }
        let shortId = String(baseConvId.prefix(4))
        if let ws = workspaceName, !ws.isEmpty {
            if let t = topic, !t.isEmpty {
                return "\(ws) · \(t)"
            }
            return "\(ws) #\(shortId)"
        }
        if let t = topic, !t.isEmpty {
            return t
        }
        return "对话 #\(shortId)"
    }
}

final class PetController: NSObject {
    private var panel: PetPanel!
    private var petView: PetView!
    private var statusItem: NSStatusItem!
    private var sheet: SpriteSheet?
    private var availablePets: [PetOption] = []
    private var currentPetFolder: String = "miyabi-2"

    private var state: PetState = .idle
    private var frameIndex: Int = 0
    private var lastFrameTick: TimeInterval = 0
    private var lastCardRefreshTick: TimeInterval = 0
    private var animOverrideUntil: Date? = nil
    private var lastActivityAt: Date = Date()
    private var isDragging = false

    private var wanderEnabled = true
    private var soundEnabled = true
    private var bubbleAuthEnabled = true
    private var scale: PetScale = .large
    private var isVisible = true

    private var sessions: [String: ConversationSession] = [:]
    private var titleCache: [String: String] = [:]
    private var titleLastFetchedAt: [String: Date] = [:]
    private var titleFetchInFlight: Set<String> = []
    private var tickTimer: Timer?
    private var nextAutonomousSwitchAt: Date = Date().addingTimeInterval(6)
    private var watcher: EventWatcher!

    private let panelWidth: CGFloat = 276
    private let maxPanelHeight: CGFloat = 480

    private let sessionPalette: [NSColor] = [
        NSColor(calibratedRed: 0.32, green: 0.78, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 0.68, green: 0.52, blue: 0.98, alpha: 1.0),
        NSColor(calibratedRed: 0.28, green: 0.85, blue: 0.62, alpha: 1.0),
        NSColor(calibratedRed: 0.98, green: 0.72, blue: 0.28, alpha: 1.0),
        NSColor(calibratedRed: 0.98, green: 0.48, blue: 0.68, alpha: 1.0),
        NSColor(calibratedRed: 0.45, green: 0.68, blue: 1.00, alpha: 1.0)
    ]

    private let petClickLines = [
        "修行不可懈怠，代码亦然。",
        "多开几个对话也没关系，我帮你盯着！",
        "嗯？放心，我会守在这里。",
        "刀已归鞘，随时准备出击！",
        "专注当下，很快就能搞定。"
    ]

    func start() {
        availablePets = SpriteSheet.discoverPets()
        loadPet(folderName: currentPetFolder)
        EventWatcher.setBubbleAuthEnabled(bubbleAuthEnabled)

        setupWindow()
        setupStatusBar()
        loadPersistedSessions()
        startLoop()

        watcher = EventWatcher { [weak self] event in
            self?.handleHookEvent(event)
        }
        watcher.start()

        if sessions.isEmpty {
            setTransientAnimation(.wave, duration: 2.0)
            showPetChatBubble("\(sheet?.metadata.displayName ?? "Miyabi") 已就位，支持会话持久化！", duration: 3.5)
        } else {
            refreshCards()
            syncPetAnimationToSessions()
        }
    }

    func shutdown() {
        for (id, var s) in sessions {
            if let reqId = s.approvalRequestId {
                EventWatcher.writeApprovalReply(requestId: reqId, decision: "force_ask")
                s.approvalRequestId = nil
                s.expiresAt = nil
                sessions[id] = s
            }
        }
        savePersistedSessions()
        tickTimer?.invalidate()
        watcher?.stop()
    }

    private var sessionsStorePath: String {
        "\(EventWatcher.eventsDir)/.sessions.json"
    }

    private func savePersistedSessions() {
        let now = Date()
        let items: [PersistedSession] = sessions.values.compactMap { s in
            if s.id == "pet-chat" || s.id == "custom-notice" || s.id.hasPrefix("demo-") || s.baseConvId == "default" || s.phase == .custom {
                return nil
            }
            if let exp = s.expiresAt, now >= exp {
                return nil
            }
            return PersistedSession(
                id: s.id,
                conversationTitle: s.conversationTitle,
                workspaceName: s.workspaceName,
                topic: s.topic,
                phase: s.phase,
                body: s.body,
                codePreview: s.codePreview,
                options: s.options,
                startedAt: s.startedAt.timeIntervalSince1970,
                updatedAt: s.updatedAt.timeIntervalSince1970,
                expiresAt: s.expiresAt?.timeIntervalSince1970
            )
        }
        try? FileManager.default.createDirectory(atPath: EventWatcher.eventsDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(items) {
            let tmpPath = "\(EventWatcher.eventsDir)/.sessions.json.tmp"
            do {
                try data.write(to: URL(fileURLWithPath: tmpPath))
                _ = try? FileManager.default.removeItem(atPath: sessionsStorePath)
                try FileManager.default.moveItem(atPath: tmpPath, toPath: sessionsStorePath)
            } catch {
                try? FileManager.default.removeItem(atPath: tmpPath)
            }
        }
    }

    private func loadPersistedSessions() {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: sessionsStorePath)),
              let items = try? JSONDecoder().decode([PersistedSession].self, from: data) else {
            return
        }
        let now = Date()
        for item in items {
            // Drop stale cards older than 30 minutes
            if now.timeIntervalSince1970 - item.updatedAt > 1800 { continue }
            if let exp = item.expiresAt, now.timeIntervalSince1970 >= exp { continue }

            let baseId = item.id
                .replacingOccurrences(of: "auth::", with: "")
                .replacingOccurrences(of: "ask::", with: "")
                .components(separatedBy: "::").first ?? item.id

            if let title = item.conversationTitle, !title.isEmpty {
                titleCache[baseId] = title
            }

            sessions[item.id] = ConversationSession(
                id: item.id,
                conversationTitle: item.conversationTitle,
                workspaceName: item.workspaceName,
                topic: item.topic,
                phase: item.phase,
                body: item.body,
                codePreview: item.codePreview,
                options: item.options,
                approvalRequestId: nil, // Old hook already handed off to Antigravity UI on restart
                startedAt: Date(timeIntervalSince1970: item.startedAt),
                updatedAt: Date(timeIntervalSince1970: item.updatedAt),
                expiresAt: item.expiresAt.map { Date(timeIntervalSince1970: $0) },
                color: colorForConversation(baseId)
            )
        }
    }

    private func colorForConversation(_ id: String) -> NSColor {
        var hash: UInt64 = 5381
        for byte in id.utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return sessionPalette[Int(hash % UInt64(sessionPalette.count))]
    }

    private func loadPet(folderName: String) {
        let base = NSString(string: "~/.codex/pets").expandingTildeInPath
        let target = URL(fileURLWithPath: base).appendingPathComponent(folderName)
        if let loaded = SpriteSheet(directoryURL: target) {
            self.sheet = loaded
            self.currentPetFolder = folderName
            updateSpriteSize()
            return
        }
        if let first = availablePets.first, let loaded = SpriteSheet(directoryURL: first.directoryURL) {
            self.sheet = loaded
            self.currentPetFolder = first.folderName
            updateSpriteSize()
        }
    }

    private func updateSpriteSize() {
        guard let sheet = sheet, let petView = petView else { return }
        let w = floor(CGFloat(sheet.frameWidth) * scale.rawValue)
        let h = floor(CGFloat(sheet.frameHeight) * scale.rawValue)
        petView.spriteSize = NSSize(width: w, height: h)
        syncPanelHeight()
    }

    private func syncPanelHeight() {
        guard let panel = panel, let petView = petView else { return }
        let targetH = petView.requiredContentHeight(maxHeight: maxPanelHeight)
        var frame = panel.frame
        if abs(frame.size.height - targetH) > 0.5 {
            // Keep bottom anchor (frame.origin.y) fixed so Miyabi never shifts!
            frame.size.height = targetH
            panel.setFrame(frame, display: true)
        }
    }

    private func setupWindow() {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let startX = screenFrame.maxX - panelWidth - 18
        let startY = screenFrame.minY + 14
        let initialH = ceil(CGFloat(sheet?.frameHeight ?? 208) * scale.rawValue) + 14
        let rect = NSRect(x: startX, y: startY, width: panelWidth, height: initialH)

        panel = PetPanel(contentRect: rect)
        petView = PetView(frame: NSRect(origin: .zero, size: rect.size))
        petView.autoresizingMask = [.width, .height]
        updateSpriteSize()

        petView.onPetClicked = { [weak self] in
            self?.handlePetClick()
        }
        petView.onCardDismissed = { [weak self] cardId in
            guard let self = self else { return }
            if let reqId = self.sessions[cardId]?.approvalRequestId {
                // Closing an approval card hands it back to Antigravity UI safely (force_ask)
                EventWatcher.writeApprovalReply(requestId: reqId, decision: "force_ask")
            }
            self.sessions.removeValue(forKey: cardId)
            self.refreshCards()
            self.syncPetAnimationToSessions()
        }
        petView.onApprovalAction = { [weak self] cardId, requestId, decision in
            self?.handleApprovalAction(cardId: cardId, requestId: requestId, decision: decision)
        }
        petView.onCardClicked = { [weak self] cardId, openApp in
            guard let self = self else { return }
            if openApp {
                self.activateAntigravityApp()
            }
            if let s = self.sessions[cardId], s.phase == .done || s.phase == .custom || s.phase == .error {
                self.sessions.removeValue(forKey: cardId)
                self.refreshCards()
            }
        }
        petView.onDragBegan = { [weak self] in
            self?.isDragging = true
            self?.transition(to: .hop)
        }
        petView.onDragEnded = { [weak self] in
            self?.isDragging = false
            self?.lastActivityAt = Date()
            self?.syncPetAnimationToSessions()
        }
        petView.contextMenuProvider = { [weak self] in
            self?.buildMenu() ?? NSMenu()
        }

        panel.contentView = petView
        panel.orderFrontRegardless()
    }

    private func handleApprovalAction(cardId: String, requestId: String, decision: String) {
        EventWatcher.writeApprovalReply(requestId: requestId, decision: decision)
        let now = Date()
        guard var s = sessions[cardId] else { return }
        let wasWriteAuth = s.body.contains("写入") || s.body.contains("修改")
        s.approvalRequestId = nil
        s.updatedAt = now

        if decision == "allow" {
            playSound("Tink")
            if cardId.hasPrefix("demo-") {
                s.phase = .working
                s.body = "✓ 已单次同意，正在执行…"
                s.codePreview = nil
                s.expiresAt = now.addingTimeInterval(10)
                sessions[cardId] = s
                setTransientAnimation(.working, duration: 1.5)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                    guard let self = self, var demo = self.sessions[cardId] else { return }
                    demo.phase = .done
                    demo.body = "演示命令已单次放行并完成！"
                    demo.expiresAt = Date().addingTimeInterval(3.0)
                    demo.updatedAt = Date()
                    self.sessions[cardId] = demo
                    self.setTransientAnimation(.hop, duration: 1.8)
                    self.refreshCards()
                    self.syncPetAnimationToSessions()
                }
            } else {
                // Show clear green confirmation feedback so user knows click succeeded!
                s.phase = .done
                s.body = "✓ 已单次同意，等待执行…"
                s.expiresAt = now.addingTimeInterval(2.0)
                sessions[cardId] = s
                setTransientAnimation(.working, duration: 1.5)

                // After 1.4s, if PostToolUse still hasn't arrived:
                // - write_file/edit_file takes <50ms locally, so >1.4s reliably means Antigravity's native write-access prompt popped up.
                // - run_command often runs for 10-60s normally, so show normal "working" (clickable to switch if native prompt appeared) without false orange alarm!
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                    guard let self = self, var pending = self.sessions[cardId] else { return }
                    if wasWriteAuth {
                        pending.phase = .approval
                        pending.approvalRequestId = nil
                        pending.body = "Antigravity 正在请求该路径写权限，请点击切回确认"
                        pending.expiresAt = nil
                    } else {
                        pending.phase = .working
                        pending.approvalRequestId = nil
                        pending.body = "命令执行中（如有原生弹窗可点击切回 ↗）"
                        pending.expiresAt = Date().addingTimeInterval(600)
                    }
                    pending.updatedAt = Date()
                    self.sessions[cardId] = pending
                    self.refreshCards()
                    self.syncPetAnimationToSessions()
                }
            }
        } else {
            playSound("Pop")
            s.phase = .error
            s.codePreview = nil
            s.body = "✕ 已拒绝本次操作。"
            s.expiresAt = now.addingTimeInterval(2.5)
            sessions[cardId] = s
            setTransientAnimation(.wave, duration: 1.5)
        }
        refreshCards()
        savePersistedSessions()
        syncPetAnimationToSessions()
    }

    private func activateAntigravityApp() {
        let apps = NSWorkspace.shared.runningApplications
        let running = apps.first(where: {
            let bid = ($0.bundleIdentifier ?? "").lowercased()
            let name = ($0.localizedName ?? "").lowercased()
            return bid == "com.google.antigravity" || ((name == "antigravity" || bid.contains("antigravity")) && $0.activationPolicy == .regular)
        })
        let appURL = running?.bundleURL ?? URL(fileURLWithPath: "/Applications/Antigravity.app")
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { _, _ in }
    }

    private func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            NSColor.black.setStroke()
            NSColor.black.setFill()

            // Minimalist geometric fox head + pointed ears (monochrome template)
            let outline = NSBezierPath()
            outline.lineWidth = 1.6
            outline.lineCapStyle = .round
            outline.lineJoinStyle = .round

            // Left ear -> forehead -> right ear -> right cheek -> chin -> left cheek -> close
            outline.move(to: NSPoint(x: 3.0, y: 10.5))
            outline.line(to: NSPoint(x: 4.0, y: 15.8))
            outline.line(to: NSPoint(x: 7.4, y: 12.6))
            outline.line(to: NSPoint(x: 10.6, y: 12.6))
            outline.line(to: NSPoint(x: 14.0, y: 15.8))
            outline.line(to: NSPoint(x: 15.0, y: 10.5))
            outline.line(to: NSPoint(x: 14.2, y: 6.2))
            outline.line(to: NSPoint(x: 9.0, y: 2.6))
            outline.line(to: NSPoint(x: 3.8, y: 6.2))
            outline.close()
            outline.stroke()

            // Minimal eyes
            NSBezierPath(ovalIn: NSRect(x: 6.0, y: 7.8, width: 1.7, height: 1.7)).fill()
            NSBezierPath(ovalIn: NSRect(x: 10.3, y: 7.8, width: 1.7, height: 1.7)).fill()
            return true
        }
        img.isTemplate = true
        return img
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            btn.image = makeMenuBarIcon()
            btn.imagePosition = .imageOnly
            btn.toolTip = "AgyPet — Antigravity 智能伙伴"
        }
        statusItem.menu = buildMenu()
    }

    private func rebuildStatusMenu() {
        statusItem.menu = buildMenu()
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        let petName = sheet?.metadata.displayName ?? "Miyabi"
        let header = NSMenuItem(title: "AgyPet · \(petName)", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let toggleVis = NSMenuItem(title: isVisible ? "隐藏伙伴" : "显示伙伴", action: #selector(toggleVisibility), keyEquivalent: "")
        toggleVis.target = self
        menu.addItem(toggleVis)

        let clearItem = NSMenuItem(title: "清空所有气泡", action: #selector(clearAllBubbles), keyEquivalent: "")
        clearItem.target = self
        menu.addItem(clearItem)

        let centerItem = NSMenuItem(title: "唤回右下角", action: #selector(resetPosition), keyEquivalent: "")
        centerItem.target = self
        menu.addItem(centerItem)

        menu.addItem(.separator())

        let authItem = NSMenuItem(title: "气泡内单次授权 (同意/拒绝)", action: #selector(toggleBubbleAuth), keyEquivalent: "")
        authItem.target = self
        authItem.state = bubbleAuthEnabled ? .on : .off
        menu.addItem(authItem)

        let wanderItem = NSMenuItem(title: "自由走动", action: #selector(toggleWander), keyEquivalent: "")
        wanderItem.target = self
        wanderItem.state = wanderEnabled ? .on : .off
        menu.addItem(wanderItem)

        let soundItem = NSMenuItem(title: "完成与询问提示音", action: #selector(toggleSound), keyEquivalent: "")
        soundItem.target = self
        soundItem.state = soundEnabled ? .on : .off
        menu.addItem(soundItem)

        let scaleMenu = NSMenu()
        for s in PetScale.allCases {
            let item = NSMenuItem(title: s.label, action: #selector(selectScale(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = s.rawValue
            item.state = (s == scale) ? .on : .off
            scaleMenu.addItem(item)
        }
        let scaleParent = NSMenuItem(title: "大小设置", action: nil, keyEquivalent: "")
        scaleParent.submenu = scaleMenu
        menu.addItem(scaleParent)

        availablePets = SpriteSheet.discoverPets()
        if !availablePets.isEmpty {
            let petMenu = NSMenu()
            for opt in availablePets {
                let item = NSMenuItem(title: "\(opt.metadata.displayName) (\(opt.folderName))", action: #selector(selectPet(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = opt.folderName
                item.state = (opt.folderName == currentPetFolder) ? .on : .off
                petMenu.addItem(item)
            }
            let petParent = NSMenuItem(title: "切换模型 (~/.codex/pets)", action: nil, keyEquivalent: "")
            petParent.submenu = petMenu
            menu.addItem(petParent)
        }

        menu.addItem(.separator())

        let testItem = NSMenuItem(title: "测试气泡内授权卡片", action: #selector(sendTestNotification), keyEquivalent: "")
        testItem.target = self
        menu.addItem(testItem)

        let quitItem = NSMenuItem(title: "退出 AgyPet", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func toggleVisibility() {
        isVisible.toggle()
        if isVisible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
        rebuildStatusMenu()
    }

    @objc private func clearAllBubbles() {
        for s in sessions.values {
            if let reqId = s.approvalRequestId {
                EventWatcher.writeApprovalReply(requestId: reqId, decision: "force_ask")
            }
        }
        sessions.removeAll()
        refreshCards()
        savePersistedSessions()
        syncPetAnimationToSessions()
    }

    @objc private func resetPosition() {
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let x = screenFrame.maxX - panelWidth - 18
        let y = screenFrame.minY + 14
        panel.setFrameOrigin(NSPoint(x: x, y: y))
        isVisible = true
        panel.orderFrontRegardless()
        setTransientAnimation(.wave, duration: 1.8)
        rebuildStatusMenu()
    }

    @objc private func toggleBubbleAuth() {
        bubbleAuthEnabled.toggle()
        EventWatcher.setBubbleAuthEnabled(bubbleAuthEnabled)
        rebuildStatusMenu()
    }

    @objc private func toggleWander() {
        wanderEnabled.toggle()
        if !wanderEnabled && (state == .walkLeft || state == .walkRight) {
            transition(to: .idle)
        }
        rebuildStatusMenu()
    }

    @objc private func toggleSound() {
        soundEnabled.toggle()
        rebuildStatusMenu()
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? CGFloat, let chosen = PetScale(rawValue: raw) {
            scale = chosen
            updateSpriteSize()
            refreshCards()
            rebuildStatusMenu()
        }
    }

    @objc private func selectPet(_ sender: NSMenuItem) {
        if let folder = sender.representedObject as? String {
            loadPet(folderName: folder)
            setTransientAnimation(.wave, duration: 2.0)
            showPetChatBubble("已切换到 \(sheet?.metadata.displayName ?? folder)！", duration: 3.0)
            rebuildStatusMenu()
        }
    }

    @objc private func sendTestNotification() {
        let now = Date().timeIntervalSince1970
        handleHookEvent(PetHookEvent(
            event: "PreToolUse",
            requestId: "demo-req-1",
            toolCallId: "demo-tool-1",
            conversationId: "demo-auth-1",
            workspaceName: "agy-pet",
            tool: "run_command",
            detail: "请求沙箱外执行命令",
            commandLine: "git push origin main",
            error: nil,
            terminationReason: nil,
            invocationNum: nil,
            lastUserInput: "测试单次授权",
            message: nil,
            questions: nil,
            isQuestion: false,
            needsApproval: true,
            fullyIdle: nil,
            timestamp: now
        ))
    }

    @objc private func quitApp() {
        shutdown()
        NSApp.terminate(nil)
    }

    private func handlePetClick() {
        lastActivityAt = Date()
        let line = petClickLines.randomElement() ?? "随时待命！"
        setTransientAnimation(Bool.random() ? .hop : .wave, duration: 1.8)
        showPetChatBubble(line, duration: 3.0)
    }

    private func showPetChatBubble(_ text: String, duration: TimeInterval) {
        let now = Date()
        sessions["pet-chat"] = ConversationSession(
            id: "pet-chat",
            conversationTitle: nil,
            workspaceName: nil,
            topic: nil,
            phase: .custom,
            body: text,
            codePreview: nil,
            options: [],
            approvalRequestId: nil,
            startedAt: now,
            updatedAt: now,
            expiresAt: now.addingTimeInterval(duration),
            color: NSColor(calibratedRed: 0.42, green: 0.78, blue: 0.98, alpha: 1.0)
        )
        refreshCards()
    }

    private func setTransientAnimation(_ newState: PetState, duration: TimeInterval) {
        transition(to: newState)
        animOverrideUntil = Date().addingTimeInterval(duration)
    }

    private func transition(to newState: PetState) {
        if state != newState {
            state = newState
            frameIndex = 0
        }
        updateCurrentFrame()
    }

    private func playSound(_ name: String) {
        guard soundEnabled else { return }
        NSSound(named: NSSound.Name(name))?.play()
    }

    private func handleHookEvent(_ ev: PetHookEvent) {
        let now = Date()
        lastActivityAt = now
        nextAutonomousSwitchAt = now.addingTimeInterval(8)

        let convId = (ev.conversationId?.isEmpty == false) ? ev.conversationId! : "default"
        if convId != "default" && convId != "custom-notice" && !convId.hasPrefix("demo-") {
            fetchConversationTitleIfNeeded(convId: convId)
        }

        var session = sessions[convId] ?? ConversationSession(
            id: convId,
            conversationTitle: titleCache[convId],
            workspaceName: ev.workspaceName,
            topic: ev.lastUserInput,
            phase: .thinking,
            body: "",
            codePreview: nil,
            options: [],
            approvalRequestId: nil,
            startedAt: now,
            updatedAt: now,
            expiresAt: nil,
            color: colorForConversation(convId)
        )
        if let cached = titleCache[convId], !cached.isEmpty {
            session.conversationTitle = cached
        }

        if let ws = ev.workspaceName, !ws.isEmpty { session.workspaceName = ws }
        if let topic = ev.lastUserInput, !topic.isEmpty { session.topic = topic }
        session.updatedAt = now

        switch ev.event {
        case "SessionStart":
            session.phase = .custom
            session.body = "新会话已开启，随时待命！"
            session.codePreview = nil
            session.options = []
            session.approvalRequestId = nil
            session.expiresAt = now.addingTimeInterval(4.0)
            sessions[convId] = session
            setTransientAnimation(.wave, duration: 2.2)

        case "PreInvocation":
            if session.phase != .thinking && session.phase != .working {
                session.startedAt = now
            }
            session.phase = .thinking
            session.body = "正在分析与思考方案…"
            session.codePreview = nil
            session.options = []
            session.approvalRequestId = nil
            session.expiresAt = now.addingTimeInterval(600)
            sessions[convId] = session

        case "PreToolUse":
            if session.phase != .thinking && session.phase != .working {
                session.startedAt = now
            }
            if ev.tool == "ask_question" || (ev.isQuestion == true) {
                let askKey = "ask::\(convId)::\(ev.toolCallId ?? "q")"
                var askSession = session
                askSession.phase = .asking
                askSession.codePreview = nil
                askSession.approvalRequestId = nil
                if let firstQ = ev.questions?.first {
                    askSession.body = firstQ.question
                    askSession.options = firstQ.options
                } else if let d = ev.detail, !d.isEmpty {
                    askSession.body = d
                    askSession.options = []
                } else {
                    askSession.body = "有一个问题需要你确认，点击切回 Antigravity 回复。"
                    askSession.options = []
                }
                askSession.expiresAt = nil
                sessions[askKey] = ConversationSession(
                    id: askKey,
                    conversationTitle: session.conversationTitle ?? titleCache[convId],
                    workspaceName: askSession.workspaceName,
                    topic: askSession.topic,
                    phase: .asking,
                    body: askSession.body,
                    codePreview: nil,
                    options: askSession.options,
                    approvalRequestId: nil,
                    startedAt: now,
                    updatedAt: now,
                    expiresAt: nil,
                    color: session.color
                )
                playSound("Pop")
            } else if ev.needsApproval == true, let reqId = ev.requestId {
                let authKey = "auth::\(convId)::\(ev.toolCallId ?? reqId)"
                sessions[authKey] = ConversationSession(
                    id: authKey,
                    conversationTitle: session.conversationTitle ?? titleCache[convId],
                    workspaceName: session.workspaceName,
                    topic: session.topic,
                    phase: .approval,
                    body: ev.detail ?? "请求授权（仅本次有效）",
                    codePreview: ev.commandLine,
                    options: [],
                    approvalRequestId: reqId,
                    startedAt: now,
                    updatedAt: now,
                    expiresAt: nil,
                    color: session.color
                )
                playSound("Pop")
            } else if ev.tool != "update_steps" && ev.tool != "update_focus" {
                session.phase = .working
                session.codePreview = nil
                session.options = []
                session.approvalRequestId = nil
                let baseLabel = friendlyToolLabel(ev.tool ?? "")
                if let d = ev.detail, !d.isEmpty {
                    session.body = "\(baseLabel)：\(d)"
                } else {
                    session.body = "\(baseLabel)…"
                }
                session.expiresAt = now.addingTimeInterval(600)
                sessions[convId] = session
            }

        case "PostToolUse":
            if let tid = ev.toolCallId {
                let authKey = "auth::\(convId)::\(tid)"
                if let existing = sessions[authKey], existing.phase == .done {
                    // Keep brief "✓ 已单次同意" feedback for at least 1.0s so user sees click registered
                    let minDisplayUntil = existing.updatedAt.addingTimeInterval(1.0)
                    if Date() < minDisplayUntil {
                        var keep = existing
                        keep.expiresAt = minDisplayUntil
                        sessions[authKey] = keep
                    } else {
                        sessions.removeValue(forKey: authKey)
                    }
                } else {
                    sessions.removeValue(forKey: authKey)
                }
                sessions.removeValue(forKey: "ask::\(convId)::\(tid)")
            }
            if let err = ev.error, !err.isEmpty {
                session.phase = .error
                session.body = "工具执行报错：\(String(err.prefix(64)))"
                session.codePreview = nil
                session.options = []
                session.approvalRequestId = nil
                session.expiresAt = now.addingTimeInterval(12.0)
                sessions[convId] = session
            }

        case "Stop":
            // Clear any remaining per-tool auth/ask cards belonging to this conversation
            for key in Array(sessions.keys) {
                if key.hasPrefix("auth::\(convId)::") || key.hasPrefix("ask::\(convId)::") {
                    sessions.removeValue(forKey: key)
                }
            }
            let reason = ev.terminationReason ?? "NO_TOOL_CALL"
            session.codePreview = nil
            session.approvalRequestId = nil
            switch reason {
            case "NO_TOOL_CALL":
                if ev.fullyIdle == false {
                    // Background tasks or subagents are still running!
                    session.phase = .working
                    session.body = "后台任务 / 测试仍在运行中…"
                    session.options = []
                    session.expiresAt = now.addingTimeInterval(1800)
                    sessions[convId] = session
                } else {
                    session.phase = .done
                    session.body = (ev.message?.isEmpty == false) ? ev.message! : "任务已完成！点击查看结果。"
                    session.options = []
                    session.expiresAt = now.addingTimeInterval(15.0)
                    sessions[convId] = session
                    setTransientAnimation(.hop, duration: 3.5)
                    playSound("Glass")
                }

            case "TERMINAL_STEP_TYPE":
                session.phase = .asking
                session.body = "方案或步骤已就绪，等你确认后继续。"
                session.options = []
                session.expiresAt = nil
                sessions[convId] = session
                setTransientAnimation(.wave, duration: 2.5)
                playSound("Pop")

            case "ERROR":
                session.phase = .error
                session.body = "执行遇到错误，需要你查看一下！"
                session.options = []
                session.expiresAt = now.addingTimeInterval(20.0)
                sessions[convId] = session
                setTransientAnimation(.alert, duration: 4.5)
                playSound("Basso")

            case "USER_CANCELED":
                sessions.removeValue(forKey: convId)

            default:
                session.phase = .asking
                session.body = "已暂停（\(reason)），等你下一步指示。"
                session.options = []
                session.expiresAt = now.addingTimeInterval(20.0)
                sessions[convId] = session
                setTransientAnimation(.alert, duration: 3.5)
                playSound("Pop")
            }

        default:
            if let msg = ev.message, !msg.isEmpty {
                session.phase = .custom
                session.body = msg
                session.codePreview = nil
                session.options = []
                session.approvalRequestId = nil
                session.expiresAt = now.addingTimeInterval(6.0)
                sessions[convId] = session
                setTransientAnimation(.wave, duration: 2.5)
                playSound("Pop")
            }
        }

        refreshCards()
        savePersistedSessions()
        syncPetAnimationToSessions()
    }

    private func friendlyToolLabel(_ tool: String) -> String {
        switch tool {
        case "run_command": return "执行命令"
        case "edit_file": return "修改代码"
        case "write_file": return "写入文件"
        case "read_file": return "阅读文件"
        case "search_web": return "联网搜索"
        case "invoke_subagent": return "调度子代理"
        default:
            return tool.isEmpty ? "执行工具" : "调用 \(tool)"
        }
    }

    private func syncPetAnimationToSessions() {
        guard !isDragging else { return }
        if let until = animOverrideUntil, Date() < until {
            return
        }
        animOverrideUntil = nil

        let phases = sessions.values.map { $0.phase }
        if phases.contains(.asking) || phases.contains(.approval) || phases.contains(.error) {
            transition(to: .alert)
        } else if phases.contains(.working) {
            transition(to: .working)
        } else if phases.contains(.thinking) {
            transition(to: .thinking)
        } else if state == .thinking || state == .working || state == .alert {
            transition(to: .idle)
        }
    }

    private func fetchConversationTitleIfNeeded(convId: String, force: Bool = false) {
        if titleFetchInFlight.contains(convId) { return }
        if !force, let last = titleLastFetchedAt[convId], Date().timeIntervalSince(last) < 10.0 {
            return
        }

        let lsEnvPath = "\(EventWatcher.eventsDir)/.ls_env.json"
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: lsEnvPath)),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let address = dict["address"], !address.isEmpty,
              let token = dict["token"], !token.isEmpty,
              let url = URL(string: "http://\(address)/product.v1.ConversationService/GetConversation") else {
            return
        }

        titleFetchInFlight.insert(convId)
        titleLastFetchedAt[convId] = Date()
        var req = URLRequest(url: url, timeoutInterval: 2.0)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        req.setValue(token, forHTTPHeaderField: "x-antigravity-csrf-token")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["conversationId": convId])

        URLSession.shared.dataTask(with: req) { [weak self] respData, _, _ in
            var resolvedTitle: String? = nil
            if let d = respData,
               let root = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                let conv = (root["conversation"] as? [String: Any]) ?? root
                let annotations = conv["annotations"] as? [String: Any]
                let state = conv["state"] as? [String: Any]
                if let t = annotations?["title"] as? String, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedTitle = t.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if let s = state?["summary"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    resolvedTitle = s.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.titleFetchInFlight.remove(convId)
                if let title = resolvedTitle, !title.isEmpty {
                    let changed = (self.titleCache[convId] != title)
                    self.titleCache[convId] = title
                    var updatedAny = false
                    for (k, var sess) in self.sessions where sess.baseConvId == convId {
                        if sess.conversationTitle != title {
                            sess.conversationTitle = title
                            self.sessions[k] = sess
                            updatedAny = true
                        }
                    }
                    if changed || updatedAny {
                        self.refreshCards()
                        self.savePersistedSessions()
                    }
                }
            }
        }.resume()
    }

    private func refreshCards() {
        let now = Date()
        let dotsCount = Int(now.timeIntervalSince1970 * 2) % 3 + 1
        let dots = String(repeating: ".", count: dotsCount)

        // If a conversation has an active approval or ask card, hide its redundant thinking/working card
        var convsWithUrgentCard: Set<String> = []
        for (key, s) in sessions {
            if key.hasPrefix("auth::") || key.hasPrefix("ask::") {
                convsWithUrgentCard.insert(s.baseConvId)
            }
        }

        let visibleSessions = sessions.values.filter { s in
            if !s.id.hasPrefix("auth::") && !s.id.hasPrefix("ask::") && convsWithUrgentCard.contains(s.id) {
                return false
            }
            return true
        }

        let sorted = visibleSessions.sorted { a, b in
            let pa = phasePriority(a.phase)
            let pb = phasePriority(b.phase)
            if pa != pb { return pa > pb }
            return a.updatedAt > b.updatedAt
        }

        let built: [BubbleCard] = sorted.prefix(4).map { s in
            let elapsed = max(0, Int(now.timeIntervalSince(s.startedAt)))
            let elapsedStr = elapsed >= 60 ? "\(elapsed / 60)m\(elapsed % 60)s" : "\(elapsed)s"

            switch s.phase {
            case .thinking:
                return BubbleCard(
                    id: s.id,
                    icon: "💭",
                    header: s.displayHeader,
                    statusTag: "思考中\(dots) \(elapsedStr)",
                    body: s.body,
                    codePreview: nil,
                    options: [],
                    approvalRequestId: nil,
                    footerHint: nil,
                    accentColor: s.color,
                    isUrgent: false,
                    isClickableToOpenApp: true
                )
            case .working:
                return BubbleCard(
                    id: s.id,
                    icon: "⚙️",
                    header: s.displayHeader,
                    statusTag: "执行中\(dots) \(elapsedStr)",
                    body: s.body,
                    codePreview: nil,
                    options: [],
                    approvalRequestId: nil,
                    footerHint: nil,
                    accentColor: s.color,
                    isUrgent: false,
                    isClickableToOpenApp: true
                )
            case .asking:
                return BubbleCard(
                    id: s.id,
                    icon: "💬",
                    header: s.displayHeader,
                    statusTag: "等待回复",
                    body: s.body,
                    codePreview: nil,
                    options: s.options,
                    approvalRequestId: nil,
                    footerHint: "点击切回 Antigravity 回复 ↗",
                    accentColor: NSColor.systemYellow,
                    isUrgent: true,
                    isClickableToOpenApp: true
                )
            case .approval:
                return BubbleCard(
                    id: s.id,
                    icon: "🔐",
                    header: s.displayHeader,
                    statusTag: s.approvalRequestId != nil ? "单次授权" : "等待确认",
                    body: s.body,
                    codePreview: s.codePreview,
                    options: [],
                    approvalRequestId: s.approvalRequestId,
                    footerHint: s.approvalRequestId != nil ? nil : "已转交 Antigravity，点击切回确认 ↗",
                    accentColor: NSColor.systemOrange,
                    isUrgent: true,
                    isClickableToOpenApp: s.approvalRequestId == nil
                )
            case .done:
                return BubbleCard(
                    id: s.id,
                    icon: "✨",
                    header: s.displayHeader,
                    statusTag: "已完成",
                    body: s.body,
                    codePreview: nil,
                    options: [],
                    approvalRequestId: nil,
                    footerHint: "点击切回 Antigravity 查看 ↗",
                    accentColor: NSColor.systemGreen,
                    isUrgent: false,
                    isClickableToOpenApp: true
                )
            case .error:
                return BubbleCard(
                    id: s.id,
                    icon: "❗️",
                    header: s.displayHeader,
                    statusTag: "出错",
                    body: s.body,
                    codePreview: nil,
                    options: [],
                    approvalRequestId: nil,
                    footerHint: "点击切回 Antigravity 排查 ↗",
                    accentColor: NSColor.systemRed,
                    isUrgent: true,
                    isClickableToOpenApp: true
                )
            case .custom:
                return BubbleCard(
                    id: s.id,
                    icon: "🦊",
                    header: s.displayHeader,
                    statusTag: "",
                    body: s.body,
                    codePreview: nil,
                    options: [],
                    approvalRequestId: nil,
                    footerHint: nil,
                    accentColor: s.color,
                    isUrgent: false,
                    isClickableToOpenApp: false
                )
            }
        }

        petView.cards = built
        syncPanelHeight()
    }

    private func phasePriority(_ p: SessionPhase) -> Int {
        switch p {
        case .approval: return 6
        case .asking: return 5
        case .error: return 4
        case .working: return 3
        case .thinking: return 2
        case .done: return 1
        case .custom: return 0
        }
    }

    private func startLoop() {
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        let now = Date()
        let nowSec = now.timeIntervalSince1970

        var changed = false
        for (id, var s) in sessions {
            if let exp = s.expiresAt, now >= exp {
                if let reqId = s.approvalRequestId {
                    // Hook timed out and handed off to Antigravity's native UI with force_ask: keep the card pinned!
                    EventWatcher.writeApprovalReply(requestId: reqId, decision: "force_ask")
                    s.approvalRequestId = nil
                    s.expiresAt = nil
                    s.updatedAt = now
                    sessions[id] = s
                } else {
                    sessions.removeValue(forKey: id)
                }
                changed = true
            }
        }

        let hasTimer = sessions.values.contains { $0.phase == .thinking || $0.phase == .working }
        if changed || (hasTimer && (nowSec - lastCardRefreshTick >= 0.5)) {
            lastCardRefreshTick = nowSec
            refreshCards()
        }

        // Periodically refresh titles for currently displayed conversations (10s TTL inside helper)
        for s in sessions.values {
            let cid = s.baseConvId
            if cid != "default" && cid != "custom-notice" && cid != "pet-chat" && !cid.hasPrefix("demo-") {
                fetchConversationTitleIfNeeded(convId: cid)
            }
        }

        if let until = animOverrideUntil, now >= until {
            animOverrideUntil = nil
            syncPetAnimationToSessions()
        }

        let hasActiveSession = sessions.values.contains {
            $0.phase == .thinking || $0.phase == .working || $0.phase == .asking || $0.phase == .approval
        }

        if !isDragging && animOverrideUntil == nil && !hasActiveSession {
            let idleDuration = now.timeIntervalSince(lastActivityAt)
            if idleDuration > 120 && state != .sleep {
                transition(to: .sleep)
            } else if state != .sleep && now >= nextAutonomousSwitchAt {
                if wanderEnabled && state == .idle && Double.random(in: 0...1) < 0.45 {
                    let dir: PetState = Bool.random() ? .walkLeft : .walkRight
                    transition(to: dir)
                    nextAutonomousSwitchAt = now.addingTimeInterval(Double.random(in: 2.2...4.5))
                } else {
                    transition(to: .idle)
                    nextAutonomousSwitchAt = now.addingTimeInterval(Double.random(in: 5.0...11.0))
                }
            }
        }

        if !isDragging && (state == .walkLeft || state == .walkRight) {
            let speed: CGFloat = 1.0
            var origin = panel.frame.origin
            let screenFrame = (panel.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
            let minX = screenFrame.minX + 10
            let maxX = screenFrame.maxX - panelWidth - 10

            if state == .walkRight {
                origin.x += speed
                if origin.x >= maxX {
                    origin.x = maxX
                    transition(to: .walkLeft)
                }
            } else {
                origin.x -= speed
                if origin.x <= minX {
                    origin.x = minX
                    transition(to: .walkRight)
                }
            }
            panel.setFrameOrigin(origin)
        }

        if nowSec - lastFrameTick >= state.frameInterval {
            lastFrameTick = nowSec
            advanceFrame()
        }
    }

    private func advanceFrame() {
        guard let sheet = sheet else { return }
        let frames = sheet.frames(for: state.rowIndex)
        guard !frames.isEmpty else { return }

        if state == .sleep {
            if frameIndex < 2 {
                frameIndex += 1
            } else if frames.count > 3 {
                frameIndex = (frameIndex == 3) ? 2 : 3
            } else {
                frameIndex = frames.count - 1
            }
        } else {
            frameIndex = (frameIndex + 1) % frames.count
        }
        petView.currentFrame = frames[min(frameIndex, frames.count - 1)]
    }

    private func updateCurrentFrame() {
        guard let sheet = sheet else { return }
        let frames = sheet.frames(for: state.rowIndex)
        guard !frames.isEmpty else { return }
        petView.currentFrame = frames[min(frameIndex, frames.count - 1)]
    }
}
