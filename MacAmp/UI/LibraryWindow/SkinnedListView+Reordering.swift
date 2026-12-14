import AppKit

extension SkinnedListController {
    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   willBeginAt screenPoint: NSPoint, forRowIndexes rowIndexes: IndexSet) {
        draggedRowID = rowIndexes.count == 1 ? rowIndexes.first.flatMap { items.indices.contains($0) ? items[$0].id : nil } : nil
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession,
                   endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        draggedRowID = nil
    }

    private func moveTarget(_ info: NSDraggingInfo, row: Int) -> (source: AnyHashable, target: AnyHashable, after: Bool)? {
        guard onMove != nil, (info.draggingSource as? NSTableView) === table,
              let draggedRowID, let source = items.firstIndex(where: { $0.id == draggedRowID }),
              (0...items.count).contains(row), row != source, row != source + 1 else { return nil }
        let after = row == items.count
        return (draggedRowID, items[after ? row - 1 : row].id, after)
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard moveTarget(info, row: row) != nil else { return [] }
        tableView.setDropRow(row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let target = moveTarget(info, row: row) else { return false }
        return onMove?(target.source, target.target, target.after) ?? false
    }
}
