import Foundation

/// Resolve selection by identity after deletion or restoration, skipping incomplete imports.
enum SubscriptionSelection {
    static func index(activeID: UUID?, subscriptions: [Subscription], profileIDs: Set<UUID>) -> Int? {
        let usable = subscriptions.indices.filter { index in
            subscriptions[index].profileID.map { profileIDs.contains($0) } ?? false
        }
        return usable.first(where: { subscriptions[$0].id == activeID }) ?? usable.first
    }
}
