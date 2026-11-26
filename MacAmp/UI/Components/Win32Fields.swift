import SwiftUI
import AppKit

// MARK: - Win32 Number Field
public struct Win32NumberField: View {
    @Binding public var value: Int
    public var width: CGFloat = 32
    
    public init(value: Binding<Int>, width: CGFloat = 32) {
        self._value = value
        self.width = width
    }
    
    public var body: some View {
        // The shared Win32TextField, centered and digits-only
        Win32TextField(text: Binding(
            get: { String(value) },
            set: { newText in
                let digits = newText.filter(\.isNumber)
                value = Int(digits) ?? 0
            }
        ), height: 18, alignment: .center, monospaced: true)
            .frame(width: width)
    }
}

// MARK: - Win32 Text Field
/// Single-line edit box backed by a stock NSTextField, so the text doesn't jump when the field
/// gains focus (a SwiftUI plain TextField positions its field editor differently from the static text).
///
/// This is the only text input in MacAmp: dialogs, Track Info, Jump to File and number fields all use it.
public struct Win32TextField: View {
    public enum Focus { case none, cursor, selectAll }

    public let placeholder: String
    @Binding public var text: String
    public var height: CGFloat = 20
    public var alignment: NSTextAlignment = .natural
    public var monospaced: Bool = false
    /// Take keyboard focus when the window appears (search boxes, prompts)
    public var autoFocus: Focus = .none
    /// Password box: dots instead of the text
    public var secure = false

    @Environment(\.isEnabled) private var isEnabled

    /// Gap between the sunken border and the text
    public static let textInset: CGFloat = 4

    public init(_ placeholder: String = "", text: Binding<String>, height: CGFloat = 20,
                alignment: NSTextAlignment = .natural, monospaced: Bool = false, autoFocus: Focus = .none, secure: Bool = false) {
        self.secure = secure
        self.placeholder = placeholder
        self._text = text
        self.height = height
        self.alignment = alignment
        self.monospaced = monospaced
        self.autoFocus = autoFocus
    }

    public var body: some View {
        // The field is one line tall; the sunken box around it centers it vertically
        Win32NSTextField(placeholder: placeholder, text: $text, isEnabled: isEnabled,
                         alignment: alignment, monospaced: monospaced, autoFocus: autoFocus, secure: secure)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Win32TextField.textInset)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(isEnabled ? Color.white : Win32Colors.dialogBg) // disabled edit boxes are gray in Win32
            .win32Sunken()
    }
}

struct Win32NSTextField: NSViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let isEnabled: Bool
    var alignment: NSTextAlignment = .natural
    var monospaced: Bool = false
    var autoFocus: Win32TextField.Focus = .none
    var secure = false

    func makeNSView(context: Context) -> NSTextField {
        // Stock cell on purpose: measured after real clicks and Tab focus, it keeps the text in place
        // (custom drawing/editor rects made it jump)
        let field = secure ? NSSecureTextField() : NSTextField()
        field.isEditable = true
        field.isSelectable = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.lineBreakMode = .byClipping
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = monospaced ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 11)
        field.alignment = alignment
        field.placeholderString = placeholder
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        if autoFocus != .none {
            let selectAll = autoFocus == .selectAll
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                if !selectAll, let editor = field.currentEditor() {
                    editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
                }
            }
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        // While the field is being edited only a change made elsewhere (a genre picked from the list) replaces its text
        if field.stringValue != text, field.currentEditor() == nil || text != context.coordinator.typed {
            field.stringValue = text
        }
        context.coordinator.typed = text
        field.isEnabled = isEnabled
        field.textColor = isEnabled ? .black : NSColor(white: 128 / 255, alpha: 1)
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        /// What the binding held after the last keystroke
        var typed: String
        init(text: Binding<String>) { self.text = text; typed = text.wrappedValue }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
            // Keep length limits applied by the binding (e.g. ID3v1's 30 chars) visible while typing
            if field.stringValue != text.wrappedValue {
                field.stringValue = text.wrappedValue
            }
            typed = text.wrappedValue
        }
    }
}

// MARK: - Win32 Drop-down List (ComboBox, CBS_DROPDOWNLIST)
/// White sunken box with the current value and a raised ▼ button; opens a plain menu.
public struct Win32ComboBox<Value: Hashable>: View {
    @Binding public var selection: Value
    public let options: [(value: Value, title: String)]
    public var width: CGFloat?
    /// Text shown in the closed box instead of the selected option ("" = just the ▼ button, no box: it goes inside
    /// the caller's edit box, which makes that an editable combo box)
    public var label: String?
    
    @Environment(\.isEnabled) private var isEnabled
    
    public init(selection: Binding<Value>, options: [(value: Value, title: String)], width: CGFloat? = nil, label: String? = nil) {
        self._selection = selection
        self.options = options
        self.width = width
        self.label = label
    }
    
    private var currentTitle: String {
        label ?? options.first(where: { $0.value == selection })?.title ?? ""
    }
    
    public var body: some View {
        Button(action: showMenu) {
            HStack(spacing: 0) {
                if label != "" {
                    Text(currentTitle)
                        .font(.system(size: 11))
                        .foregroundColor(isEnabled ? Win32Colors.text : Win32Colors.textDisabled)
                        .lineLimit(1)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("▼")
                    .font(.system(size: 7))
                    .foregroundColor(isEnabled ? Win32Colors.text : Win32Colors.textDisabled)
                    .frame(width: 16, height: 16)
                    .background(Win32Colors.dialogBg)
                    .win32Raised()
                    .padding(.trailing, 2)
            }
            .frame(width: width, height: 20)
            .background(label == "" ? Color.clear : isEnabled ? Color.white : Win32Colors.dialogBg)
            .modifier(Win32SunkenBorder(isHidden: label == ""))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
    }
    
    private func showMenu() {
        let menu = buildMenu()
        menu.popUp(positioning: menu.items.first { $0.state == .on }, at: NSEvent.mouseLocation, in: nil)
    }
    
    /// The drop-down list: every option by its title, the current one checked.
    func buildMenu() -> NSMenu {
        let menu = NSMenu()
        for option in options {
            let item = Win32ClosureMenuItem(title: option.title) { selection = option.value }
            item.state = option.value == selection ? .on : .off
            menu.addItem(item)
        }
        return menu
    }
}

/// NSMenuItem that runs a closure (used by Win32 drop-down lists).
final class Win32ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    
    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        self.target = self
    }
    
    required init(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    @objc private func run() { handler() }
}
