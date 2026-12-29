import SwiftUI
import AppKit
import Combine

/// The Media Library's lists, as gen_ml skins a Windows ListView (skinnedlistview / skinnedheader / skinnedscrollwnd):
/// GENEX colours, a header with a three-colour frame and sort arrow, selection bars that dim when the list loses focus,
/// 14 px GENEX scrollbars. Behaviour of the ListView: click a header to sort (again: reverse; another column keeps the
/// direction), drag column edges, Enter plays and ⇧Enter enqueues, right-click menu, drag rows to the playlist.
struct MediaListView<Row: Identifiable & Equatable>: NSViewRepresentable where Row.ID: Hashable {
    typealias Column = (title: String, width: CGFloat, alignment: Alignment, value: (Row) -> String)
    let rows: [Row]
    let columns: [Column]
    @Binding var selection: Set<Row.ID>
    /// Column widths and sort are remembered under this name
    var autosave: String
    /// Sort column title until the user picks one (nil: the order given)
    var defaultSort: String? = nil
    /// "All (N artists)" stays on top whatever the sort
    var pinsFirstRow = false
    /// No taller than its rows: a folder list above tracks leaves them the room it doesn't need (a lone "..")
    var fitsRows = false
    var url: ((Row) -> URL?)? = nil
    /// Rows dragged to the Playlist become these entries (a stream or server track isn't a file it could read)
    var tracks: (([Row]) -> [TrackItem])? = nil
    var menu: (([Row]) -> NSMenu?)? = nil
    var onDelete: (([Row]) -> Void)? = nil
    /// Lets the page's buttons read the order on screen
    var order: MediaListOrder? = nil
    /// Double-click / Enter; `shift` is ⇧ held (Winamp: ⇧ swaps Play and Enqueue)
    let onActivate: ([Row], _ shift: Bool) -> Void

    func makeCoordinator() -> SkinnedListController {
        SkinnedListController(columns: columns.map { .init(title: $0.title, width: $0.width, alignment: $0.alignment == .trailing ? .right : .left) },
                              autosave: autosave, defaultSort: defaultSort)
    }

    func makeNSView(context: Context) -> SkinnedListContainer { context.coordinator.container }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SkinnedListContainer, context: Context) -> CGSize? {
        guard fitsRows else { return nil }
        let size = proposal.replacingUnspecifiedDimensions()
        return CGSize(width: size.width, height: min(size.height, nsView.fittingHeight(rows: rows.count, width: size.width)))
    }

    func updateNSView(_ view: SkinnedListContainer, context: Context) {
        let c = context.coordinator
        order?.list = c
        func pick(_ ids: [AnyHashable]) -> [Row] {
            let byID = Dictionary(self.rows.map { (AnyHashable($0.id), $0) }, uniquingKeysWith: { a, _ in a })
            return ids.compactMap { byID[$0] }
        }
        c.pinsFirstRow = pinsFirstRow
        c.onSelection = { ids in selection = Set(ids.compactMap { $0.base as? Row.ID }) }
        c.onActivate = { ids, shift in onActivate(pick(ids), shift) }
        c.onDelete = onDelete.map { delete in { ids in delete(pick(ids)) } }
        c.menu = menu.map { build in { ids in build(pick(ids)) } }
        c.dragTracks = tracks.map { entries in { ids in entries(pick(ids)) } }
        // A click only moves the selection: a big library's cells aren't worked out again for it
        let shown = c.shownRows as? [Row] ?? []
        if c.shownRows == nil || shown != self.rows {
            c.shownRows = self.rows
            // A folder scan adds a few rows at a time to a big library: the cells of the others are kept
            c.setItems(self.rows.enumerated().map { i, row in
                i < shown.count && i < c.source.count && shown[i] == row ? c.source[i]
                    : .init(id: AnyHashable(row.id), values: columns.map { $0.value(row) }, url: url?(row))
            })
        }
        c.setSelection(Set(selection.map(AnyHashable.init)))
    }
}

/// The list sorts its rows itself; Play and Enqueue under it take them in that order (#37)
final class MediaListOrder {
    weak var list: SkinnedListController?

    func callAsFunction<Row: Identifiable>(_ rows: [Row]) -> [Row] {
        guard let list else { return rows }
        let byID = Dictionary(rows.map { (AnyHashable($0.id), $0) }, uniquingKeysWith: { a, _ in a })
        return list.items.compactMap { byID[$0.id] }
    }
}

// MARK: - Controller (data source, sorting, selection)

final class SkinnedListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    struct Item { let id: AnyHashable; let values: [String]; let url: URL? }
    struct Column { let title: String; let width: CGFloat; let alignment: NSTextAlignment }

    let container: SkinnedListContainer
    var table: SkinnedTableView { container.table }
    let columns: [Column]
    private(set) var items: [Item] = []
    private(set) var source: [Item] = []
    /// The rows (of the page's own type) `items` were made from
    var shownRows: Any?
    var pinsFirstRow = false
    var onSelection: (([AnyHashable]) -> Void)?
    var onActivate: (([AnyHashable], Bool) -> Void)?
    var onDelete: (([AnyHashable]) -> Void)?
    var menu: (([AnyHashable]) -> NSMenu?)?
    var dragTracks: (([AnyHashable]) -> [TrackItem])?
    private let defaultsKey: String
    private var updatingSelection = false
    private var skinChange: AnyCancellable?

    /// Sorted column (index) and direction, remembered per list
    private(set) var sortColumn: Int?
    private(set) var ascending = true

    init(columns: [Column], autosave: String, defaultSort: String?) {
        self.columns = columns
        defaultsKey = "MacAmpList." + autosave
        container = SkinnedListContainer()
        super.init()
        let saved = UserDefaults.standard.string(forKey: defaultsKey + ".sort") ?? defaultSort
        sortColumn = saved.flatMap { title in columns.firstIndex { $0.title == title } }
        ascending = UserDefaults.standard.object(forKey: defaultsKey + ".ascending") as? Bool ?? true

        for (i, column) in columns.enumerated() {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(column.title))
            col.title = column.title
            col.width = column.width
            col.minWidth = 16
            col.resizingMask = .userResizingMask
            col.headerCell.alignment = .left
            _ = i
            table.addTableColumn(col)
        }
        table.autosaveName = defaultsKey
        table.autosaveTableColumns = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.onActivate = { [weak self] shift in self?.activate(shift: shift) }
        table.onDelete = { [weak self] in
            guard let self, let onDelete = self.onDelete, !self.table.selectedRowIndexes.isEmpty else { return false }
            onDelete(self.selectedIDs)
            return true
        }
        table.contextMenu = { [weak self] in
            guard let self else { return nil }
            return self.menu?(self.selectedIDs)
        }
        (table.headerView as? SkinnedHeaderView)?.sortState = { [weak self] in (self?.sortColumn, self?.ascending ?? true) }
        container.onWidthChange = { [weak self] old, new in
            guard let self else { return }
            let widths = SkinnedListController.resized(self.table.tableColumns.map(\.width), from: old, to: new,
                                                       mode: PersistenceManager.shared.state.libraryColumnResizing, sorted: self.sortColumn)
            for (col, width) in zip(self.table.tableColumns, widths) where col.width != width { col.width = width }
        }
        skinChange = SkinManager.shared.skinDidChange.receive(on: RunLoop.main).sink { [weak self] _ in self?.container.applyTheme() }
    }

    var selectedIDs: [AnyHashable] { table.selectedRowIndexes.compactMap { items.indices.contains($0) ? items[$0].id : nil } }

    func setItems(_ newItems: [Item]) {
        let changed = newItems.count != source.count || zip(newItems, source).contains { $0.id != $1.id || $0.values != $1.values }
        guard changed else { return }
        let selected = Set(selectedIDs)
        source = newItems
        resort(near: items)
        setSelection(selected)
    }

    func setSelection(_ ids: Set<AnyHashable>) {
        guard ids != Set(selectedIDs) else { return }
        let indexes = IndexSet(items.indices.filter { ids.contains(items[$0].id) })
        guard indexes != table.selectedRowIndexes else { return }
        updatingSelection = true
        table.selectRowIndexes(indexes, byExtendingSelection: false)
        updatingSelection = false
    }

    /// gen_ml Column resizing when the list's width changes: 0 Normal (columns keep their widths),
    /// 1 Selected column only (the sorted column, else the last, takes the difference), 2 Proportional (all scale)
    static func resized(_ widths: [CGFloat], from old: CGFloat, to new: CGFloat, mode: Int, sorted: Int?) -> [CGFloat] {
        guard old > 0, !widths.isEmpty else { return widths }
        switch mode {
        case 1:
            var result = widths
            let i = sorted.flatMap { widths.indices.contains($0) ? $0 : nil } ?? widths.count - 1
            result[i] = max(16, result[i] + new - old)
            return result
        case 2: return widths.map { max(16, $0 * new / old) }
        default: return widths
        }
    }

    /// Stable sort on the shown text (numbers compare as numbers: "9" < "10", "4:58" < "10:01").
    /// `isLength`: of two times the longer text is the longer time ("59:57" < "1:13:42")
    /// `near`: the list as it was sorted before a few rows changed. Sorting starts from that order: far fewer comparisons
    static func sorted(_ items: [Item], column: Int?, ascending: Bool, pinsFirstRow: Bool, isLength: Bool = false, near: [Item] = []) -> [Item] {
        guard let column else { return items }
        let pinned = pinsFirstRow ? Array(items.prefix(1)) : []
        let rest = pinsFirstRow ? Array(items.dropFirst()) : items
        var start = Array(rest.enumerated())
        var places = near.isEmpty ? [:] : Dictionary(rest.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        if places.count == rest.count {
            let order = near.compactMap { places.removeValue(forKey: $0.id) }
            start = (order + places.values).map { (offset: $0, element: rest[$0]) }
        }
        let sorted = start.sorted { a, b in
            let x = a.element.values[column], y = b.element.values[column]
            if isLength, x.count != y.count { return (x.count < y.count) == ascending }
            let r = x.localizedStandardCompare(y)
            if r == .orderedSame { return a.offset < b.offset }
            return ascending ? r == .orderedAscending : r == .orderedDescending
        }.map(\.element)
        return pinned + sorted
    }

    private func resort(near: [Item] = []) {
        items = SkinnedListController.sorted(source, column: sortColumn, ascending: ascending, pinsFirstRow: pinsFirstRow,
                                             isLength: sortColumn.map { columns[$0].title == MediaColumn.lengthTitle } ?? false, near: near)
        table.reloadData()
        container.needsLayout = true
    }

    /// gen_ml: the same column again reverses; another column keeps the direction
    func clickedHeader(_ column: Int) {
        if sortColumn == column { ascending.toggle() } else { sortColumn = column }
        UserDefaults.standard.set(columns[column].title, forKey: defaultsKey + ".sort")
        UserDefaults.standard.set(ascending, forKey: defaultsKey + ".ascending")
        let selected = Set(selectedIDs)
        resort()
        setSelection(selected)
        table.headerView?.needsDisplay = true
    }

    @objc func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        activate(shift: NSEvent.modifierFlags.contains(.shift))
    }

    private func activate(shift: Bool) {
        let ids = selectedIDs
        if !ids.isEmpty { onActivate?(ids, shift) }
    }

    // MARK: NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let index = tableView.tableColumns.firstIndex(of: tableColumn) else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? SkinnedCell) ?? SkinnedCell(identifier: id)
        cell.label.font = SkinnedListContainer.font
        cell.label.stringValue = items[row].values[index]
        cell.label.alignment = columns[index].alignment
        cell.label.textColor = table.textColor(row: row)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SkinnedRowView() }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        if let index = tableView.tableColumns.firstIndex(of: tableColumn) { clickedHeader(index) }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        table.refreshColors()
        if !updatingSelection { onSelection?(selectedIDs) }
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let url = items[row].url else { return nil }
        guard dragTracks != nil else { return url as NSURL }
        // Finder still gets files; the Playlist reads the rows' entries (LibraryActions.draggedTracks)
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: url.isFileURL ? .fileURL : .URL)
        item.setData(Data(), forType: LibraryActions.dragType)
        return item
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        LibraryActions.draggedTracks = dragTracks?(rowIndexes.filter(items.indices.contains).map { items[$0].id })
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        LibraryActions.draggedTracks = nil
    }

    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        items[row].values.first
    }
}

// MARK: - Table, rows, cells

final class SkinnedTableView: NSTableView {
    var onActivate: ((Bool) -> Void)?
    var onDelete: (() -> Bool)?
    var contextMenu: (() -> NSMenu?)?
    private var keyObservers: [NSObjectProtocol] = []

    /// Winamp draws the selection bar in the "active" colours only while the list has the focus
    var isActive: Bool { window?.isKeyWindow == true && window?.firstResponder === self }

    func textColor(row: Int) -> NSColor {
        let theme = GenexTheme.current
        guard selectedRowIndexes.contains(row) else { return theme.ns(.itemForeground) }
        return theme.ns(isActive ? .selectionText : .inactiveSelectionText)
    }

    func refreshColors() {
        enumerateAvailableRowViews { rowView, row in
            rowView.needsDisplay = true
            for case let cell as SkinnedCell in rowView.subviews { cell.label.textColor = self.textColor(row: row) }
        }
    }

    override func keyDown(with event: NSEvent) {
        typealias K = AppConstants.KeyCodes
        switch event.keyCode {
        case K.returnKey, K.enterKey: onActivate?(event.modifierFlags.contains(.shift))
        case K.deleteKey, K.forwardDelete: if onDelete?() != true { super.keyDown(with: event) }
        default: super.keyDown(with: event)
        }
    }

    /// Right-click selects the row under the mouse first, as Windows does
    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        if row >= 0, !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return contextMenu?()
    }

    override func becomeFirstResponder() -> Bool { defer { refreshColors() }; return super.becomeFirstResponder() }
    override func resignFirstResponder() -> Bool { defer { refreshColors() }; return super.resignFirstResponder() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification].map {
            NotificationCenter.default.addObserver(forName: $0, object: window, queue: .main) { [weak self] _ in self?.refreshColors() }
        }
    }
}

final class SkinnedRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        let active = (superview as? SkinnedTableView)?.isActive ?? false
        GenexTheme.current.ns(active ? .selectionBackground : .inactiveSelectionBackground).setFill()
        bounds.fill()
    }
}

final class SkinnedCell: NSTableCellView {
    let label = NSTextField(labelWithString: "")

    init(identifier: NSUserInterfaceItemIdentifier) {
        super.init(frame: .zero)
        self.identifier = identifier
        label.lineBreakMode = .byTruncatingTail
        label.cell?.truncatesLastVisibleLine = true
        label.translatesAutoresizingMaskIntoConstraints = true
        label.autoresizingMask = [.width]
        addSubview(label)
        textField = label
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 2, y: 0, width: max(0, bounds.width - 4), height: bounds.height)
    }
}

// MARK: - Header (skinnedheader.cpp)

final class SkinnedHeaderView: NSTableHeaderView {
    var sortState: (() -> (column: Int?, ascending: Bool))?
    private var pressedColumn = -1

    override func draw(_ dirtyRect: NSRect) {
        let theme = GenexTheme.current
        theme.ns(.headerEmpty).setFill()
        bounds.fill()
        guard let table = tableView else { return }
        let sort = sortState?()
        for i in table.tableColumns.indices {
            drawItem(headerRect(ofColumn: i), title: table.tableColumns[i].title, pressed: i == pressedColumn,
                     sortAscending: sort?.column == i ? sort?.ascending : nil, theme: theme)
        }
    }

    private func drawItem(_ r: NSRect, title: String, pressed: Bool, sortAscending: Bool?, theme: GenexTheme) {
        func line(_ rect: NSRect, _ slot: GenexTheme.Slot) { theme.ns(slot).setFill(); rect.fill() }
        line(r, .headerBackground)
        let lightSlot: GenexTheme.Slot = pressed ? .headerFrameBottom : .headerFrameTop
        line(NSRect(x: r.minX, y: r.minY, width: r.width, height: 1), lightSlot)
        line(NSRect(x: r.minX, y: r.minY, width: 1, height: r.height), lightSlot)
        line(NSRect(x: r.maxX - 1, y: r.minY, width: 1, height: r.height), .headerFrameBottom)
        line(NSRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1), .headerFrameBottom)
        if !pressed {
            line(NSRect(x: r.maxX - 2, y: r.minY + 1, width: 1, height: r.height - 2), .headerFrameMiddle)
            line(NSRect(x: r.minX + 1, y: r.maxY - 2, width: r.width - 2, height: 1), .headerFrameMiddle)
        }
        let shift: CGFloat = pressed ? 1 : 0
        var textRight = r.maxX - 5 + shift
        // Sort arrow at the right, as gen_ml draws it when there is room
        if let ascending = sortAscending, r.width > 16 + 7 + 8 {
            let a = NSRect(x: r.maxX - 8 - 7, y: r.midY - 2, width: 7, height: 4)
            let path = NSBezierPath()
            if ascending {
                path.move(to: NSPoint(x: a.minX, y: a.maxY)); path.line(to: NSPoint(x: a.maxX, y: a.maxY)); path.line(to: NSPoint(x: a.midX, y: a.minY))
            } else {
                path.move(to: NSPoint(x: a.minX, y: a.minY)); path.line(to: NSPoint(x: a.maxX, y: a.minY)); path.line(to: NSPoint(x: a.midX, y: a.maxY))
            }
            path.close()
            theme.ns(.headerText).setFill()
            path.fill()
            textRight = a.minX - 3
        }
        let textRect = NSRect(x: r.minX + 5 + shift, y: r.minY + 1, width: textRight - r.minX - 5 - shift, height: r.height - 2)
        guard textRect.width > 4 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let attributes: [NSAttributedString.Key: Any] = [.font: SkinnedListContainer.font, .foregroundColor: theme.ns(.headerText), .paragraphStyle: style]
        let size = (title as NSString).size(withAttributes: attributes)
        (title as NSString).draw(with: NSRect(x: textRect.minX, y: textRect.midY - size.height / 2, width: textRect.width, height: size.height),
                                 options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let column = self.column(at: point)
        // Not on a column edge (that drag resizes)
        if column >= 0, let table = tableView {
            let r = headerRect(ofColumn: column)
            if point.x > r.minX + 3, point.x < r.maxX - 3, table.tableColumns.indices.contains(column) {
                pressedColumn = column
                display()
            }
        }
        super.mouseDown(with: event)
        pressedColumn = -1
        needsDisplay = true
    }
}
