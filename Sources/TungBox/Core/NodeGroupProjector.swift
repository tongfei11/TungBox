import Foundation

/// Pure projection of user-defined node groups into a sing-box configuration.
/// No window, storage, Core process or runtime side effects.
enum NodeGroupProjector {
    static let virtualOutboundTypes: Set<String> = [
        "selector", "urltest", "url-test", "fallback", "direct", "block", "dns"
    ]

    static let groupOutboundTypes: Set<String> = [
        "selector", "urltest", "url-test", "fallback"
    ]

    static let builtInGroupTags: Set<String> = [
        TungBoxConfig.tagAuto,
        TungBoxConfig.tagManual,
        TungBoxConfig.tagGlobal
    ]

    static let reservedTags: Set<String> = [
        TungBoxConfig.tagAuto,
        TungBoxConfig.tagManual,
        TungBoxConfig.tagGlobal,
        TungBoxConfig.tagDirect,
        TungBoxConfig.tagBlock,
        "DIRECT",
        "REJECT",
        "Proxy",
        "AUTO"
    ]

    struct Projection {
        let config: [String: Any]
        let activeGroupTags: [String]
        let unmatchedGroupNames: [String]
    }

    /// Splits a user-entered keyword list by commas (ASCII / CJK), semicolons, or newlines.
    static func parseKeywords(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；\r\n")
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func physicalNodeTags(in config: [String: Any]) -> [String] {
        let outbounds = config["outbounds"] as? [[String: Any]] ?? []
        return outbounds.compactMap { outbound -> String? in
            let type = (outbound["type"] as? String ?? "").lowercased()
            guard !virtualOutboundTypes.contains(type),
                  let tag = outbound["tag"] as? String,
                  !tag.isEmpty else { return nil }
            return tag
        }
    }

    /// Validates a custom node group before saving.
    static func validate(
        _ group: CustomNodeGroup,
        existing: [CustomNodeGroup],
        nodeTags: [String]
    ) throws {
        let trimmedName = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw NSError.user("请填写节点组名称")
        }
        guard !reservedTags.contains(trimmedName) else {
            throw NSError.user("「\(trimmedName)」为系统保留名称，请换一个名称")
        }
        if existing.contains(where: { $0.id != group.id && $0.name == trimmedName }) {
            throw NSError.user("当前订阅已存在同名节点组「\(trimmedName)」")
        }
        if nodeTags.contains(trimmedName) {
            throw NSError.user("节点组名称「\(trimmedName)」与现有节点重名，请换一个名称")
        }
        switch group.matchMode {
        case .keyword:
            let validKeywords = group.keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !validKeywords.isEmpty else {
                throw NSError.user("请至少填写一个包含关键词")
            }
        case .manual:
            let validNodes = group.manualNodes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !validNodes.isEmpty else {
                throw NSError.user("请至少选择一个节点")
            }
        }
    }

    /// Returns the physical node tags from `nodeTags` that match `group`,
    /// preserving the subscription's node order (for keyword mode) or manual order.
    static func matchingNodeTags(for group: CustomNodeGroup, in nodeTags: [String]) -> [String] {
        switch group.matchMode {
        case .keyword:
            let includes = group.keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            guard !includes.isEmpty else { return [] }
            let excludes = group.excludeKeywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
            return nodeTags.filter { tag in
                let lower = tag.lowercased()
                let hitInclude = includes.contains { lower.contains($0) }
                guard hitInclude else { return false }
                let hitExclude = excludes.contains { lower.contains($0) }
                return !hitExclude
            }
        case .manual:
            let available = Set(nodeTags)
            var seen = Set<String>()
            var result: [String] = []
            for tag in group.manualNodes {
                if available.contains(tag), seen.insert(tag).inserted {
                    result.append(tag)
                }
            }
            return result
        }
    }

    /// Projects enabled, non-empty custom node groups into `config["outbounds"]`
    /// and updates `节点选择` and `全局` selector member lists.
    ///
    /// - Parameters:
    ///   - config: Base or current sing-box configuration object.
    ///   - customGroups: Custom groups for this subscription.
    ///   - managedTags: Additional previously-projected custom group tags (e.g. before
    ///     a rename or deletion) that should be cleaned out of `outbounds` and parent selectors.
    static func project(
        config: [String: Any],
        customGroups: [CustomNodeGroup],
        managedTags: Set<String> = [],
        urlTestURL: String = TungBoxConfig.urlTestURL,
        urlTestInterval: String = TungBoxConfig.urlTestIntervalString,
        urlTestTolerance: Int = TungBoxConfig.urlTestTolerance
    ) -> Projection {
        var config = config
        var outbounds = config["outbounds"] as? [[String: Any]] ?? []
        let nodeTags = physicalNodeTags(in: config)

        let allManagedTags = managedTags
            .union(customGroups.map(\.name))
            .subtracting(builtInGroupTags)

        // Capture existing selector defaults before stripping old custom groups so
        // in-place edits preserve the user's current manual pick inside a custom selector.
        var existingDefaults: [String: String] = [:]
        for outbound in outbounds {
            if (outbound["type"] as? String)?.lowercased() == "selector",
               let tag = outbound["tag"] as? String,
               let def = outbound["default"] as? String, !def.isEmpty {
                existingDefaults[tag] = def
            }
        }

        // Remove previously projected custom groups.
        outbounds.removeAll { outbound in
            guard let tag = outbound["tag"] as? String,
                  allManagedTags.contains(tag) else { return false }
            let type = (outbound["type"] as? String ?? "").lowercased()
            return groupOutboundTypes.contains(type)
        }

        let orderedGroups = customGroups.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt < $1.createdAt
        }

        var generatedOutbounds: [[String: Any]] = []
        var activeGroupTags: [String] = []
        var unmatchedGroupNames: [String] = []
        var usedTags = Set(outbounds.compactMap { $0["tag"] as? String })

        for group in orderedGroups where group.enabled {
            let tag = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !tag.isEmpty, !reservedTags.contains(tag), !usedTags.contains(tag) else { continue }
            let matched = matchingNodeTags(for: group, in: nodeTags)
            guard !matched.isEmpty else {
                unmatchedGroupNames.append(tag)
                continue
            }

            let outbound: [String: Any]
            switch group.type {
            case .urltest:
                outbound = [
                    "type": "urltest",
                    "tag": tag,
                    "outbounds": matched,
                    "url": urlTestURL,
                    "interval": urlTestInterval,
                    "tolerance": urlTestTolerance,
                    "idle_timeout": "10m",
                    "interrupt_exist_connections": true
                ]
            case .selector:
                let preserved = existingDefaults[tag].flatMap { matched.contains($0) ? $0 : nil }
                outbound = [
                    "type": "selector",
                    "tag": tag,
                    "outbounds": matched,
                    "default": preserved ?? matched[0],
                    "interrupt_exist_connections": true
                ]
            }

            generatedOutbounds.append(outbound)
            activeGroupTags.append(tag)
            usedTags.insert(tag)
        }

        // Insert custom groups right after 节点选择 so 节点选择 always remains the first
        // selector (preserving ProxyModeConfig.preferredProxyTag).
        if !generatedOutbounds.isEmpty {
            if let manualIdx = outbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagManual }) {
                outbounds.insert(contentsOf: generatedOutbounds, at: manualIdx + 1)
            } else if let autoIdx = outbounds.firstIndex(where: { ($0["tag"] as? String) == TungBoxConfig.tagAuto }) {
                outbounds.insert(contentsOf: generatedOutbounds, at: autoIdx + 1)
            } else {
                outbounds.insert(contentsOf: generatedOutbounds, at: 0)
            }
        }

        // Refresh parent selectors (节点选择 and 全局) to include active custom groups
        // right after 自动选择, and strip any removed/disabled/unmatched custom groups.
        for parentTag in [TungBoxConfig.tagManual, TungBoxConfig.tagGlobal] {
            guard let idx = outbounds.firstIndex(where: {
                ($0["tag"] as? String) == parentTag && ($0["type"] as? String)?.lowercased() == "selector"
            }) else { continue }

            var members = (outbounds[idx]["outbounds"] as? [String] ?? [])
                .filter { !allManagedTags.contains($0) }

            let insertIndex = members.firstIndex(of: TungBoxConfig.tagAuto).map { $0 + 1 } ?? 0
            var toInsert: [String] = []
            for tag in activeGroupTags where !members.contains(tag) {
                toInsert.append(tag)
            }
            members.insert(contentsOf: toInsert, at: min(insertIndex, members.count))

            outbounds[idx]["outbounds"] = members
            let currentDefault = outbounds[idx]["default"] as? String
            if let currentDefault, members.contains(currentDefault) {
                outbounds[idx]["default"] = currentDefault
            } else if members.contains(TungBoxConfig.tagAuto) {
                outbounds[idx]["default"] = TungBoxConfig.tagAuto
            } else if let first = members.first {
                outbounds[idx]["default"] = first
            }
        }

        config["outbounds"] = outbounds
        return Projection(
            config: config,
            activeGroupTags: activeGroupTags,
            unmatchedGroupNames: unmatchedGroupNames
        )
    }
}
