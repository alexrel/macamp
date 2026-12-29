import Cocoa

/// One `window_lines` item: a plain line, or with `window.rows` an object with a second line, text at the right, a small
/// picture at the left and a bar under them, which can be dragged
struct PluginRow {
    enum Constants {
        static let barHeight: CGFloat = 6
        static let barGap: CGFloat = 3
        static let thumbWidth: CGFloat = 5
        static let pictureGap: CGFloat = 5
        /// One press of VoiceOver's increment on a bar
        static let step = 0.05
        /// A drag reports its place this often, and always where it ends
        static let slideInterval: TimeInterval = 0.1
        static let maxButtons = 8
        static let buttonGap: CGFloat = 4
        /// Above and below a row's buttons
        static let buttonMargin: CGFloat = 4
    }

    var text: String
    var detail: String?
    var right: String?
    /// At the right of the second line
    var detailRight: String?
    var picture: CGImage?
    /// The bar's lit part, 0...1; nil: no bar
    var level: Double?
    /// The bar is dragged and clicked (`window_slide`)
    var slider = false

    /// A row of equal buttons, nothing else in it (`window_control`)
    var buttons: [PluginControl] = []

    init(text: String) { self.text = String(text.prefix(PluginWindowManager.Constants.maxLineLength)) }

    /// A string or an object; nil when it breaks the contract
    init?(_ item: Any) {
        if let text = item as? String { self.init(text: text); return }
        guard let object = item as? [String: Any], let text = object["text"] as? String else { return nil }
        self.init(text: text)
        for key in ["detail", "right", "detailRight", "picture"] where object[key] != nil && !(object[key] is String) { return nil }
        let limited = { (key: String) in (object[key] as? String).map { String($0.prefix(PluginWindowManager.Constants.maxLineLength)) } }
        detail = limited("detail")
        right = limited("right")
        detailRight = limited("detailRight")
        if let image = object["picture"] as? String, !image.isEmpty {
            guard let picture = PluginSkin.picture(base64: image) else { return nil }
            self.picture = picture
        }
        if let raw = object["level"] {
            guard PluginManager.strictBool(raw) == nil, let level = (raw as? NSNumber)?.doubleValue, (0...1).contains(level) else { return nil }
            self.level = level
        }
        if object["slider"] != nil {
            guard let slider = PluginManager.strictBool(object["slider"]), level != nil || !slider else { return nil }
            self.slider = slider
        }
        if let raw = object["buttons"] {
            guard let items = raw as? [[String: Any]], items.count <= Constants.maxButtons else { return nil }
            buttons = items.compactMap { PluginControl($0.merging(["type": "button"]) { $1 }) }
            guard buttons.count == items.count else { return nil }
        }
    }

    func height(line: CGFloat) -> CGFloat {
        guard buttons.isEmpty else { return PluginControl.Constants.height + Constants.buttonMargin * 2 }
        let text = detail == nil && detailRight == nil && picture == nil ? line : line * 2
        return level == nil ? text : text + Constants.barHeight + Constants.barGap
    }

    /// What VoiceOver reads
    var spoken: String { [text, detail, detailRight, right].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ") }

    /// The bar in a row's rectangle, without `inset` at its sides
    static func bar(in rect: NSRect, inset: CGFloat) -> NSRect {
        NSRect(x: rect.minX + inset, y: rect.maxY - Constants.barGap - Constants.barHeight,
               width: max(1, rect.width - inset * 2), height: Constants.barHeight)
    }

    func button(_ index: Int, in rect: NSRect, inset: CGFloat) -> NSRect {
        let step = (rect.width - inset * 2 + Constants.buttonGap) / CGFloat(buttons.count)
        return NSRect(x: rect.minX + inset + step * CGFloat(index), y: rect.minY + Constants.buttonMargin,
                      width: max(1, step - Constants.buttonGap), height: PluginControl.Constants.height)
    }

    /// As GenexButton; `held`: the one under the mouse
    func drawButtons(in rect: NSRect, inset: CGFloat, held: Int?) {
        let theme = GenexTheme.current
        for (index, control) in buttons.enumerated() {
            let place = button(index, in: rect, inset: inset), down = control.value || held == index
            if let art = down ? theme.buttonPressed : theme.button {
                NSGraphicsContext.current?.cgContext.drawNinePatch(art, in: place, edge: 4, sourceScale: CGFloat(art.width) / 47)
            }
            let text = NSAttributedString(string: control.text, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: theme.ns(control.value ? .windowText : .buttonText)])
            let size = text.size(), shift: CGFloat = held == index ? 1 : 0
            text.draw(at: NSPoint(x: place.midX - size.width / 2 + shift, y: place.midY - size.height / 2 + shift))
        }
    }

    func draw(in rect: NSRect, inset: CGFloat, line: CGFloat, attributes: [NSAttributedString.Key: Any], color: NSColor, groove: NSColor) {
        var textRect = rect.insetBy(dx: inset, dy: 0)
        if let picture, let context = NSGraphicsContext.current {
            let side = line * 2 - 2
            let scale = side / CGFloat(max(picture.width, picture.height, 1))
            let size = NSSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
            let place = NSRect(x: textRect.minX + (side - size.width) / 2, y: rect.minY + 1 + (side - size.height) / 2, width: size.width, height: size.height)
            context.imageInterpolation = .high
            context.cgContext.saveGState() // the view is flipped, a picture's first row is its top
            context.cgContext.translateBy(x: 0, y: place.minY + place.maxY)
            context.cgContext.scaleBy(x: 1, y: -1)
            context.cgContext.draw(picture, in: place)
            context.cgContext.restoreGState()
            textRect.origin.x += side + Constants.pictureGap
            textRect.size.width -= side + Constants.pictureGap
        }
        func write(_ string: String, _ row: CGFloat, in area: NSRect) {
            let text = NSAttributedString(string: string, attributes: attributes)
            let height = text.size().height
            text.draw(in: NSRect(x: area.minX, y: rect.minY + line * row + (line - height) / 2, width: max(0, area.width), height: height))
        }
        /// The right text whole, the left one cut to the room it leaves
        func write(_ left: String, _ right: String?, _ row: CGFloat) {
            var area = textRect
            if let right, !right.isEmpty {
                let width = min(textRect.width, NSAttributedString(string: right, attributes: attributes).size().width.rounded(.up) + 1)
                write(right, row, in: NSRect(x: textRect.maxX - width, y: 0, width: width, height: 0))
                area.size.width -= width + Constants.pictureGap
            }
            write(left, row, in: area)
        }
        let hasDetail = detail != nil || detailRight != nil
        write(text, right, !hasDetail && picture != nil ? 0.5 : 0)
        if hasDetail { write(detail ?? "", detailRight, 1) }
        if let level {
            let bar = Self.bar(in: rect, inset: inset)
            groove.setFill()
            bar.fill()
            color.setFill()
            NSRect(x: bar.minX, y: bar.minY, width: bar.width * level, height: bar.height).fill()
            if slider {
                NSRect(x: bar.minX + (bar.width - Constants.thumbWidth) * level, y: bar.minY - 1,
                       width: Constants.thumbWidth, height: bar.height + 2).fill()
            }
        }
    }
}

/// A row for VoiceOver: read as a line, pressed as a click; a bar's row goes up and down
final class PluginRowElement: NSAccessibilityElement {
    private weak var view: NSView?
    private let rect: () -> NSRect, row: PluginRow, press: () -> Void, slide: (Double) -> Void

    init(view: NSView, row: PluginRow, selected: Bool, isButton: Bool = false, rect: @escaping () -> NSRect, press: @escaping () -> Void, slide: @escaping (Double) -> Void) {
        (self.view, self.row, self.rect, self.press, self.slide) = (view, row, rect, press, slide)
        super.init()
        setAccessibilityRole(isButton ? .button : row.slider ? .slider : .staticText)
        if isButton { setAccessibilityLabel(row.text) }
        setAccessibilityEnabled(true)
        setAccessibilitySelected(selected)
        setAccessibilityParent(view)
    }

    override func accessibilityLabel() -> String? { row.slider ? row.spoken : super.accessibilityLabel() }
    override func accessibilityValue() -> Any? { row.slider ? "\(Int(((row.level ?? 0) * 100).rounded()))%" : row.spoken }
    override func accessibilityFrame() -> NSRect { view?.screenRect(rect()) ?? .zero }

    override func accessibilityPerformPress() -> Bool {
        guard !row.slider else { return false }
        VoiceOver.perform(press)
        return true
    }
    override func accessibilityPerformIncrement() -> Bool { step(PluginRow.Constants.step) }
    override func accessibilityPerformDecrement() -> Bool { step(-PluginRow.Constants.step) }

    private func step(_ change: Double) -> Bool {
        guard row.slider, let level = row.level else { return false }
        VoiceOver.perform { [slide] in slide(min(1, max(0, level + change))) }
        return true
    }
}
