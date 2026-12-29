import Cocoa

/// Scrollable line list rendered in the skin's playlist palette (`PLEDIT.TXT`) for plug-in windows, with the
/// plug-in's control bars (`window.controls`) above and below it, or a picture (`window.picture`) in the list's place or above its lines.
final class PluginLinesView: NSView {
    var onClick: ((Int) -> Void)? {
        get { documentView.onClick }
        set { documentView.onClick = newValue }
    }

    /// A row's bar: its line, where it is now (0...1) and whether the mouse let go
    var onSlide: ((Int, Double, Bool) -> Void)? {
        get { documentView.onSlide }
        set { documentView.onSlide = newValue }
    }

    var onPictureClick: (() -> Void)? {
        get { pictureView.onClick }
        set { pictureView.onClick = newValue }
    }

    var rows: [PluginRow] { documentView.rows }
    var lines: [String] { documentView.rows.map(\.text) }
    var selectedLine: Int? { documentView.selectedIndex }

    var style: PluginWindowStyle {
        get { documentView.style }
        set {
            documentView.style = newValue
            documentView.resize(to: scrollView.contentSize.width)
            documentView.needsDisplay = true
        }
    }

    let controls = PluginControlsModel()
    private let scrollView = NSScrollView()
    private let documentView = PluginLinesDocumentView()
    private let pictureView = PluginPictureView()
    private lazy var topBar = ScaledHostingContent(PluginControlBar(model: controls, bar: .top), insideScaledFrame: true)
    private lazy var bottomBar = ScaledHostingContent(PluginControlBar(model: controls, bar: .bottom), insideScaledFrame: true)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        documentView.onButton = { [controls] in controls.fire($0) }
        scrollView.contentView = PluginLinesClipView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.verticalScroller = PluginLinesScroller()
        scrollView.hasVerticalScroller = true
        scrollView.documentView = documentView
        addSubview(scrollView)
        pictureView.isHidden = true
        addSubview(pictureView)
        addSubview(topBar)
        addSubview(bottomBar)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        // The bars take their height from the list, as the Library's search row and buttons do
        let top = CGFloat(controls.rows(.top)) * PluginControl.Constants.barHeight
        let bottom = CGFloat(controls.rows(.bottom)) * PluginControl.Constants.barHeight
        topBar.isHidden = top == 0
        bottomBar.isHidden = bottom == 0
        topBar.frame = NSRect(x: 0, y: bounds.height - top, width: bounds.width, height: top)
        bottomBar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: bottom)
        scrollView.frame = NSRect(x: 0, y: bottom, width: bounds.width, height: max(0, bounds.height - top - bottom))
        if documentView.header == nil { pictureView.frame = scrollView.frame }
        documentView.resize(to: scrollView.contentSize.width)
    }

    var picture: CGImage? { pictureView.picture }

    /// `label`: what VoiceOver reads; nil `picture`: the lines again. `aboveLines`: it scrolls with them;
    /// `after`: it stands under that many lines and takes the room the lines leave
    func setPicture(_ picture: CGImage?, label: String, aboveLines: Bool = false, after: Int? = nil) {
        let aboveLines = aboveLines || after != nil
        pictureView.picture = picture
        pictureView.setAccessibilityLabel(label)
        pictureView.isHidden = picture == nil
        scrollView.isHidden = picture != nil && !aboveLines
        documentView.header = picture != nil && aboveLines ? pictureView : nil
        documentView.linesBeforePicture = after
        if documentView.header == nil { addSubview(pictureView) }
        documentView.resize(to: scrollView.contentSize.width)
        documentView.needsDisplay = true
        needsLayout = true
    }

    func setControls(_ controls: [PluginControl]) {
        self.controls.set(controls)
        needsLayout = true
    }

    func setLines(_ lines: [String]) {
        documentView.setRows(lines.map { PluginRow(text: $0) }, keep: false)
    }

    /// `keep`: the list stays scrolled where it is, its highlighted line too
    func setRows(_ rows: [PluginRow], keep: Bool) {
        documentView.setRows(rows, keep: keep)
    }

    func selectLine(_ index: Int?) {
        documentView.select(index)
    }
}

/// The plug-in's picture, whole, on the list's background
private final class PluginPictureView: NSView {
    private static let inset: CGFloat = 4
    /// Above the lines: some of them are seen without scrolling
    private static let maxHeightAboveLines: CGFloat = 140
    /// Among the lines of a window too low for them
    static let minHeight: CGFloat = 60
    var picture: CGImage? { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func heightAboveLines(width: CGFloat) -> CGFloat {
        guard let picture, picture.width > 0 else { return 0 }
        return min(Self.maxHeightAboveLines, max(0, width - Self.inset * 2) * CGFloat(picture.height) / CGFloat(picture.width)) + Self.inset * 2
    }

    /// Where the picture is, whole and in the middle
    private var place: NSRect? {
        guard let picture, picture.width > 0, picture.height > 0 else { return nil }
        let room = bounds.insetBy(dx: Self.inset, dy: Self.inset)
        let scale = min(room.width / CGFloat(picture.width), room.height / CGFloat(picture.height))
        guard scale > 0 else { return nil }
        let size = NSSize(width: CGFloat(picture.width) * scale, height: CGFloat(picture.height) * scale)
        return NSRect(x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
    }

    override func draw(_ dirtyRect: NSRect) {
        (SkinManager.shared.currentSkin?.playlistStyle ?? PlaylistStyle()).normalBGColor.setFill()
        bounds.fill()
        guard let picture, let place, let context = NSGraphicsContext.current else { return }
        context.imageInterpolation = .high
        context.cgContext.draw(picture, in: place)
    }

    override func mouseDown(with event: NSEvent) {
        if place?.contains(convert(event.locationInWindow, from: nil)) == true { onClick?() }
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onClick else { return false }
        VoiceOver.perform(onClick)
        return true
    }
}

/// Draws the whole visible list again on every scroll, not just the strip scrolled in. In a scaled window (1.5×: 413 pt
/// for 275 px) the list's layer pixels don't match the screen's, so each strip's edge stayed a see-through streak.
private final class PluginLinesClipView: NSClipView {
    override func scroll(to newOrigin: NSPoint) {
        super.scroll(to: newOrigin)
        documentView?.setNeedsDisplay(documentVisibleRect.insetBy(dx: 0, dy: -1)) // a row past each edge: seams land unseen
        (superview as? NSScrollView)?.verticalScroller?.needsDisplay = true // its thumb follows this offset
    }
}

/// The playlist's scrollbar: PLEDIT.BMP groove and thumb (pressed while dragged), always there, the thumb only when the
/// lines don't fit. The playlist's up/down buttons don't fit in the GEN frame.
private final class PluginLinesScroller: NSScroller {
    private typealias Layout = AppConstants.Playlist.Layout
    private var isDragging = false { didSet { needsDisplay = true } }

    override class var isCompatibleWithOverlayScrollers: Bool { false }
    override class func scrollerWidth(for controlSize: NSControl.ControlSize, scrollerStyle: NSScroller.Style) -> CGFloat {
        Layout.scrollbarThumbWidth
    }
    override var isFlipped: Bool { true }
    // Whole, never a strip: NSScroller invalidates its own (unused) proportional knob, whose edge left a see-through seam
    override func setNeedsDisplay(_ invalidRect: NSRect) { super.setNeedsDisplay(bounds) }

    private var scrollView: NSScrollView? { superview as? NSScrollView }
    /// How far the list can scroll (0: it fits, no thumb)
    private var maxOffset: CGFloat {
        guard let scrollView, let document = scrollView.documentView else { return 0 }
        return max(0, document.frame.height - scrollView.contentView.bounds.height)
    }
    private var canScroll: Bool { maxOffset > 0 }
    private var travel: CGFloat { max(1, bounds.height - Layout.scrollbarThumbHeight) }
    /// From the list's own offset: `doubleValue` lags when the lines scroll before the window is laid out
    private var thumbY: CGFloat {
        guard let clip = scrollView?.contentView, canScroll else { return 0 }
        return min(1, max(0, clip.bounds.minY / maxOffset)) * travel
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let groove = SpriteCatalog.plScrollGroove.rect
        if let image = SkinManager.shared.image(for: SpriteCatalog.plScrollGroove) {
            ctx.drawTiledVertical(image: image, x: 0, from: 0, to: bounds.height, width: groove.width, height: groove.height)
        }
        let thumb = isDragging ? SpriteCatalog.plScrollHandleSelected : SpriteCatalog.plScrollHandle
        guard canScroll, let image = SkinManager.shared.image(for: thumb) else { return }
        ctx.drawSkinImage(image, in: NSRect(x: 0, y: thumbY.rounded(),
                                            width: Layout.scrollbarThumbWidth, height: Layout.scrollbarThumbHeight))
    }

    override func mouseDown(with event: NSEvent) {
        guard canScroll, let scrollView, let window else { return }
        let start = convert(event.locationInWindow, from: nil).y
        let thumbY = self.thumbY
        // The playlist's way: on the thumb the grab point stays, on the groove the thumb's centre jumps to the mouse
        let grab = (thumbY...thumbY + Layout.scrollbarThumbHeight).contains(start) ? start - thumbY : Layout.scrollbarThumbHeight / 2
        func follow(_ y: CGFloat) {
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: min(1, max(0, (y - grab) / travel)) * maxOffset))
            scrollView.reflectScrolledClipView(clip)
        }
        isDragging = true
        follow(start)
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), next.type == .leftMouseDragged {
            follow(convert(next.locationInWindow, from: nil).y)
        }
        isDragging = false
    }
}

private final class PluginLinesDocumentView: NSView {
    private enum Constants {
        static let horizontalInset: CGFloat = 6
        static let verticalInset: CGFloat = 4
        /// The playlist's row: Winamp pixel size + 3, drawn a point smaller on the Mac
        static let rowPadding: CGFloat = 3
        static let pointsBelowPixels: CGFloat = 1
        /// How much of the text's colour is in a bar's unlit part
        static let grooveBlend: CGFloat = 0.25
    }

    private var lineHeight: CGFloat { CGFloat(style.fontSize) + Constants.rowPadding }

    var onClick: ((Int) -> Void)?
    var style = PluginWindowStyle()
    var onSlide: ((Int, Double, Bool) -> Void)?
    var onButton: ((String) -> Void)?
    private var heldButton: (line: Int, index: Int)?
    private(set) var rows: [PluginRow] = []
    /// Each row's top, and the end of the last, without the picture and the inset
    private var tops: [CGFloat] = [0]
    /// The bar held by the mouse stays under it whatever the plug-in sends meanwhile
    private var held: (line: Int, level: Double)?
    private(set) var selectedIndex: Int?
    /// Lines above the picture, which then takes the room left; nil: it stands above them all at its own height
    var linesBeforePicture: Int?
    /// The picture above or among the lines
    var header: PluginPictureView? {
        didSet {
            guard header !== oldValue else { return }
            oldValue?.removeFromSuperview()
            header.map(addSubview)
        }
    }
    private var pictureLine: Int { min(linesBeforePicture ?? 0, rows.count) }

    override var isFlipped: Bool { true }

    func setRows(_ newRows: [PluginRow], keep: Bool) {
        rows = newRows
        if !keep || selectedIndex.map(rows.indices.contains) == false { selectedIndex = nil }
        resize(to: frame.width)
        if !keep { enclosingScrollView?.contentView.scroll(to: .zero) }
        needsDisplay = true
    }

    func resize(to width: CGFloat) {
        tops = rows.reduce(into: [0]) { $0.append($0[$0.count - 1] + $1.height(line: lineHeight)) }
        let viewport = enclosingScrollView?.contentSize.height ?? 0
        let lines = Constants.verticalInset * 2 + max(lineHeight, tops[rows.count])
        if let header {
            header.frame = NSRect(x: 0, y: pictureLine == 0 ? 0 : Constants.verticalInset + tops[pictureLine], width: width,
                                  height: linesBeforePicture == nil ? header.heightAboveLines(width: width) : max(PluginPictureView.minHeight, viewport - lines))
            header.needsDisplay = true
            needsDisplay = true // the lines under it move with its height
        }
        frame.size = NSSize(width: max(0, width), height: max(viewport, (header?.frame.height ?? 0) + lines))
    }

    func select(_ index: Int?) {
        guard selectedIndex != index else { return }
        selectedIndex = index
        needsDisplay = true
        if let index {
            let row = lineRect(index)
            let viewport = enclosingScrollView?.contentView.bounds.height ?? 0
            scrollToVisible(row.insetBy(dx: 0, dy: -(viewport - row.height) / 2))
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // The playlist's look: PLEDIT.TXT colours and font, selected line as the playlist's current track
        let skinStyle = SkinManager.shared.currentSkin?.playlistStyle ?? PlaylistStyle()
        skinStyle.normalBGColor.setFill()
        dirtyRect.fill()
        let size = CGFloat(style.fontSize) - Constants.pointsBelowPixels
        let font = style.fontName.flatMap { NSFont(name: $0, size: size) }
            ?? NSFont(name: skinStyle.fontName, size: size)
            ?? NSFont.systemFont(ofSize: size)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.alignment.textAlignment
        paragraph.lineBreakMode = .byTruncatingTail
        for index in rows.indices where lineRect(index).intersects(dirtyRect) {
            let selected = index == selectedIndex
            let rect = lineRect(index)
            if selected {
                skinStyle.selectedBGColor.setFill()
                rect.fill()
            }
            guard rows[index].buttons.isEmpty else {
                rows[index].drawButtons(in: rect, inset: Constants.horizontalInset, held: heldButton?.line == index ? heldButton?.index : nil)
                continue
            }
            let color = selected ? skinStyle.currentColor : skinStyle.normalColor
            var row = rows[index]
            if let held, held.line == index { row.level = held.level }
            row.draw(in: rect, inset: Constants.horizontalInset, line: lineHeight,
                     attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph], color: color,
                     groove: (selected ? skinStyle.selectedBGColor : skinStyle.normalBGColor)
                         .blended(withFraction: Constants.grooveBlend, of: color) ?? skinStyle.selectedBGColor)
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = rows.indices.first(where: { lineRect($0).contains(NSPoint(x: bounds.midX, y: point.y)) }) else { return }
        if !rows[index].buttons.isEmpty { press(index, at: point) } else if rows[index].slider { slide(index, from: point) } else { onClick?(index) }
    }

    /// A button acts when the mouse lets go over it
    private func press(_ line: Int, at point: NSPoint) {
        let row = rows[line], rect = lineRect(line)
        guard let index = row.buttons.indices.first(where: { row.button($0, in: rect, inset: Constants.horizontalInset).contains(point) }) else { return }
        let place = row.button(index, in: rect, inset: Constants.horizontalInset)
        var inside = true
        heldButton = (line, index)
        needsDisplay = true
        while let window, let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            inside = place.contains(convert(next.locationInWindow, from: nil))
            heldButton = inside ? (line, index) : nil
            needsDisplay = true
            if next.type == .leftMouseUp { break }
        }
        heldButton = nil
        if inside { onButton?(row.buttons[index].id) }
    }

    private func slide(_ index: Int, from point: NSPoint) {
        let bar = PluginRow.bar(in: lineRect(index), inset: Constants.horizontalInset)
        let level = { (x: CGFloat) in Double(min(1, max(0, (x - bar.minX) / bar.width))) }
        var reported = Date.distantPast
        held = (index, level(point.x))
        needsDisplay = true
        onSlide?(index, level(point.x), false)
        while let window, let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let place = level(convert(next.locationInWindow, from: nil).x)
            held = (index, place)
            needsDisplay = true
            guard next.type == .leftMouseDragged else { break }
            guard Date().timeIntervalSince(reported) >= PluginRow.Constants.slideInterval else { continue }
            reported = Date()
            onSlide?(index, place, false)
        }
        guard let place = held?.level else { return }
        held = nil
        if rows.indices.contains(index), rows[index].level != nil { rows[index].level = place } // until the plug-in answers
        onSlide?(index, place, true)
    }

    override func accessibilityChildren() -> [Any]? {
        (super.accessibilityChildren() ?? []) + rows.indices.flatMap { index -> [PluginRowElement] in
            let row = rows[index]
            guard row.buttons.isEmpty else {
                return row.buttons.enumerated().map { place, button in
                    PluginRowElement(view: self, row: PluginRow(text: button.text), selected: button.value, isButton: true,
                                     rect: { [weak self] in self.map { $0.rows.indices.contains(index) ? row.button(place, in: $0.lineRect(index), inset: Constants.horizontalInset) : .zero } ?? .zero },
                                     press: { [weak self] in self?.onButton?(button.id) }, slide: { _ in })
                }
            }
            return [PluginRowElement(view: self, row: rows[index], selected: index == selectedIndex,
                             rect: { [weak self] in self.map { $0.rows.indices.contains(index) ? $0.lineRect(index) : .zero } ?? .zero },
                             press: { [weak self] in self?.onClick?(index) }, slide: { [weak self] in self?.onSlide?(index, $0, true) })]
        }
    }

    private func lineRect(_ index: Int) -> NSRect {
        NSRect(x: 0, y: Constants.verticalInset + tops[index] + (index >= pictureLine ? header?.frame.height ?? 0 : 0), width: bounds.width, height: tops[index + 1] - tops[index])
    }
}
