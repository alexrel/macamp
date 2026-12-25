import AppKit

// MARK: - Container: the table plus GENEX scrollbars (skinnedscrollwnd.cpp)

final class SkinnedListContainer: NSView {
    static var font: NSFont {
        .systemFont(ofSize: AppConstants.Library.matchedFontSize ?? AppConstants.Library.defaultFontSize)
    }

    let scrollView = NSScrollView()
    let table = SkinnedTableView()
    let vbar = SkinnedScrollBar(vertical: true)
    let hbar = SkinnedScrollBar(vertical: false)
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        table.headerView = SkinnedHeaderView(frame: .zero)
        applyFontSize()
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.focusRingType = .none
        table.gridStyleMask = []
        table.style = .plain
        table.selectionHighlightStyle = .regular
        table.usesAutomaticRowHeights = false
        table.postsFrameChangedNotifications = true
        scrollView.documentView = table
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentView.postsBoundsChangedNotifications = true
        addSubview(scrollView)
        addSubview(vbar)
        addSubview(hbar)
        for (name, object) in [(NSView.boundsDidChangeNotification, scrollView.contentView as NSView), (NSView.frameDidChangeNotification, table)] {
            NotificationCenter.default.addObserver(self, selector: #selector(contentMoved), name: name, object: object)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(applyFontSize), name: AppConstants.Library.fontSizeDidChange, object: nil)
        vbar.onStep = { [weak self] lines, pages in
            guard let self else { return }
            let line = table.rowHeight
            scroll(dx: 0, dy: CGFloat(lines) * line + CGFloat(pages) * max(0, clipRect.height - line))
        }
        hbar.onStep = { [weak self] lines, pages in self?.scroll(dx: CGFloat(lines) * 16 + CGFloat(pages) * ((self?.clipRect.width ?? 0) - 16), dy: 0) }
        vbar.onTrack = { [weak self] f in self?.scrollTo(x: nil, y: f) }
        hbar.onTrack = { [weak self] f in self?.scrollTo(x: f, y: nil) }
        applyTheme()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func applyFontSize() {
        let topRow = clipRect.minY / max(1, table.rowHeight)
        let font = Self.font
        table.rowHeight = PersistenceManager.shared.state.libraryUsesPlaylistFontSize
            ? max(AppConstants.Playlist.trackRowHeight, ceil(font.ascender - font.descender))
            : AppConstants.Library.rowHeight
        table.headerView?.frame.size.height = table.rowHeight + AppConstants.Library.headerBorder
        table.headerView?.needsDisplay = true
        table.enumerateAvailableRowViews { row, _ in
            for case let cell as SkinnedCell in row.subviews { cell.label.font = font }
        }
        scrollView.tile()
        needsLayout = true
        setOrigin(NSPoint(x: clipRect.minX, y: topRow * table.rowHeight))
    }

    func applyTheme() {
        let background = GenexTheme.current.ns(.itemBackground)
        table.backgroundColor = background
        scrollView.backgroundColor = background
        table.reloadData()
        for view in [self, table, table.headerView, vbar, hbar] as [NSView?] { view?.needsDisplay = true }
    }

    // AppKit includes the pinned header in the clip view, with a negative origin at the first row.
    private var clipRect: NSRect {
        let clip = scrollView.contentView
        let top = clip.contentInsets.top
        return NSRect(x: clip.bounds.minX, y: clip.bounds.minY + top, width: clip.bounds.width, height: max(0, clip.bounds.height - top))
    }
    private var documentSize: NSSize { table.frame.size }

    @objc private func contentMoved() { needsLayout = true; updateBars() }

    /// The list got wider or narrower (old, new width): Preferences ▸ Library ▸ Column resizing
    var onWidthChange: ((CGFloat, CGFloat) -> Void)?
    private var lastWidth: CGFloat = 0

    override func layout() {
        super.layout()
        if lastWidth > 0, bounds.width > 0, bounds.width != lastWidth { onWidthChange?(lastWidth, bounds.width) }
        if bounds.width > 0 { lastWidth = bounds.width }
        // Scrollbars appear only when the content overflows; one may make room for the other
        let header = table.headerView?.frame.height ?? 0
        let contentWidth = table.tableColumns.reduce(0) { $0 + $1.width }
        let contentHeight = CGFloat(table.numberOfRows) * table.rowHeight
        var showV = false, showH = false
        for _ in 0..<2 {
            showH = contentWidth > bounds.width - (showV ? 14 : 0)
            showV = contentHeight > bounds.height - header - (showH ? 14 : 0)
        }
        let w = bounds.width - (showV ? 14 : 0), h = bounds.height - (showH ? 14 : 0)
        scrollView.frame = NSRect(x: 0, y: 0, width: max(0, w), height: max(0, h))
        vbar.isHidden = !showV
        hbar.isHidden = !showH
        vbar.frame = NSRect(x: w, y: 0, width: 14, height: h)
        hbar.frame = NSRect(x: 0, y: h, width: w, height: 14)
        updateBars()
        needsDisplay = true
    }

    /// The header and `rows` rows at `width`, with the horizontal scrollbar when the columns don't fit
    func fittingHeight(rows: Int, width: CGFloat) -> CGFloat {
        let contentWidth = table.tableColumns.reduce(0) { $0 + $1.width }
        return (table.headerView?.frame.height ?? 0) + CGFloat(rows) * table.rowHeight + (contentWidth > width ? 14 : 0)
    }

    private func updateBars() {
        let clip = clipRect, doc = documentSize
        vbar.update(position: doc.height > clip.height ? clip.minY / (doc.height - clip.height) : 0, proportion: doc.height > 0 ? clip.height / doc.height : 1)
        hbar.update(position: doc.width > clip.width ? clip.minX / (doc.width - clip.width) : 0, proportion: doc.width > 0 ? clip.width / doc.width : 1)
    }

    func scroll(dx: CGFloat, dy: CGFloat) {
        let o = clipRect.origin
        setOrigin(NSPoint(x: o.x + dx, y: o.y + dy))
    }

    func scrollTo(x: CGFloat?, y: CGFloat?) {
        let clip = clipRect, doc = documentSize
        setOrigin(NSPoint(x: x.map { $0 * max(0, doc.width - clip.width) } ?? clip.minX, y: y.map { $0 * max(0, doc.height - clip.height) } ?? clip.minY))
    }

    private func setOrigin(_ p: NSPoint) {
        let clip = clipRect, doc = documentSize
        let origin = NSPoint(x: min(max(0, p.x), max(0, doc.width - clip.width)),
                             y: min(max(0, p.y), max(0, doc.height - clip.height)) - scrollView.contentView.contentInsets.top)
        scrollView.contentView.scroll(to: origin)
        // NSScrollView moves its header clip only for its own scrolling (wheel, trackpad), not for ours
        (table.headerView?.superview as? NSClipView)?.scroll(to: NSPoint(x: origin.x, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func draw(_ dirtyRect: NSRect) {
        // The square where both scrollbars meet
        if !vbar.isHidden && !hbar.isHidden {
            GenexTheme.current.ns(.scrollbarDeadArea).setFill()
            NSRect(x: vbar.frame.minX, y: hbar.frame.minY, width: 14, height: 14).fill()
        }
    }
}

/// A Winamp scrollbar from GENEX.BMP: 14 × 14 arrows, a thumb with 4 px ends and a 10 px grip kept,
/// a checkered track in the two scrollbar colours (the pressed side in the inverse colours).
final class SkinnedScrollBar: NSView {
    enum Part { case lessArrow, moreArrow, lessTrack, moreTrack, thumb }
    let vertical: Bool
    private(set) var position: CGFloat = 0
    private(set) var proportion: CGFloat = 1
    private var pressed: Part?
    /// (lines, pages) to scroll by
    var onStep: ((Int, Int) -> Void)?
    /// Thumb dragged: new position 0...1
    var onTrack: ((CGFloat) -> Void)?
    override var isFlipped: Bool { true }

    init(vertical: Bool) {
        self.vertical = vertical
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(position: CGFloat, proportion: CGFloat) {
        let p = min(1, max(0, position)), q = min(1, max(0, proportion))
        guard p != self.position || q != self.proportion else { return }
        (self.position, self.proportion) = (p, q)
        needsDisplay = true
    }

    private var length: CGFloat { vertical ? bounds.height : bounds.width }
    private var trackLength: CGFloat { max(0, length - 28) }
    private var thumbLength: CGFloat { min(trackLength, max(18, (trackLength * proportion).rounded())) }
    private var thumbStart: CGFloat { 14 + ((trackLength - thumbLength) * position).rounded() }
    private func rect(_ start: CGFloat, _ length: CGFloat) -> NSRect {
        vertical ? NSRect(x: 0, y: start, width: 14, height: length) : NSRect(x: start, y: 0, width: length, height: 14)
    }
    private func along(_ event: NSEvent) -> CGFloat {
        let p = convert(event.locationInWindow, from: nil)
        return vertical ? p.y : p.x
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let theme = GenexTheme.current
        ctx.interpolationQuality = .none
        checker(ctx, rect(14, trackLength), theme.ns(.scrollbarForeground), theme.ns(.scrollbarBackground))
        let inverse = (theme.ns(.scrollbarInverseForeground), theme.ns(.scrollbarInverseBackground))
        if pressed == .lessTrack { checker(ctx, rect(14, thumbStart - 14), inverse.0, inverse.1) }
        if pressed == .moreTrack { checker(ctx, rect(thumbStart + thumbLength, length - 14 - thumbStart - thumbLength), inverse.0, inverse.1) }
        // Arrows: vertical at y 31, horizontal at y 45; less at x 0, more at x 14; pressed 28 px to the right
        let y: CGFloat = vertical ? 31 : 45
        if let less = GenexTheme.sprite(pressed == .lessArrow ? 28 : 0, y, 14, 14) { ctx.drawSkinImage(less, in: rect(0, 14)) }
        if let more = GenexTheme.sprite(pressed == .moreArrow ? 42 : 14, y, 14, 14) { ctx.drawSkinImage(more, in: rect(length - 14, 14)) }
        if trackLength >= 18, proportion < 1 { drawThumb(ctx) }
    }

    /// Thumb art: vertical at x 56 (pressed 70), y 31, 14 × 28; horizontal at x 84, y 31 (pressed 45), 28 × 14
    private func drawThumb(_ ctx: CGContext) {
        let isPressed = pressed == .thumb
        let source = vertical ? CGRect(x: isPressed ? 70 : 56, y: 31, width: 14, height: 28) : CGRect(x: 84, y: isPressed ? 45 : 31, width: 28, height: 14)
        let L = thumbLength, start = thumbStart
        let grip = min(10, max(0, L - 8)), fill = max(0, L - 8 - grip)
        // (offset in the 28 px art, length in the art, length on screen)
        let parts: [(CGFloat, CGFloat, CGFloat)] = [(0, 4, 4), (4, 5, (fill / 2).rounded(.down)), (9 + (10 - grip) / 2, grip, grip), (19, 5, fill - (fill / 2).rounded(.down)), (24, 4, 4)]
        var p = start
        for (offset, artLength, screenLength) in parts where screenLength > 0 && artLength > 0 {
            let piece = vertical ? CGRect(x: source.minX, y: source.minY + offset, width: 14, height: artLength)
                                 : CGRect(x: source.minX + offset, y: source.minY, width: artLength, height: 14)
            if let image = GenexTheme.sprite(piece.minX, piece.minY, piece.width, piece.height) { ctx.drawSkinImage(image, in: rect(p, screenLength)) }
            p += screenLength
        }
    }

    private func checker(_ ctx: CGContext, _ r: NSRect, _ fg: NSColor, _ bg: NSColor) {
        guard r.width > 0, r.height > 0 else { return }
        bg.setFill()
        r.fill()
        guard fg != bg else { return }
        fg.setFill()
        var y = r.minY
        while y < r.maxY {
            var x = r.minX + (Int(y) % 2 == 0 ? 0 : 1)
            while x < r.maxX { NSRect(x: x, y: y, width: 1, height: 1).fill(); x += 2 }
            y += 1
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard trackLength > 0 else { return }
        let at = along(event)
        let part: Part = at < 14 ? .lessArrow : at >= length - 14 ? .moreArrow
            : (proportion >= 1 ? .moreTrack : at < thumbStart ? .lessTrack : at >= thumbStart + thumbLength ? .moreTrack : .thumb)
        pressed = part
        needsDisplay = true
        defer { pressed = nil; needsDisplay = true }
        if part == .thumb {
            let grab = at - thumbStart
            while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), e.type != .leftMouseUp {
                let free = trackLength - thumbLength
                if free > 0 { onTrack?(min(1, max(0, (along(e) - grab - 14) / free))) }
            }
            return
        }
        // Arrows and the track repeat while held, like Windows: once now, then after a pause
        var mouse = at
        func step() {
            switch part {
            case .lessArrow: onStep?(-1, 0)
            case .moreArrow: onStep?(1, 0)
            case .lessTrack where mouse < thumbStart: onStep?(0, -1)
            case .moreTrack where mouse >= thumbStart + thumbLength: onStep?(0, 1)
            default: break
            }
            display()
        }
        step()
        NSEvent.startPeriodicEvents(afterDelay: 0.35, withPeriod: 0.05)
        defer { NSEvent.stopPeriodicEvents() }
        while let e = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic]) {
            if e.type == .leftMouseUp { break }
            if e.type == .leftMouseDragged { mouse = along(e) } else { step() }
        }
    }
}
