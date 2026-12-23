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

    static let companionAutoSuffix = " · 自动选择"

    static func companionAutoTag(for groupTag: String) -> String {
        "\(groupTag)\(companionAutoSuffix)"
    }

    static func isCompanionAutoTag(_ tag: String) -> Bool {
        tag.hasSuffix(companionAutoSuffix)
    }

    static func customGroupTag(fromCompanionAutoTag tag: String) -> String? {
        guard tag.hasSuffix(companionAutoSuffix) else { return nil }
        return String(tag.dropLast(companionAutoSuffix.count))
    }

    static let builtInGroupTags: Set<String> = [
        TungBoxConfig.tagAuto,
        TungBoxConfig.tagFallback,
        TungBoxConfig.tagManual,
        TungBoxConfig.tagGlobal
    ]

    static let reservedTags: Set<String> = [
        TungBoxConfig.tagAuto,
        TungBoxConfig.tagFallback,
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

    struct RenameReferencesResult: Equatable {
        let customRules: [CustomRule]
        let ruleSets: [CustomRuleSet]
        let updatedRuleCount: Int
        let updatedRuleSetCount: Int

        var totalUpdatedCount: Int { updatedRuleCount + updatedRuleSetCount }
    }

    /// Rewrites custom rules and rule sets belonging to `subscriptionID` that reference
    /// any renamed group tag in `renamedTags` (`oldTag -> newTag`).
    static func rewriteReferences(
        renamedTags: [String: String],
        subscriptionID: UUID,
        customRules: [CustomRule],
        ruleSets: [CustomRuleSet]
    ) -> RenameReferencesResult {
        guard !renamedTags.isEmpty else {
            return RenameReferencesResult(
                customRules: customRules,
                ruleSets: ruleSets,
                updatedRuleCount: 0,
                updatedRuleSetCount: 0
            )
        }
        var updatedRuleCount = 0
        let updatedRules = customRules.map { rule -> CustomRule in
            guard rule.subscriptionID == subscriptionID,
                  let replacement = renamedTags[rule.strategy],
                  replacement != rule.strategy else { return rule }
            var copy = rule
            copy.strategy = replacement
            updatedRuleCount += 1
            return copy
        }
        var updatedRuleSetCount = 0
        let updatedRuleSets = ruleSets.map { set -> CustomRuleSet in
            guard set.subscriptionID == subscriptionID,
                  let replacement = renamedTags[set.outbound],
                  replacement != set.outbound else { return set }
            var copy = set
            copy.outbound = replacement
            updatedRuleSetCount += 1
            return copy
        }
        return RenameReferencesResult(
            customRules: updatedRules,
            ruleSets: updatedRuleSets,
            updatedRuleCount: updatedRuleCount,
            updatedRuleSetCount: updatedRuleSetCount
        )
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

    /// Detects whether a single user-entered pattern contains regex syntax (or explicit `/.../` delimiters).
    static func isRegexPattern(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if trimmed.hasPrefix("/"), (trimmed.hasSuffix("/") && trimmed.count >= 2) || (trimmed.hasSuffix("/i") && trimmed.count >= 3) {
            return true
        }
        let markers = ["|", "^", "$", "(?", ".*", ".+", ".?", "[", "]", "\\d", "\\D", "\\w", "\\W", "\\s", "\\S", "\\b", "\\B"]
        if markers.contains(where: { trimmed.contains($0) }) {
            return true
        }
        if trimmed.range(of: #"\{\d+(,\d*)?\}"#, options: .regularExpression) != nil {
            return true
        }
        return false
    }

    /// Strips optional `/.../` or `/.../i` delimiters from a regex pattern.
    static func unwrapRegexPattern(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/"), trimmed.hasSuffix("/i"), trimmed.count >= 3 {
            return String(trimmed.dropFirst().dropLast(2))
        }
        if trimmed.hasPrefix("/"), trimmed.hasSuffix("/"), trimmed.count >= 2 {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    /// Parses include/exclude input with automatic regex awareness.
    /// Lines wrapped in `/.../` or containing `{m,n}` quantifiers are kept intact so
    /// commas inside regex quantifiers are preserved; plain keyword lines split on commas/semicolons.
    static func parseAutoPatterns(_ raw: String) -> [String] {
        let commaSeparators = CharacterSet(charactersIn: ",，;；")
        var seen = Set<String>()
        var result: [String] = []

        for line in raw.components(separatedBy: .newlines) {
            let trimmedLine = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }
            let keepWholeLine = (trimmedLine.hasPrefix("/") && (trimmedLine.hasSuffix("/") || trimmedLine.hasSuffix("/i")))
                || trimmedLine.range(of: #"\{\d+,\d*\}"#, options: .regularExpression) != nil
            if keepWholeLine {
                let key = isRegexPattern(trimmedLine) ? trimmedLine : trimmedLine.lowercased()
                if seen.insert(key).inserted {
                    result.append(trimmedLine)
                }
            } else {
                for piece in trimmedLine.components(separatedBy: commaSeparators) {
                    let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { continue }
                    let key = isRegexPattern(trimmed) ? trimmed : trimmed.lowercased()
                    if seen.insert(key).inserted {
                        result.append(trimmed)
                    }
                }
            }
        }
        return result
    }

    /// Returns true if any include or exclude pattern on `group` uses regex matching.
    static func usesRegexMatching(_ group: CustomNodeGroup) -> Bool {
        if group.useRegex { return true }
        return group.keywords.contains(where: isRegexPattern)
            || group.excludeKeywords.contains(where: isRegexPattern)
    }

    /// Parses include/exclude patterns. In regex mode, commas (e.g. `{1,3}`) are preserved
    /// and patterns are split only by newlines.
    static func parsePatterns(_ raw: String, useRegex: Bool) -> [String] {
        guard useRegex else { return parseAutoPatterns(raw) }
        var seen = Set<String>()
        var result: [String] = []
        for piece in raw.components(separatedBy: .newlines) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    static func compileRegexes(_ patterns: [String]) throws -> [NSRegularExpression] {
        try patterns.map { pattern in
            let body = unwrapRegexPattern(pattern)
            do {
                return try NSRegularExpression(pattern: body, options: [.caseInsensitive])
            } catch {
                throw NSError.user("正则表达式无效「\(pattern)」：\(error.localizedDescription)")
            }
        }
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
        guard !isCompanionAutoTag(trimmedName) else {
            throw NSError.user("节点组名称不能以「\(companionAutoSuffix)」结尾")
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
                throw NSError.user("请填写包含关键词或正则")
            }
            let validExcludes = group.excludeKeywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            let regexIncludes = group.useRegex ? validKeywords : validKeywords.filter(isRegexPattern)
            let regexExcludes = group.useRegex ? validExcludes : validExcludes.filter(isRegexPattern)
            _ = try compileRegexes(regexIncludes)
            _ = try compileRegexes(regexExcludes)
        case .manual:
            let validNodes = group.manualNodes
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !validNodes.isEmpty else {
                throw NSError.user("请至少选择一个节点")
            }
        }
    }

    /// Returns matching physical node tags or throws if regex compilation fails.
    static func matchingNodeTagsOrThrow(for group: CustomNodeGroup, in nodeTags: [String]) throws -> [String] {
        switch group.matchMode {
        case .keyword:
            let rawIncludes = group.keywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            guard !rawIncludes.isEmpty else { return [] }
            let rawExcludes = group.excludeKeywords
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }

            enum Matcher {
                case substring(String)
                case regex(NSRegularExpression)

                func matches(_ tag: String, lowercased: String) -> Bool {
                    switch self {
                    case .substring(let needle):
                        return lowercased.contains(needle)
                    case .regex(let expr):
                        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
                        return expr.firstMatch(in: tag, options: [], range: range) != nil
                    }
                }
            }

            func buildMatchers(_ patterns: [String]) throws -> [Matcher] {
                try patterns.map { pattern in
                    if group.useRegex || isRegexPattern(pattern) {
                        let expr = try compileRegexes([pattern])[0]
                        return .regex(expr)
                    }
                    return .substring(pattern.lowercased())
                }
            }

            let includeMatchers = try buildMatchers(rawIncludes)
            let excludeMatchers = try buildMatchers(rawExcludes)
            return nodeTags.filter { tag in
                let lower = tag.lowercased()
                let hitInclude = includeMatchers.contains { $0.matches(tag, lowercased: lower) }
                guard hitInclude else { return false }
                let hitExclude = excludeMatchers.contains { $0.matches(tag, lowercased: lower) }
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

    /// Returns the physical node tags from `nodeTags` that match `group`,
    /// preserving the subscription's node order (for keyword mode) or manual order.
    static func matchingNodeTags(for group: CustomNodeGroup, in nodeTags: [String]) -> [String] {
        (try? matchingNodeTagsOrThrow(for: group, in: nodeTags)) ?? []
    }

    /// Returns true if any enabled custom group still uses the legacy urltest-only
    /// projection (instead of a selector paired with its companion auto-select urltest).
    static func needsSelectorMigration(config: [String: Any], customGroups: [CustomNodeGroup]) -> Bool {
        let outbounds = config["outbounds"] as? [[String: Any]] ?? []
        let outboundByTag = Dictionary(
            outbounds.compactMap { outbound -> (String, [String: Any])? in
                guard let tag = outbound["tag"] as? String else { return nil }
                return (tag, outbound)
            },
            uniquingKeysWith: { first, _ in first }
        )
        for group in customGroups where group.enabled {
            if group.type != .selector { return true }
            let tag = group.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let outbound = outboundByTag[tag] else { continue }
            let type = (outbound["type"] as? String ?? "").lowercased()
            if type != "selector" { return true }
            let autoTag = companionAutoTag(for: tag)
            let members = outbound["outbounds"] as? [String] ?? []
            if !members.contains(autoTag) || outboundByTag[autoTag] == nil { return true }
        }
        return false
    }

    /// Projects enabled, non-empty custom node groups into `config["outbounds"]`
    /// as Selector groups with an embedded companion `urltest` ("自动选择") member,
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
        renamedTags: [String: String] = [:],
        urlTestURL: String = TungBoxConfig.urlTestURL,
        urlTestInterval: String = TungBoxConfig.urlTestIntervalString,
        urlTestTolerance: Int = TungBoxConfig.urlTestTolerance
    ) -> Projection {
        var config = config
        var outbounds = config["outbounds"] as? [[String: Any]] ?? []
        let nodeTags = physicalNodeTags(in: config)

        let baseManagedTags = managedTags
            .union(renamedTags.keys)
            .union(customGroups.map(\.name))
            .subtracting(builtInGroupTags)
        let allManagedTags = baseManagedTags.union(baseManagedTags.map { companionAutoTag(for: $0) })

        // Capture existing selector defaults before stripping old custom groups so
        // in-place edits and renames preserve the user's current manual pick inside a custom selector.
        var existingDefaults: [String: String] = [:]
        for outbound in outbounds {
            if (outbound["type"] as? String)?.lowercased() == "selector",
               let tag = outbound["tag"] as? String,
               let def = outbound["default"] as? String, !def.isEmpty {
                existingDefaults[tag] = def
            }
        }
        for (oldTag, newTag) in renamedTags {
            if existingDefaults[newTag] == nil, let oldDefault = existingDefaults[oldTag] {
                let oldAuto = companionAutoTag(for: oldTag)
                existingDefaults[newTag] = (oldDefault == oldAuto) ? companionAutoTag(for: newTag) : oldDefault
            }
        }

        // Remove previously projected custom groups and their companion urltest outbounds.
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
            guard !tag.isEmpty, !reservedTags.contains(tag), !isCompanionAutoTag(tag), !usedTags.contains(tag) else { continue }
            let matched = matchingNodeTags(for: group, in: nodeTags)
            guard !matched.isEmpty else {
                unmatchedGroupNames.append(tag)
                continue
            }

            let autoTag = companionAutoTag(for: tag)
            let includeAuto = !usedTags.contains(autoTag)
            let selectorMembers = includeAuto ? ([autoTag] + matched) : matched
            let preserved = existingDefaults[tag].flatMap { selectorMembers.contains($0) ? $0 : nil }
            let defaultPick = preserved ?? (includeAuto ? autoTag : matched[0])

            let selectorOutbound: [String: Any] = [
                "type": "selector",
                "tag": tag,
                "outbounds": selectorMembers,
                "default": defaultPick,
                "interrupt_exist_connections": true
            ]
            generatedOutbounds.append(selectorOutbound)
            usedTags.insert(tag)

            if includeAuto {
                let autoOutbound: [String: Any] = [
                    "type": "urltest",
                    "tag": autoTag,
                    "outbounds": matched,
                    "url": urlTestURL,
                    "interval": urlTestInterval,
                    "tolerance": urlTestTolerance,
                    "idle_timeout": "10m",
                    "interrupt_exist_connections": true
                ]
                generatedOutbounds.append(autoOutbound)
                usedTags.insert(autoTag)
            }

            activeGroupTags.append(tag)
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

            let insertIndex = members.firstIndex(of: TungBoxConfig.tagFallback).map { $0 + 1 }
                ?? members.firstIndex(of: TungBoxConfig.tagAuto).map { $0 + 1 }
                ?? 0
            var toInsert: [String] = []
            for tag in activeGroupTags where !members.contains(tag) {
                toInsert.append(tag)
            }
            members.insert(contentsOf: toInsert, at: min(insertIndex, members.count))

            outbounds[idx]["outbounds"] = members
            let rawDefault = outbounds[idx]["default"] as? String
            let currentDefault = rawDefault.map { renamedTags[$0] ?? $0 }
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
