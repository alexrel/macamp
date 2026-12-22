import Cocoa

@MainActor
extension WindowLayoutManager {
    func windowGroup(for window: WinampWindow) -> WindowGroup? {
        guard PersistenceManager.shared.state.groupWindowsForTiling else { return nil }
        let visible = windows.values.compactMap { $0 as? WinampWindow }
            .filter { $0.isVisible && !$0.isMiniaturized && !$0.styleMask.contains(.fullScreen) }
        guard visible.contains(window) else { return nil }
        return WindowGroup(visible)
    }

    // Window managers write AXPosition and AXSize separately and may read the result between writes.
    func requestTile(_ frame: NSRect, for group: WindowGroup) {
        guard frame.minX.isFinite, frame.maxY.isFinite, frame.width.isFinite, frame.height.isFinite,
              frame.width >= 1, frame.height >= 1, NSScreen.screens.contains(where: { $0.frame.intersects(frame) }) else { return }
        pendingTile = (group, frame)
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(applyTile), object: nil)
        perform(#selector(applyTile), with: nil, afterDelay: 0.055)
    }

    @objc private func applyTile() {
        guard let (group, frame) = pendingTile else { return }
        pendingTile = nil
        guard let first = group.members.first, let window = windows[first.id] as? WinampWindow,
              windowGroup(for: window) == group else { return }
        func area(_ screen: NSScreen) -> CGFloat {
            let overlap = frame.intersection(screen.frame)
            return overlap.width * overlap.height
        }
        guard let screen = NSScreen.screens.max(by: { area($0) < area($1) }), area(screen) > 0 else { return }
        let target = group.destination(frame, on: screen.visibleFrame)
        var original = PersistenceManager.shared.state.untiledWindowFrames
        let frames = group.frames(in: target, original: &original)
        PersistenceManager.shared.state.untiledWindowFrames = original
        hasUserMovedWindowsSinceRelocation = true
        savedExternalPositions = nil
        for (id, rect) in frames {
            guard let window = windows[id], window.frame != rect else { continue }
            let resized = window.frame.size != rect.size
            window.setFrame(rect, display: false)
            if resized { window.updateContentScale(scale(for: id)) }
        }
        updateAdjacencies()
        onLayoutChanged?()
    }

    /// Inverse of scaled for a tile that ends between whole skin pixels.
    static func unscaled(_ size: NSSize) -> NSSize {
        let scale = PersistenceManager.shared.state.interfaceScale.multiplier
        let column = AppConstants.Window.width
        let scaledColumn = (column * scale).rounded()
        let columns = (size.width / scaledColumn).rounded(.down)
        return NSSize(width: columns * column + (size.width - columns * scaledColumn) / scale,
                      height: size.height / scale)
    }
}

struct WindowGroup: Equatable {
    struct Member: Equatable {
        let id: WindowID
        var frame: NSRect
        let minWidth, minHeight: CGFloat?
    }

    let bounds: NSRect
    let members: [Member]
    var resizable: Bool { members.contains { $0.minWidth != nil } }

    @MainActor init(_ windows: [WinampWindow]) {
        let box = windows.reduce(NSRect.null) { $0.union($1.frame) }
        bounds = box
        let minimum = WindowLayoutManager.scaled(GenWindowFrameView.minimumSize)
        members = windows.map { window in
            let flexible = window.contentView is EdgeAnchoredLayout
            let shaded = (window.contentView as? PlaylistWindowView)?.isShadeMode == true
            let rect = window.frame
            // Work down from the top left, where the fixed player and each skin's title bar are anchored.
            return Member(id: window.windowID, frame: NSRect(x: rect.minX - box.minX, y: box.maxY - rect.maxY,
                                                             width: rect.width, height: rect.height),
                          minWidth: flexible ? max(minimum.width, window.contentMinSize.width) : nil,
                          minHeight: flexible && !shaded ? max(minimum.height, window.contentMinSize.height) : nil)
        }.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    // Clamp the whole group once. Clamping individual windows would split them at a screen edge.
    func destination(_ target: NSRect, on visible: NSRect) -> NSRect {
        let width = members.map { $0.minWidth ?? $0.frame.width }.max() ?? 0
        let height = members.map { $0.minHeight ?? $0.frame.height }.max() ?? 0
        let size = resizable ? NSSize(width: min(visible.width, max(width, target.width.rounded())),
                                      height: min(visible.height, max(height, target.height.rounded()))) : bounds.size
        let x = max(visible.minX, min(target.minX.rounded(), visible.maxX - size.width))
        let top = min(visible.maxY, max(target.maxY.rounded(), visible.minY + size.height))
        return NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
    }

    func frames(in target: NSRect, original: inout [String: NSRect]?) -> [WindowID: NSRect] {
        var placed = members
        if resizable && target.size != bounds.size {
            // Keep the original columns through narrow tiles and relaunches. A manual rearrangement starts anew.
            let source = restored(from: original) ?? members
            placed = Self.fit(source, to: target.size)
            original = placed == source ? nil : Dictionary(uniqueKeysWithValues: source.map { ($0.id.rawValue, $0.frame) })
        }
        var result: [WindowID: NSRect] = [:]
        for pane in placed {
            result[pane.id] = NSRect(x: target.minX + pane.frame.minX, y: target.maxY - pane.frame.maxY,
                                     width: pane.frame.width, height: pane.frame.height)
        }
        return result
    }

    private func restored(from saved: [String: NSRect]?) -> [Member]? {
        guard let saved, saved.count == members.count else { return nil }
        var previous = members
        for i in previous.indices {
            let pane = previous[i]
            guard let rect = saved[pane.id.rawValue], rect.minX >= 0, rect.minY >= 0,
                  rect.maxX.isFinite, rect.maxY.isFinite,
                  pane.minWidth.map({ rect.width >= $0 }) ?? (rect.width == pane.frame.width),
                  pane.minHeight.map({ rect.height >= $0 }) ?? (rect.height == pane.frame.height) else { return nil }
            previous[i].frame = rect
        }
        return Self.fit(previous, to: bounds.size) == members ? previous : nil
    }

    private static func fit(_ panes: [Member], to size: NSSize) -> [Member] {
        if panes.reduce(NSRect.null, { $0.union($1.frame) }) == NSRect(origin: .zero, size: size) { return panes }
        var tile = Tile.split(panes)
        if !tile.fits(size) {
            let ordered = panes.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }.map(Tile.init)
            tile = Tile(ordered, across: false)
            if !tile.fits(size) {
                // A wide panel such as Visualizer Studio may need a whole row. Fill earlier gaps when possible.
                var rows: [(width: CGFloat, tiles: [Tile])] = []
                for child in ordered {
                    if let i = rows.firstIndex(where: { $0.width + child.minW <= size.width }) {
                        rows[i].tiles.append(child)
                        rows[i].width += child.minW
                    } else {
                        rows.append((child.minW, [child]))
                    }
                }
                tile = Tile(rows.map { Tile($0.tiles, across: true) }, across: false)
            }
        }
        var result = tile.place(in: NSRect(x: 0, y: 0, width: max(tile.minW, size.width), height: max(tile.minH, size.height)))
        // If even the shortest arrangement is too tall, stagger the panels to keep their title bars reachable.
        if tile.minH > size.height {
            for i in result.indices {
                let rect = result[i].frame
                result[i].frame.origin.y = (max(0, size.height - rect.height) * rect.minY / max(1, tile.minH - rect.height)).rounded(.down)
            }
        }
        return result.sorted { $0.id.rawValue < $1.id.rawValue }
    }

    /// Split along seams that cross the group, so a Library beside a player and playlist can span both.
    private struct Tile {
        let pane: Member?
        let children: [Tile]
        let across: Bool
        let minW, minH, width, height: CGFloat
        let growsX, growsY: Bool

        init(_ pane: Member) {
            self.pane = pane
            children = []
            across = false
            minW = pane.minWidth ?? pane.frame.width
            minH = pane.minHeight ?? pane.frame.height
            width = pane.frame.width
            height = pane.frame.height
            growsX = pane.minWidth != nil
            growsY = pane.minHeight != nil
        }

        init(_ parts: [Tile], across: Bool) {
            children = parts
            self.across = across
            pane = nil
            func extent(_ lengths: [CGFloat], sum: Bool) -> CGFloat { sum ? lengths.reduce(0, +) : lengths.max() ?? 0 }
            minW = extent(parts.map(\.minW), sum: across)
            minH = extent(parts.map(\.minH), sum: !across)
            width = extent(parts.map(\.width), sum: across)
            height = extent(parts.map(\.height), sum: !across)
            growsX = parts.contains(where: \.growsX)
            growsY = parts.contains(where: \.growsY)
        }

        static func split(_ panes: [Member]) -> Tile {
            if panes.count == 1 { return Tile(panes[0]) }
            for across in [true, false] {
                func start(_ p: Member) -> CGFloat { across ? p.frame.minX : p.frame.minY }
                var end = -CGFloat.infinity
                var runs: [[Member]] = []
                for p in panes.sorted(by: { start($0) < start($1) }) {
                    if start(p) >= end - 1 { runs.append([]) }
                    runs[runs.count - 1].append(p)
                    end = max(end, across ? p.frame.maxX : p.frame.maxY)
                }
                if runs.count > 1 { return Tile(runs.map(split), across: across) }
            }
            // Overlapping floating windows have no shared seam.
            return Tile(panes.sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }.map(Tile.init), across: false)
        }

        func fits(_ size: NSSize) -> Bool { minW <= size.width && minH <= size.height }

        func place(in rect: NSRect) -> [Member] {
            if var pane {
                pane.frame.origin = rect.origin
                if growsX { pane.frame.size.width = max(minW, rect.width) }
                if growsY { pane.frame.size.height = max(minH, rect.height) }
                return [pane]
            }
            let spare = max(0, across ? rect.width - minW : rect.height - minH)
            // A column already as narrow as the player stays there while a wider neighbour takes the extra width.
            var weights = children.map { child in
                guard across ? child.growsX : child.growsY else { return CGFloat.zero }
                return max(0, across ? child.width - child.minW : child.height - child.minH)
            }
            if weights.allSatisfy({ $0 == 0 }) {
                weights = children.map { (across ? $0.growsX : $0.growsY) ? 1 : 0 }
            }
            let total = max(1, weights.reduce(0, +))
            var used: CGFloat = 0
            var remaining = rect
            var result: [Member] = []
            for (child, weight) in zip(children, weights) {
                let extra = (spare * (used + weight) / total).rounded(.down) - (spare * used / total).rounded(.down)
                let length = (across ? child.minW : child.minH) + extra
                let (part, rest) = remaining.divided(atDistance: length, from: across ? .minXEdge : .minYEdge)
                result += child.place(in: part)
                remaining = rest
                used += weight
            }
            return result
        }
    }
}
