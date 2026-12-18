import Cocoa

/// A plug-in's skinned window (`window.skin`, `PluginSkin`): the background and its controls at the plug-in's current
/// settings. Sliders drag (the wheel steps them), toggles and choices act on release inside, close hides the window,
/// and anywhere else moves it with the player's docking.
final class PluginSkinView: WinampControlView {
    private enum Constants {
        /// Wheel notches from one end of a slider to the other
        static let wheelStepsPerRange = 20
        /// A trackpad's precise deltas are points, a mouse's are notches
        static let preciseDeltaPerNotch: CGFloat = 10
    }

    /// Its controls move and hide as the plug-in says (`skin_set`)
    private(set) var skin: PluginSkin
    private let settings: [PluginManager.GeneralSetting]
    private let values: () -> [String: PluginSettingValue]
    var onChange: ((_ key: String, _ value: PluginSettingValue) -> Void)?
    var onClose: (() -> Void)?

    /// What the plug-in put in its `text` controls (`skin_text`), by id
    private var texts: [String: String] = [:]
    /// The control the mouse holds (drawn pressed)
    private var pressed: Int? { didSet { if oldValue != pressed { needsDisplay = true } } }
    private var wheelRemainder: CGFloat = 0
    private lazy var accessibilityElements: [PluginSkinAccessibilityElement] = skin.controls.indices.map {
        PluginSkinAccessibilityElement(view: self, index: $0)
    }

    init(skin: PluginSkin, settings: [PluginManager.GeneralSetting], values: @escaping () -> [String: PluginSettingValue]) {
        self.skin = skin
        self.settings = settings
        self.values = values
        super.init(frame: CGRect(origin: .zero, size: skin.size))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(skin.title)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setText(_ text: String, id: String) {
        texts[id] = text
        needsDisplay = true
        if let index = skin.controls.firstIndex(where: { $0.text?.id == id }) {
            NSAccessibility.post(element: accessibilityElements[index], notification: .valueChanged)
        }
    }

    fileprivate func text(_ control: PluginSkin.Control) -> String {
        guard let style = control.text else { return "" }
        return texts[style.id] ?? style.initial
    }

    /// `skin_set`, checked by the host: a control moved (its size stays), shown or hidden, turned on or off
    func set(_ index: Int, origin: CGPoint?, visible: Bool?, enabled: Bool?) {
        if let origin { skin.controls[index].rect.origin = origin }
        if let visible { skin.controls[index].visible = visible }
        if let enabled { skin.controls[index].enabled = enabled }
        accessibilityElements[index].setAccessibilityFrameInParentSpace(skin.controls[index].rect)
        needsDisplay = true
    }

    func settingsChanged() {
        needsDisplay = true
        accessibilityElements.forEach { NSAccessibility.post(element: $0, notification: .valueChanged) }
    }

    // MARK: Values

    fileprivate func setting(_ control: PluginSkin.Control) -> PluginManager.GeneralSetting? {
        settings.first { $0.key == control.setting }
    }

    fileprivate func fraction(_ control: PluginSkin.Control) -> Double {
        guard let range = setting(control)?.range, range.upperBound > range.lowerBound,
              case .int(let value)? = control.setting.flatMap({ values()[$0] }) else { return 0 }
        return Double(value - range.lowerBound) / Double(range.upperBound - range.lowerBound)
    }

    fileprivate func isOn(_ control: PluginSkin.Control) -> Bool {
        switch control.setting.flatMap({ values()[$0] }) {
        case .bool(let value)?: value
        case .string(let value)?: value == control.value
        default: false
        }
    }

    fileprivate func setSlider(_ control: PluginSkin.Control, fraction: Double) {
        guard let key = control.setting, let range = setting(control)?.range else { return }
        let value = range.lowerBound + Int((min(1, max(0, fraction)) * Double(range.upperBound - range.lowerBound)).rounded())
        guard values()[key] != .int(value) else { return }
        onChange?(key, .int(value))
        needsDisplay = true
    }

    /// One slider step (a wheel notch, VoiceOver's increment) up or down
    fileprivate func step(_ control: PluginSkin.Control, by steps: Int) {
        guard control.enabled, let range = setting(control)?.range, range.upperBound > range.lowerBound else { return }
        let size = range.upperBound - range.lowerBound
        let unit = Double(max(1, size / Constants.wheelStepsPerRange)) / Double(size)
        setSlider(control, fraction: fraction(control) + Double(steps) * unit)
    }

    fileprivate func activate(_ index: Int) {
        let control = skin.controls[index]
        guard control.enabled else { return }
        switch control.kind {
        case .toggle: if let key = control.setting { onChange?(key, .bool(!isOn(control))) }
        case .choice: if let key = control.setting, let value = control.value { onChange?(key, .string(value)) }
        case .close: onClose?()
        case .slider, .text: return
        }
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        if let background = skin.sprite(skin.background) { ctx.drawSkinImage(background, in: bounds) }
        if let title = skin.titleInactive, !drawsActiveTitleBar { draw(title, in: CGRect(origin: .zero, size: title.size), ctx) }
        for (index, control) in skin.controls.enumerated() where control.visible && control.rect.intersects(dirtyRect) {
            let held = pressed == index
            switch control.kind {
            case .slider:
                let thumb = control.thumbRect(fraction: fraction(control))
                if let track = control.track { draw(track, in: control.rect, ctx) }
                if let fill = control.fill { drawFill(fill, of: control, thumb: thumb, in: ctx) }
                if let sprite = (held ? control.pressed : nil) ?? control.sprite { draw(sprite, in: thumb, ctx) }
            case .toggle where !control.enabled, .choice where !control.enabled:
                if let sprite = control.disabled { draw(sprite, in: control.rect, ctx) }
            case .toggle, .choice:
                if let sprite = (held ? control.pressed : nil) ?? (isOn(control) ? control.sprite : nil) { draw(sprite, in: control.rect, ctx) }
            case .close:
                if held, let sprite = control.pressed { draw(sprite, in: control.rect, ctx) }
            case .text:
                if let style = control.text { drawText(text(control), style: style, in: control.rect) }
            }
        }
    }

    /// One line, vertically centred, cut short with an ellipsis when it doesn't fit
    private func drawText(_ string: String, style: PluginSkin.TextStyle, in rect: CGRect) {
        guard !string.isEmpty else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment.textAlignment
        paragraph.lineBreakMode = .byTruncatingTail
        let font = NSFont.systemFont(ofSize: style.size, weight: style.bold ? .bold : .regular)
        let text = NSAttributedString(string: string, attributes: [.font: font, .paragraphStyle: paragraph,
                                                                   .foregroundColor: NSColor(cgColor: style.color) ?? .white])
        let height = ceil(text.size().height)
        text.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    /// The lit track from the low end up to the thumb's middle
    private func drawFill(_ fill: CGRect, of control: PluginSkin.Control, thumb: CGRect, in ctx: CGContext) {
        let rect = control.rect
        if control.isVertical {
            let top = thumb.midY.rounded()
            guard top < rect.maxY else { return }
            draw(CGRect(x: fill.minX, y: fill.minY + top - rect.minY, width: fill.width, height: rect.maxY - top),
                 in: CGRect(x: rect.minX, y: top, width: rect.width, height: rect.maxY - top), ctx)
        } else {
            let right = thumb.midX.rounded()
            guard right > rect.minX else { return }
            draw(CGRect(x: fill.minX, y: fill.minY, width: right - rect.minX, height: fill.height),
                 in: CGRect(x: rect.minX, y: rect.minY, width: right - rect.minX, height: rect.height), ctx)
        }
    }

    private func draw(_ sprite: CGRect, in rect: CGRect, _ ctx: CGContext) {
        if let image = skin.sprite(sprite) { ctx.drawSkinImage(image, in: rect) }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard let win = window else { return }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = skin.control(at: point) else {
            if let dockable = win as? WinampWindow {
                dockable.startWindowDrag(with: event)
                trackWindowDrag(with: event, in: dockable)
            } else {
                win.performDrag(with: event)
            }
            return
        }
        let control = skin.controls[index]
        guard control.enabled else { return }
        pressed = index
        defer { pressed = nil }
        if control.kind == .slider {
            let current = fraction(control)
            let grab = control.grab(at: point, fraction: current)
            // On the thumb a click alone changes nothing (its place is rounded to whole points); on the track it jumps
            if !control.thumbRect(fraction: current).contains(point) { setSlider(control, fraction: control.fraction(at: point, grab: grab)) }
            while let next = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
                setSlider(control, fraction: control.fraction(at: convert(next.locationInWindow, from: nil), grab: grab))
            }
            return
        }
        var inside = true
        while let next = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            inside = control.rect.contains(convert(next.locationInWindow, from: nil))
            pressed = inside ? index : nil
            if next.type == .leftMouseUp { break }
        }
        if inside { activate(index) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let index = skin.control(at: convert(event.locationInWindow, from: nil)), skin.controls[index].kind == .slider else {
            return super.scrollWheel(with: event)
        }
        wheelRemainder += event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / Constants.preciseDeltaPerNotch : event.scrollingDeltaY
        let steps = Int(wheelRemainder)
        guard steps != 0 else { return }
        wheelRemainder -= CGFloat(steps)
        step(skin.controls[index], by: steps)
    }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? { accessibilityElements.filter { $0.isShown } }
}

/// A skinned control as VoiceOver sees it: slider (value, increment / decrement), check box or button
private final class PluginSkinAccessibilityElement: NSAccessibilityElement {
    private weak var view: PluginSkinView?
    private let index: Int

    init(view: PluginSkinView, index: Int) {
        self.view = view
        self.index = index
        super.init()
        let control = view.skin.controls[index]
        setAccessibilityParent(view)
        setAccessibilityFrameInParentSpace(control.rect)
        let title = view.setting(control)?.title ?? control.setting ?? ""
        switch control.kind {
        case .slider: setAccessibilityRole(.slider); setAccessibilityLabel(title)
        case .toggle: setAccessibilityRole(.checkBox); setAccessibilityLabel(title)
        case .choice: setAccessibilityRole(.radioButton); setAccessibilityLabel("\(title): \(control.value ?? "")")
        case .close: setAccessibilityRole(.button); setAccessibilityLabel("Close")
        case .text: setAccessibilityRole(.staticText)
        }
    }

    private var control: PluginSkin.Control? { view?.skin.controls[index] }

    override func accessibilityValue() -> Any? {
        guard let view, let control else { return nil }
        switch control.kind {
        case .slider: return Int((view.fraction(control) * 100).rounded())
        case .toggle, .choice: return view.isOn(control) ? 1 : 0
        case .text: return view.text(control)
        case .close: return nil
        }
    }

    var isShown: Bool { control?.visible ?? false }
    override func isAccessibilityEnabled() -> Bool { control?.enabled ?? false }
    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }

    override func accessibilityPerformPress() -> Bool {
        guard let view, let control, control.kind != .slider else { return false }
        view.activate(index)
        return true
    }

    private func step(_ steps: Int) -> Bool {
        guard let view, let control, control.kind == .slider else { return false }
        view.step(control, by: steps)
        return true
    }
}
