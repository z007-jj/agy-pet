import Foundation
import AppKit

struct BubbleCard {
    let id: String
    let icon: String
    let header: String
    let statusTag: String
    let body: String
    let codePreview: String?
    let options: [String]
    let approvalRequestId: String?
    let footerHint: String?
    let accentColor: NSColor
    let isUrgent: Bool
    let isClickableToOpenApp: Bool
}

private struct RenderedCardHitBox {
    let cardId: String
    let cardRect: NSRect
    let closeRect: NSRect
    let approveRect: NSRect?
    let denyRect: NSRect?
    let approvalRequestId: String?
    let isClickableToOpenApp: Bool
}

final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .floating
        self.backgroundColor = .clear
        self.isOpaque = false
        self.hasShadow = false
        self.ignoresMouseEvents = false
        self.isMovableByWindowBackground = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }
}

final class PetView: NSView {
    var currentFrame: CGImage? {
        didSet { needsDisplay = true }
    }
    var spriteSize: NSSize = NSSize(width: 92, height: 100) {
        didSet {
            recomputeCardLayout()
            needsDisplay = true
        }
    }
    var cards: [BubbleCard] = [] {
        didSet {
            recomputeCardLayout()
            needsDisplay = true
        }
    }

    var onPetClicked: (() -> Void)?
    var onCardClicked: ((String, Bool) -> Void)?
    var onCardDismissed: ((String) -> Void)?
    var onApprovalAction: ((String, String, String) -> Void)? // (cardId, requestId, "allow"|"deny")
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var contextMenuProvider: (() -> NSMenu)?

    private var dragStartScreenPoint: NSPoint?
    private var dragStartWindowOrigin: NSPoint?
    private var didDrag = false
    private var hitBoxes: [RenderedCardHitBox] = []

    override var isFlipped: Bool { false }

    private var spriteRect: CGRect {
        let spriteX = floor((bounds.width - spriteSize.width) / 2.0)
        let spriteY: CGFloat = 5.0
        return CGRect(x: spriteX, y: spriteY, width: spriteSize.width, height: spriteSize.height)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        if spriteRect.insetBy(dx: -5, dy: -4).contains(local) {
            return self
        }
        for box in hitBoxes {
            if box.cardRect.contains(local) {
                return self
            }
        }
        return nil
    }

    private func measureCardHeight(_ card: BubbleCard, cardWidth: CGFloat) -> CGFloat {
        let innerW = cardWidth - 22
        var h: CGFloat = 8 // top padding
        h += 15 + 3 // header
        if !card.body.isEmpty {
            let rect = NSAttributedString(string: card.body, attributes: [
                .font: NSFont.systemFont(ofSize: 11.2, weight: .regular)
            ]).boundingRect(with: NSSize(width: innerW, height: 110), options: [.usesLineFragmentOrigin, .usesFontLeading])
            h += ceil(rect.height) + 4
        }
        if let code = card.codePreview, !code.isEmpty {
            let rect = NSAttributedString(string: code, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.0, weight: .regular)
            ]).boundingRect(with: NSSize(width: innerW - 10, height: 60), options: [.usesLineFragmentOrigin, .usesFontLeading])
            h += ceil(rect.height) + 10
        }
        if !card.options.isEmpty {
            let optFont = NSFont.systemFont(ofSize: 10.5, weight: .medium)
            for opt in card.options {
                let rect = NSAttributedString(string: "1. \(opt)", attributes: [.font: optFont])
                    .boundingRect(with: NSSize(width: innerW - 8, height: 40), options: [.usesLineFragmentOrigin, .usesFontLeading])
                h += ceil(rect.height) + 4
            }
            h += 2
        }
        if card.approvalRequestId != nil {
            h += 28 // approve/deny button row
        } else if card.footerHint != nil {
            h += 14
        }
        h += 7 // bottom padding
        return max(42, h)
    }

    func requiredContentHeight(maxHeight: CGFloat) -> CGFloat {
        let baseH = ceil(spriteSize.height) + 14
        guard !cards.isEmpty else { return baseH }

        let cardWidth: CGFloat = bounds.width - 14
        let gap: CGFloat = 6
        var cursorY: CGFloat = spriteRect.maxY + 8
        var usedAny = false

        for card in cards {
            let h = measureCardHeight(card, cardWidth: cardWidth)
            if cursorY + h > maxHeight - 6 {
                break
            }
            cursorY += h + gap
            usedAny = true
        }
        return usedAny ? min(maxHeight, ceil(cursorY + 2)) : baseH
    }

    private func recomputeCardLayout() {
        hitBoxes.removeAll()
        guard !cards.isEmpty else { return }

        let cardWidth: CGFloat = bounds.width - 14
        let cardX: CGFloat = 7
        let gap: CGFloat = 6
        var cursorY: CGFloat = spriteRect.maxY + 8

        for card in cards {
            let h = measureCardHeight(card, cardWidth: cardWidth)
            if cursorY + h > bounds.height - 6 {
                break
            }
            let rect = NSRect(x: cardX, y: cursorY, width: cardWidth, height: h)
            let closeRect = NSRect(x: rect.maxX - 21, y: rect.maxY - 20, width: 16, height: 16)

            var approveRect: NSRect? = nil
            var denyRect: NSRect? = nil
            if card.approvalRequestId != nil {
                let btnY = rect.minY + 7
                let btnH: CGFloat = 22
                let innerX = rect.minX + 13
                let innerW = rect.width - 21
                let btnGap: CGFloat = 6
                let btnW = floor((innerW - btnGap) / 2.0)
                approveRect = NSRect(x: innerX, y: btnY, width: btnW, height: btnH)
                denyRect = NSRect(x: innerX + btnW + btnGap, y: btnY, width: btnW, height: btnH)
            }

            hitBoxes.append(RenderedCardHitBox(
                cardId: card.id,
                cardRect: rect,
                closeRect: closeRect,
                approveRect: approveRect,
                denyRect: denyRect,
                approvalRequestId: card.approvalRequestId,
                isClickableToOpenApp: card.isClickableToOpenApp
            ))
            cursorY += h + gap
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        recomputeCardLayout()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let sRect = spriteRect
        if let frame = currentFrame {
            ctx.saveGState()
            ctx.interpolationQuality = .none
            ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 5, color: NSColor.black.withAlphaComponent(0.28).cgColor)
            ctx.draw(frame, in: sRect)
            ctx.restoreGState()
        }

        for (idx, box) in hitBoxes.enumerated() {
            guard idx < cards.count else { break }
            drawCard(cards[idx], box: box, drawTail: idx == 0)
        }
    }

    private func drawCard(_ card: BubbleCard, box: RenderedCardHitBox, drawTail: Bool) {
        let rect = box.cardRect
        let closeRect = box.closeRect

        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowOffset = NSSize(width: 0, height: -2.5)
        shadow.shadowBlurRadius = 8
        shadow.set()

        let bgPath = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        let bgColor = card.isUrgent
            ? NSColor(calibratedRed: 0.14, green: 0.13, blue: 0.20, alpha: 0.95)
            : NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.17, alpha: 0.92)
        bgColor.setFill()
        bgPath.fill()

        if drawTail {
            let midX = bounds.width / 2.0
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: midX - 5, y: rect.minY + 1))
            tail.line(to: NSPoint(x: midX + 5, y: rect.minY + 1))
            tail.line(to: NSPoint(x: midX, y: rect.minY - 6))
            tail.close()
            tail.fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // Left colored bar
        let barRect = NSRect(x: rect.minX + 4.5, y: rect.minY + 7, width: 3.0, height: rect.height - 14)
        card.accentColor.setFill()
        NSBezierPath(roundedRect: barRect, xRadius: 1.5, yRadius: 1.5).fill()

        // Border
        card.accentColor.withAlphaComponent(card.isUrgent ? 0.9 : 0.45).setStroke()
        bgPath.lineWidth = card.isUrgent ? 1.4 : 0.9
        bgPath.stroke()

        let contentX = rect.minX + 13
        let contentW = rect.width - 21
        var topY = rect.maxY - 7

        // Status tag
        let statusAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.8, weight: .semibold),
            .foregroundColor: card.accentColor
        ]
        let statusStr = NSAttributedString(string: card.statusTag, attributes: statusAttrs)
        let statusSize = statusStr.size()
        let statusX = closeRect.minX - statusSize.width - 5
        statusStr.draw(at: NSPoint(x: max(contentX + 70, statusX), y: topY - 13))

        // Header
        let headerMaxW = max(55, statusX - contentX - 5)
        let headerPara = NSMutableParagraphStyle()
        headerPara.lineBreakMode = .byTruncatingTail
        let headerAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.8, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.95),
            .paragraphStyle: headerPara
        ]
        let headerTitle = card.icon.isEmpty ? card.header : "\(card.icon) \(card.header)"
        NSAttributedString(string: headerTitle, attributes: headerAttrs)
            .draw(in: NSRect(x: contentX, y: topY - 14, width: headerMaxW, height: 15))

        // Close "×"
        NSAttributedString(string: "×", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.55)
        ]).draw(at: NSPoint(x: closeRect.minX + 3, y: closeRect.minY + 1))

        topY -= 18

        // Body
        if !card.body.isEmpty {
            let bodyPara = NSMutableParagraphStyle()
            bodyPara.lineBreakMode = .byWordWrapping
            bodyPara.lineSpacing = 1.2
            let bodyStr = NSAttributedString(string: card.body, attributes: [
                .font: NSFont.systemFont(ofSize: 11.2, weight: .regular),
                .foregroundColor: NSColor.white.withAlphaComponent(0.90),
                .paragraphStyle: bodyPara
            ])
            let b = bodyStr.boundingRect(with: NSSize(width: contentW, height: 110), options: [.usesLineFragmentOrigin, .usesFontLeading])
            let bh = ceil(b.height)
            bodyStr.draw(in: NSRect(x: contentX, y: topY - bh, width: contentW, height: bh + 2))
            topY -= (bh + 4)
        }

        // Command code preview box
        if let code = card.codePreview, !code.isEmpty {
            let codePara = NSMutableParagraphStyle()
            codePara.lineBreakMode = .byCharWrapping
            let codeStr = NSAttributedString(string: code, attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: 10.0, weight: .regular),
                .foregroundColor: NSColor(calibratedRed: 0.98, green: 0.88, blue: 0.65, alpha: 0.95),
                .paragraphStyle: codePara
            ])
            let cb = codeStr.boundingRect(with: NSSize(width: contentW - 10, height: 60), options: [.usesLineFragmentOrigin, .usesFontLeading])
            let ch = ceil(cb.height)
            let codeBox = NSRect(x: contentX, y: topY - ch - 6, width: contentW, height: ch + 6)
            NSColor.black.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: codeBox, xRadius: 5, yRadius: 5).fill()
            codeStr.draw(in: NSRect(x: contentX + 5, y: topY - ch - 3, width: contentW - 10, height: ch + 2))
            topY -= (ch + 10)
        }

        // Options list (for ask_question)
        if !card.options.isEmpty {
            let optPara = NSMutableParagraphStyle()
            optPara.lineBreakMode = .byWordWrapping
            let optAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 10.5, weight: .medium),
                .foregroundColor: NSColor(calibratedRed: 0.86, green: 0.92, blue: 1.0, alpha: 0.95),
                .paragraphStyle: optPara
            ]
            for (i, opt) in card.options.enumerated() {
                let str = NSAttributedString(string: "\(i + 1). \(opt)", attributes: optAttrs)
                let b = str.boundingRect(with: NSSize(width: contentW - 8, height: 40), options: [.usesLineFragmentOrigin, .usesFontLeading])
                let oh = ceil(b.height)
                let pillRect = NSRect(x: contentX, y: topY - oh - 2, width: contentW, height: oh + 3)
                NSColor.white.withAlphaComponent(0.08).setFill()
                NSBezierPath(roundedRect: pillRect, xRadius: 4, yRadius: 4).fill()
                str.draw(in: NSRect(x: contentX + 4, y: topY - oh - 1, width: contentW - 8, height: oh + 2))
                topY -= (oh + 4)
            }
        }

        // Interactive Approve / Deny buttons
        if let appRect = box.approveRect, let denRect = box.denyRect {
            drawPillButton(rect: appRect, title: "✓ 本次同意", fill: NSColor(calibratedRed: 0.16, green: 0.62, blue: 0.36, alpha: 0.95))
            drawPillButton(rect: denRect, title: "✕ 拒绝", fill: NSColor(calibratedRed: 0.72, green: 0.22, blue: 0.24, alpha: 0.92))
        } else if let hint = card.footerHint {
            NSAttributedString(string: hint, attributes: [
                .font: NSFont.systemFont(ofSize: 9.8, weight: .medium),
                .foregroundColor: card.accentColor.withAlphaComponent(0.95)
            ]).draw(at: NSPoint(x: contentX, y: rect.minY + 6))
        }
    }

    private func drawPillButton(rect: NSRect, title: String, fill: NSColor) {
        let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
        fill.setFill()
        path.fill()

        let para = NSMutableParagraphStyle()
        para.alignment = .center
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.8, weight: .semibold),
            .foregroundColor: NSColor.white,
            .paragraphStyle: para
        ]
        let str = NSAttributedString(string: title, attributes: attrs)
        let sz = str.size()
        let textY = rect.minY + floor((rect.height - sz.height) / 2.0) + 1
        str.draw(in: NSRect(x: rect.minX, y: textY, width: rect.width, height: sz.height))
    }

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        let loc = convert(event.locationInWindow, from: nil)

        for box in hitBoxes {
            if let reqId = box.approvalRequestId {
                if let appRect = box.approveRect, appRect.contains(loc) {
                    onApprovalAction?(box.cardId, reqId, "allow")
                    return
                }
                if let denRect = box.denyRect, denRect.contains(loc) {
                    onApprovalAction?(box.cardId, reqId, "deny")
                    return
                }
            }
            if box.closeRect.insetBy(dx: -4, dy: -4).contains(loc) {
                onCardDismissed?(box.cardId)
                return
            }
            if box.cardRect.contains(loc) {
                onCardClicked?(box.cardId, box.isClickableToOpenApp)
                return
            }
        }

        didDrag = false
        dragStartScreenPoint = NSEvent.mouseLocation
        dragStartWindowOrigin = win.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window,
              let startMouse = dragStartScreenPoint,
              let startOrigin = dragStartWindowOrigin else { return }
        let current = NSEvent.mouseLocation
        let dx = current.x - startMouse.x
        let dy = current.y - startMouse.y
        if !didDrag && hypot(dx, dy) > 4 {
            didDrag = true
            onDragBegan?()
        }
        if didDrag {
            win.setFrameOrigin(NSPoint(x: startOrigin.x + dx, y: startOrigin.y + dy))
        }
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            didDrag = false
            onDragEnded?()
        } else if dragStartScreenPoint != nil {
            onPetClicked?()
        }
        dragStartScreenPoint = nil
        dragStartWindowOrigin = nil
    }

    override func rightMouseDown(with event: NSEvent) {
        if let menu = contextMenuProvider?() {
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
    }
}
