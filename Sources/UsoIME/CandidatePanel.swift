import AppKit
import UsoCore

private final class CandidateRow: NSButton {
    static let wordFont = NSFont.systemFont(ofSize: 18)
    private static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
    private static let wordStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return style
    }()

    override func draw(_ dirtyRect: NSRect) {
        let selected = state == .on
        if selected || isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(isHighlighted ? 0.38 : 0.26).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
        }
        let numberFont = Self.numberFont
        let number = String(tag % Composition.pageSize + 1) as NSString
        let size = number.size(withAttributes: [.font: numberFont])
        number.draw(at: NSPoint(x: 16 - size.width / 2, y: floor((bounds.height - size.height) / 2)),
                    withAttributes: [.font: numberFont, .foregroundColor: selected ? NSColor.labelColor : .labelColor.withAlphaComponent(0.68)])

        let font = Self.wordFont
        let height = (title as NSString).size(withAttributes: [.font: font]).height
        let rect = NSRect(x: 31, y: floor((bounds.height - height) / 2), width: bounds.width - 42, height: ceil(height))
        (title as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: NSColor.labelColor,
                                                         .paragraphStyle: Self.wordStyle])
    }
}

private final class CandidateContent: NSView {
    override func draw(_ dirtyRect: NSRect) {
        guard effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua else { return }
        NSColor.black.withAlphaComponent(0.5).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 18, yRadius: 18).fill()
    }
}

@MainActor
final class CandidatePanel {
    private let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
    private let content = CandidateContent()
    private let separator = NSBox()
    private let readingLabel = NSTextField(labelWithString: "")
    private let position = NSTextField(labelWithString: "")
    private weak var owner: InputController?
    private var words: [String] = []
    private var rows: [NSButton] = []

    init() {
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient]
        content.autoresizingMask = [.width, .height]
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.style = .regular
            glass.cornerRadius = 18
            if #available(macOS 27.0, *) {
                glass.effectIsInteractive = true
            }
            glass.contentView = content
            window.contentView = glass
        } else {
            let background = NSVisualEffectView()
            background.material = .popover
            background.state = .active
            background.wantsLayer = true
            background.layer?.cornerRadius = 18
            background.layer?.cornerCurve = .continuous
            background.layer?.masksToBounds = true
            background.addSubview(content)
            window.contentView = background
        }
        separator.boxType = .separator
        content.addSubview(separator)
        for label in [readingLabel, position] {
            label.textColor = .labelColor
            label.lineBreakMode = .byTruncatingTail
            content.addSubview(label)
        }
        readingLabel.font = .systemFont(ofSize: 11)
        position.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        position.alignment = .right
    }

    #if EVALUATION
    var frame: NSRect { window.frame }
    func click(_ index: Int) { rows[index].performClick(nil) }
    #endif

    func show(_ words: [String], reading: String, owner: InputController, anchor: NSRect, level: Int) {
        self.owner = owner
        self.words = words
        let font = CandidateRow.wordFont
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.origin) } ?? NSScreen.main
        guard let frame = screen?.visibleFrame else { return }
        let longest = words.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = min(max(192, ceil(longest) + 64), min(520, frame.width))
        let rowHeight: CGFloat = 32
        let height = CGFloat(min(Composition.pageSize, words.count)) * rowHeight + 42
        separator.frame = NSRect(x: 14, y: 30, width: width - 28, height: 1)
        readingLabel.stringValue = reading
        readingLabel.frame = NSRect(x: 14, y: 8, width: width - 101, height: 16)
        position.frame = NSRect(x: width - 85, y: 8, width: 71, height: 16)
        let x = min(max(frame.minX, anchor.minX), frame.maxX - width)
        let below = anchor.minY - height - 4
        let y = below >= frame.minY ? below : min(anchor.maxY + 4, frame.maxY - height)
        window.setFrame(NSRect(x: x, y: max(frame.minY, y), width: width, height: height), display: false)
        window.level = .init(rawValue: max(NSWindow.Level.popUpMenu.rawValue, level + 1))
        while rows.count < min(Composition.pageSize, words.count) {
            let row = CandidateRow(title: "", target: self, action: #selector(choose(_:)))
            row.isBordered = false
            row.focusRingType = .none
            content.addSubview(row)
            rows.append(row)
        }
        for (index, row) in rows.enumerated() {
            row.tag = -1
            row.frame = NSRect(x: 6, y: height - 6 - CGFloat(index + 1) * rowHeight,
                               width: width - 12, height: rowHeight)
        }
        highlight(0)
        // A hidden launch can suppress the first panel even when the IME is handling keys.
        #if !EVALUATION
        NSApp.unhideWithoutActivation()
        window.orderFrontRegardless()
        #endif
    }

    func highlight(_ index: Int) {
        position.stringValue = "\(index + 1) / \(words.count)"
        let start = index - index % Composition.pageSize
        for (offset, row) in rows.enumerated() {
            let absolute = start + offset
            row.isHidden = absolute >= words.count
            if row.isHidden { continue }
            if row.tag != absolute {
                row.tag = absolute
                row.title = words[absolute]
                row.setAccessibilityLabel(row.title)
            }
            let active = row.tag == index
            row.state = active ? .on : .off
            row.setAccessibilitySelected(active)
        }
    }

    @objc private func choose(_ row: NSButton) {
        owner?.chooseCandidate(row.tag)
    }

    func hide(for controller: InputController) {
        guard owner === controller else { return }
        window.orderOut(nil)
        owner = nil
        words.removeAll()
        readingLabel.stringValue = ""
        for row in rows {
            row.title = ""
            row.setAccessibilityLabel(nil)
        }
    }
}
