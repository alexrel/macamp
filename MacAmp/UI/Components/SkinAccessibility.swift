import AppKit

/// What VoiceOver reads and presses in the skinned windows: the controls are pictures, so each gets a role, a name and a value.
extension NSView {
    func nameForVoiceOver(_ label: String, role: NSAccessibility.Role) {
        setAccessibilityElement(true)
        setAccessibilityRole(role)
        setAccessibilityLabel(label)
    }

    func screenRect(_ rect: NSRect) -> NSRect {
        window?.convertToScreen(convert(rect, to: nil)) ?? .zero
    }
}

/// A button or a line that a window frame draws itself, without a view of its own
final class DrawnControlElement: NSAccessibilityElement {
    private weak var view: NSView?
    private let rect: () -> NSRect, label: () -> String, press: (() -> Void)?

    init(view: NSView, role: NSAccessibility.Role, rect: @escaping () -> NSRect, label: @escaping () -> String, press: (() -> Void)? = nil) {
        (self.view, self.rect, self.label, self.press) = (view, rect, label, press)
        super.init()
        setAccessibilityRole(role)
        setAccessibilityEnabled(true)
        setAccessibilityParent(view)
    }

    override func accessibilityLabel() -> String? { accessibilityRole() == .staticText ? nil : label() }
    override func accessibilityValue() -> Any? { accessibilityRole() == .staticText ? label() : nil }
    override func accessibilityFrame() -> NSRect { view?.screenRect(rect()) ?? .zero }

    override func accessibilityPerformPress() -> Bool {
        guard let press else { return false }
        VoiceOver.perform(press)
        return true
    }
}

extension GenWindowFrameView {
    @objc func drawnControls() -> [DrawnControlElement] {
        [DrawnControlElement(view: self, role: .button, rect: { [weak self] in self?.closeRect ?? .zero }, label: { "Close" },
                             press: { [weak self] in self?.onClose?() })]
    }

    public override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + (isFrameHidden ? [] : spokenControls)
    }
}

enum VoiceOver {
    /// After the current event: a press may open a menu or a dialog, which would keep VoiceOver waiting for its answer.
    /// Not the main queue: that stands still while such a menu or dialog is open.
    static func perform(_ action: @escaping () -> Void) {
        RunLoop.main.perform(action)
    }

    /// Says `text` when the change has no element of its own to be read from (a row reached with the arrow keys)
    static func announce(_ text: String) {
        guard NSWorkspace.shared.isVoiceOverEnabled, let window = NSApp.keyWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension SkinButton {
    public override func accessibilityPerformPress() -> Bool {
        guard let press = plainAction ?? action else { return false }
        VoiceOver.perform(press)
        return true
    }
}

extension ClutterButton {
    public override func accessibilityValue() -> Any? {
        accessibilityRole() == .checkBox ? (isSelected ? 1 : 0) : nil
    }

    public override func accessibilityPerformPress() -> Bool {
        guard let action else { return false }
        VoiceOver.perform(action)
        return true
    }
}

extension SkinToggle {
    public override func accessibilityValue() -> Any? { isOn ? 1 : 0 }

    public override func accessibilityPerformPress() -> Bool {
        isOn.toggle()
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}

extension SkinSlider {
    /// Steps from one end to the other (5% of the volume)
    private static let voiceOverSteps = 20.0

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func balance(_ value: Double) -> String {
        let percent = Int((abs(value) * 100).rounded())
        return percent == 0 ? "Center" : "\(percent)% \(value < 0 ? "left" : "right")"
    }

    static func decibels(_ value: Double) -> String { String(format: "%+.1f dB", value) }

    func nameForVoiceOver(_ label: String, value: @escaping (Double) -> String) {
        nameForVoiceOver(label, role: .slider)
        spokenValue = value
    }

    public override func isAccessibilityEnabled() -> Bool { !isThumbHidden }
    public override func accessibilityMinValue() -> Any? { minValue }
    public override func accessibilityMaxValue() -> Any? { maxValue }
    public override func accessibilityValue() -> Any? { value }
    public override func accessibilityValueDescription() -> String? { spokenValue(value) }
    public override func accessibilityPerformIncrement() -> Bool { step(1) }
    public override func accessibilityPerformDecrement() -> Bool { step(-1) }

    private func step(_ direction: Double) -> Bool {
        guard !isThumbHidden else { return false }
        value += direction * (maxValue - minValue) / Self.voiceOverSteps
        onValueChanged?(value)
        onTrackingEnded?(value)
        NSAccessibility.post(element: self, notification: .valueChanged)
        return true
    }
}

extension TimeDisplayView {
    public override func accessibilityValue() -> Any? {
        guard status != .stopped else { return "Stopped" }
        let seconds = displayedSeconds(for: currentTime)
        let remaining = mode == .remaining && totalDuration > 0
        let time = String(format: "%d:%02d %@", abs(seconds) / 60, abs(seconds) % 60, remaining ? "remaining" : "elapsed")
        return status == .paused ? "Paused, \(time)" : time
    }

    public override func accessibilityPerformPress() -> Bool {
        onToggleMode?()
        return true
    }
}

extension MarqueeView {
    public override func accessibilityValue() -> Any? { text }
}

extension MainWindowView {
    func nameControlsForVoiceOver() {
        let buttons: [(NSView, String)] = [
            (prevButton, "Previous"), (playButton, "Play"), (pauseButton, "Pause"), (stopButton, "Stop"), (nextButton, "Next"),
            (ejectButton, "Open files"), (optionsButton, "Main menu"), (minimizeButton, "Minimize"),
            (shadeButton, "Windowshade mode"), (closeButton, "Close"), (clutterOptionsButton, "Options menu"),
            (clutterFileInfoButton, "File info"), (clutterVisualizerButton, "Visualization mode"),
        ]
        for (view, label) in buttons { view.nameForVoiceOver(label, role: .button) }
        let switches: [(NSView, String)] = [
            (shuffleToggle, "Shuffle"), (repeatToggle, "Repeat"), (eqToggle, "Equalizer window"), (plToggle, "Playlist window"),
            (alwaysOnTopButton, "Always on top"), (doubleSizeButton, "Double size"),
        ]
        for (view, label) in switches { view.nameForVoiceOver(label, role: .checkBox) }
        seekSlider.nameForVoiceOver("Position", value: SkinSlider.percent)
        volumeSlider.nameForVoiceOver("Volume", value: SkinSlider.percent)
        balanceSlider.nameForVoiceOver("Balance", value: SkinSlider.balance)
        timeDisplay.nameForVoiceOver("Time", role: .staticText)
        marquee.nameForVoiceOver("Song title", role: .staticText)
    }
}

extension EqualizerWindowView {
    func nameControlsForVoiceOver(bands: [String]) {
        closeButton.nameForVoiceOver("Close", role: .button)
        shadeButton.nameForVoiceOver("Windowshade mode", role: .button)
        presetsButton.nameForVoiceOver("Presets", role: .button)
        onToggle.nameForVoiceOver("Equalizer on", role: .checkBox)
        autoToggle.nameForVoiceOver("Auto-load presets", role: .checkBox)
        preampSlider.nameForVoiceOver("Preamp", value: SkinSlider.decibels)
        for (slider, band) in zip(bandSliders, bands) { slider.nameForVoiceOver(band, value: SkinSlider.decibels) }
        eqShadeVolumeSlider.nameForVoiceOver("Volume", value: SkinSlider.percent)
        eqShadeBalanceSlider.nameForVoiceOver("Balance", value: SkinSlider.balance)
    }
}
