import CryptoKit
import Foundation

/// What a person said belongs in a Space, and whether Snapwell fills it.
struct SpaceFillRule: Equatable, Sendable {
    var text = ""
    var isOn = false
    var editedAt: TimeInterval = 0

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isActive: Bool { isOn && !trimmedText.isEmpty }

    /// Identifies the wording a decision was made for. The same wording always gives the same value.
    var revision: String {
        SHA256.hash(data: Data(trimmedText.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}

/// What is known about one item in a Space that fills itself.
struct SpaceFillEntry: Equatable, Sendable {
    enum Status: String, Sendable {
        /// Snapwell put it in the Space.
        case added
        /// It didn't fit the description.
        case noMatch
        /// The AI said yes, but it had too little in common with the other items, or wasn't compared yet.
        case possible
        /// A person put it in the Space, so Snapwell never takes it out.
        case kept
        /// A person took it out of the Space, so Snapwell never puts it back.
        case removed
    }

    var status: Status
    /// The wording a decision was made for.
    var revision: String?
    var at: TimeInterval
    /// An `added` item from an earlier description that is still to be compared for the current one.
    var isUncompared = false

    /// Made by Snapwell, not by a person.
    var isDecision: Bool { status == .added || status == .noMatch || status == .possible }
}

struct SpaceFillRecord: Equatable, Sendable {
    var rule = SpaceFillRule()
    var entries: [String: SpaceFillEntry] = [:]

    /// The latest change to the rule and to each item wins. `first` wins a tie.
    /// A person's choice always wins over a decision, also a later one from a device that didn't know of it.
    static func newest(_ first: SpaceFillRecord, _ second: SpaceFillRecord) -> SpaceFillRecord {
        SpaceFillRecord(
            rule: second.rule.editedAt > first.rule.editedAt ? second.rule : first.rule,
            entries: first.entries.merging(second.entries, uniquingKeysWith: newest)
        )
    }

    static func newest(_ first: SpaceFillEntry, _ second: SpaceFillEntry) -> SpaceFillEntry {
        if first.isDecision != second.isDecision { return first.isDecision ? second : first }
        return second.at > first.at ? second : first
    }
}

/// `space-rules/{spaceId}.json`. Like canvas layouts, rules stay out of `spaces.json`, because Mac
/// versions up to 1.1.4 rewrite that file without the fields they don't know.
enum SpaceFillFile {
    static func decode(_ data: Data) -> SpaceFillRecord? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [String: [String: Any]] else { return nil }
        return SpaceFillRecord(
            rule: SpaceFillRule(
                text: json["text"] as? String ?? "", isOn: json["isOn"] as? Bool ?? false,
                editedAt: json["editedAt"] as? Double ?? 0
            ),
            entries: items.compactMapValues { item in
                guard let status = (item["status"] as? String).flatMap(SpaceFillEntry.Status.init(rawValue:)),
                      let at = item["at"] as? Double else { return nil }
                return SpaceFillEntry(
                    status: status, revision: item["rule"] as? String, at: at,
                    isUncompared: item["uncompared"] as? Bool ?? false
                )
            }
        )
    }

    /// Adds what is newer than `data`, and keeps everything else in it.
    static func merging(_ record: SpaceFillRecord, into data: Data?) throws -> Data {
        var json: [String: Any] = ["version": 1]
        var saved = SpaceFillRecord()
        if let data {
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let decoded = decode(data) else { throw CocoaError(.fileReadCorruptFile) }
            json = existing
            saved = decoded
        }
        let merged = SpaceFillRecord.newest(saved, record)
        json["text"] = merged.rule.text
        json["isOn"] = merged.rule.isOn
        json["editedAt"] = merged.rule.editedAt
        var items = json["items"] as? [String: [String: Any]] ?? [:]
        for (id, entry) in merged.entries where entry != saved.entries[id] {
            var item = items[id] ?? [:]
            item["status"] = entry.status.rawValue
            item["rule"] = entry.revision
            item["at"] = entry.at
            item["uncompared"] = entry.isUncompared ? true : nil
            items[id] = item
        }
        json["items"] = items
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
}

/// Decides which items to check. Has no side effects.
enum SpaceFillPlan {
    /// How long the device that analyzed an item or changed a rule gets to do the work itself.
    static let otherDeviceGracePeriod: TimeInterval = 600

    struct Item: Equatable, Sendable {
        let id: String
        let isMember: Bool
        /// Nil until the item is analyzed.
        let analyzedAt: Date?
    }

    /// Whether the AI should compare the item with the rule. People's own choices are never checked.
    static func needsCheck(_ item: Item, entry: SpaceFillEntry?, revision: String) -> Bool {
        guard let analyzedAt = item.analyzedAt else { return false }
        switch entry?.status {
        case nil:
            return !item.isMember
        case .added:
            return item.isMember && entry?.revision != revision
        case .noMatch, .possible:
            // A later analysis can say more about the item. Files store whole seconds.
            return !item.isMember
                && (entry?.revision != revision || analyzedAt.timeIntervalSince1970 > (entry?.at ?? 0) + 1)
        case .kept, .removed:
            return false
        }
    }

    /// When this device may check an item that another device is expected to check. In the past or
    /// `now` means it may do so already.
    static func dueDate(
        for item: Item, rule: SpaceFillRule, lastDecisionElsewhere: TimeInterval?, now: Date
    ) -> Date {
        let latest = max(
            item.analyzedAt?.timeIntervalSince1970 ?? 0, rule.editedAt, lastDecisionElsewhere ?? 0
        )
        // A clock that is far ahead must not hold the work back.
        guard latest < now.timeIntervalSince1970 + otherDeviceGracePeriod else { return now }
        return Date(timeIntervalSince1970: latest + otherDeviceGracePeriod)
    }
}
