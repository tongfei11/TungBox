import AppKit
import Foundation

extension MainWindowController {
    
    func numberOfRows(in tableView: NSTableView) -> Int {
        if tableView == subscriptionTable { return (subscriptions.count + 1) / 2 }
        if tableView == rulesTable { return filteredRuleRows().count }
        if tableView == connectionsTable { return displayedConnections.count }
        return 0
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView == subscriptionTable {
            let identifier = NSUserInterfaceItemIdentifier("SubCell")
            let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? MD3SubscriptionCellView ?? MD3SubscriptionCellView(frame: .zero)
            cell.identifier = identifier
            
            let leftIndex = row * 2
            let rightIndex = row * 2 + 1
            
            let leftSub = subscriptions[leftIndex]
            let leftSelected = (selectedSubscriptionIndex == leftIndex)
            
            var rightSub: Subscription? = nil
            var rightSelected = false
            if rightIndex < subscriptions.count {
                rightSub = subscriptions[rightIndex]
                rightSelected = (selectedSubscriptionIndex == rightIndex)
            }
            
            cell.configure(
                leftSub: leftSub,
                leftSelected: leftSelected,
                rightSub: rightSub,
                rightSelected: rightSelected,
                leftClick: { [weak self] in
                    self?.selectSubscription(at: leftIndex)
                },
                rightClick: { [weak self] in
                    self?.selectSubscription(at: rightIndex)
                },
                leftRefresh: { [weak self] in
                    self?.refreshSubscription(at: leftIndex)
                },
                rightRefresh: { [weak self] in
                    self?.refreshSubscription(at: rightIndex)
                },
                leftEdit: { [weak self] in
                    self?.editSubscription(at: leftIndex)
                },
                rightEdit: { [weak self] in
                    self?.editSubscription(at: rightIndex)
                },
                leftDelete: { [weak self] in
                    self?.deleteSubscription(at: leftIndex)
                },
                rightDelete: { [weak self] in
                    self?.deleteSubscription(at: rightIndex)
                },
                leftActive: currentSubscription()?.id == leftSub.id,
                rightActive: rightSub != nil && currentSubscription()?.id == rightSub?.id,
                leftSwitch: { [weak self] in self?.activateSubscription(at: leftIndex) },
                rightSwitch: { [weak self] in self?.activateSubscription(at: rightIndex) }
            )
            return cell
        } else if tableView == rulesTable {
            let rows = filteredRuleRows()
            guard rows.indices.contains(row), let columnID = tableColumn?.identifier.rawValue else { return nil }
            return makeRuleCell(for: rows[row], columnID: columnID)
        } else if tableView == connectionsTable {
            let rows = displayedConnections
            guard rows.indices.contains(row), let columnID = tableColumn?.identifier.rawValue else { return nil }
            return makeConnectionCell(for: rows[row], columnID: columnID, row: row)
        }
        return nil
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        return MD3TableRowView()
    }
}
