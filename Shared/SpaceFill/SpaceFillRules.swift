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
        /// A person put it in the Space, so Snapwell never takes it out.
        case kept
        /// A person took it out of the Space, so Snapwell never puts it back.
        case removed
    }

    var status: Status
    /// The wording that `added` and `noMatch` were decided for.
    var revision: String?
    var at: TimeInterval

    var isDecision: Bool { status == .added || status == .noMatch }
}

struct SpaceFillRecord: Equatable, Sendable {
    var rule = SpaceFillRule()
    var entries: [String: SpaceFillEntry] = [:]

    /// The latest change to the rule and to each item wins. `first` wins a tie.
    static func newest(_ first: SpaceFillRecord, _ second: SpaceFillRecord) -> SpaceFillRecord {
        SpaceFillRecord(
            rule: second.rule.editedAt > first.rule.editedAt ? second.rule : first.rule,
            entries: first.entries.merging(second.entries, uniquingKeysWith: newest)
        )
    }

    static func newest(_ first: SpaceFillEntry, _ second: SpaceFillEntry) -> SpaceFillEntry {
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
                return SpaceFillEntry(status: status, revision: item["rule"] as? String, at: at)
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
            items[id] = item
        }
        json["items"] = items
        return try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
    }
}

/// Notices what people change by hand in one Space. It works from the membership itself, so it also
/// sees edits from other devices, older versions and AI apps.
///
/// An item's own file and the Space's rule file arrive from other devices in any order, so a
/// difference only counts once it has lasted for a while.
struct SpaceFillObserver {
    /// Long enough for a sync to finish adding items to a Space it has just added.
    static let settlingPeriod: TimeInterval = 30

    private struct Difference {
        let status: SpaceFillEntry.Status
        let since: TimeInterval
        let period: TimeInterval
    }

    /// Items seen in the Space without Snapwell having added them.
    private var seenMembers: Set<String> = []
    private var differences: [String: Difference] = [:]

    /// Items that shouldn't be checked until it's clear whether a person changed them.
    var undecided: Set<String> { Set(differences.keys) }

    var nextDate: Date? {
        differences.values.map { Date(timeIntervalSince1970: $0.since + $0.period) }.min()
    }

    /// Returns the changes that have lasted long enough to record.
    mutating func notice(
        _ items: [SpaceFillPlan.Item], entries: [String: SpaceFillEntry], now: Date
    ) -> [String: SpaceFillEntry] {
        let time = now.timeIntervalSince1970
        var current: [String: Difference] = [:]
        var changes: [String: SpaceFillEntry] = [:]
        for item in items {
            let entry = entries[item.id]
            let status: SpaceFillEntry.Status
            var period = SpaceFillPlan.otherDeviceGracePeriod
            switch (entry?.status, item.isMember) {
            case (nil, true), (.noMatch, true), (.removed, true):
                seenMembers.insert(item.id)
                status = .kept
            case (nil, false), (.noMatch, false):
                guard seenMembers.contains(item.id) else { continue }
                status = .removed
                period = Self.settlingPeriod
            case (.added, false), (.kept, false):
                status = .removed
            case (.added, true), (.kept, true), (.removed, false):
                seenMembers.remove(item.id)
                continue
            }
            let previous = differences[item.id]
            let since = previous?.status == status ? previous?.since ?? time : time
            if time - since >= period {
                changes[item.id] = SpaceFillEntry(status: status, at: max(time, (entry?.at ?? 0) + 0.001))
                seenMembers.remove(item.id)
            } else {
                current[item.id] = Difference(status: status, since: since, period: period)
            }
        }
        differences = current
        return changes
    }
}

/// Decides which items to check. Has no side effects.
enum SpaceFillPlan {
    /// How long the device that analyzed an item or changed a rule gets to do the work itself, and
    /// how long files from one change can take to arrive.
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
        case .noMatch:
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
