import CryptoKit
import Foundation
import Vision

enum VideoMode: String, CaseIterable, Sendable {
    case local, balanced, detailed

    @TaskLocal static var approvedIDs: Set<String> = []
    static func effective(for id: String) -> Self {
        let mode = Self(rawValue: UserDefaults.standard.string(forKey: "videoMode") ?? "") ?? .balanced
        return mode == .detailed && !approvedIDs.contains(id) ? .local : mode
    }

    var requestLimit: Int {
        switch self {
        case .local: 0
        case .balanced: 4
        case .detailed: 16
        }
    }
}

struct VideoAllowance: Sendable {
    let estimate: Int
    let video: Int
    let monthly: Int

    static var current: Self {
        func cents(_ key: String, _ fallback: Int) -> Int {
            min(100_000, max(0, UserDefaults.standard.object(forKey: key) as? Int ?? fallback))
        }
        return Self(estimate: max(1, cents("videoEstimate", 2)), video: cents("videoLimit", 32),
                    monthly: cents("videoMonthly", 200))
    }

    func maximum(_ mode: VideoMode) -> Int {
        min(mode.requestLimit, min(video, monthly) / estimate)
    }
}

struct VideoCharge: Sendable {
    @TaskLocal static var current: Self?
    let fingerprint: String
    let mode: VideoMode

    struct Ledger: Codable {
        var month = ""
        var spent = 0
        var costs = [String: Int]()
        var attempts = [String: Int]()

        mutating func reserve(_ charge: VideoCharge, month: String, allowance: VideoAllowance) -> Bool {
            if self.month != month {
                self.month = month
                spent = 0
            }
            let key = charge.fingerprint
            guard attempts[key, default: 0] < charge.mode.requestLimit,
                  costs[key, default: 0] + allowance.estimate <= allowance.video,
                  spent + allowance.estimate <= allowance.monthly else { return false }
            attempts[key, default: 0] += 1
            costs[key, default: 0] += allowance.estimate
            spent += allowance.estimate
            return true
        }

        mutating func release(_ charge: VideoCharge, month: String, allowance: VideoAllowance) {
            let key = charge.fingerprint
            attempts[key] = max(0, attempts[key, default: 0] - 1)
            costs[key] = max(0, costs[key, default: 0] - allowance.estimate)
            if self.month == month { spent = max(0, spent - allowance.estimate) }
        }
    }

    enum Limit: Error { case exhausted }

    // Persist before dispatch. Timeouts and malformed responses may still be billed.
    @MainActor func reserve() throws {
        try Task.checkCancellation()
        let selected = VideoMode(rawValue: UserDefaults.standard.string(forKey: "videoMode") ?? "") ?? .balanced
        guard selected == mode else { throw Limit.exhausted }
        try Self.updateLedger { ledger, month in
            guard ledger.reserve(self, month: month, allowance: .current) else { throw Limit.exhausted }
        }
    }

    /// Give back an attempt that never reached the provider.
    @MainActor func release(after error: Error) {
        let neverSent: Set<URLError.Code> = [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
        guard let code = (error as? URLError)?.code, neverSent.contains(code) else { return }
        try? Self.updateLedger { ledger, month in
            ledger.release(self, month: month, allowance: .current)
        }
    }

    @MainActor private static func updateLedger(_ change: (inout Ledger, String) throws -> Void) throws {
        let root = AutomationEnvironment.isEnabled ? AutomationEnvironment.rootURL : URL.applicationSupportDirectory
        let folder = root.appendingPathComponent("Snapwell/VideoBudget")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("requests.json")
        var ledger: Ledger
        do {
            ledger = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url))
        } catch CocoaError.fileReadNoSuchFile {
            ledger = Ledger()
        }
        try change(&ledger, String(Date.now.ISO8601Format().prefix(7)))
        try JSONEncoder().encode(ledger).write(to: url, options: .atomic)
    }
}

struct VideoLabel: Codable {
    let title: String
    let detail: String
    let patterns: [PatternTag]
}

struct VideoCheckpoint {
    let directory: URL
    let fingerprint: String

    init(url: URL, provider: String, model: String, guidance: String, context: String?) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let block = try file.read(upToCount: 1 << 20), !block.isEmpty {
            try Task.checkCancellation()
            hash.update(data: block)
        }
        fingerprint = hash.finalize().map { String(format: "%02x", $0) }.joined()
        let config = try JSONEncoder().encode(["v1", fingerprint, provider, model, guidance, context ?? ""])
        let key = SHA256.hash(data: config).map { String(format: "%02x", $0) }.joined()
        let root = AutomationEnvironment.isEnabled ? AutomationEnvironment.rootURL : URL.cachesDirectory
        directory = root.appendingPathComponent("Snapwell/VideoLabels/" + key)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func url(for section: VideoSampler.Section) -> URL {
        directory.appendingPathComponent(section.samples.map { String($0.bitPattern) }.joined(separator: "-") + ".json")
    }

    func read(_ section: VideoSampler.Section) -> VideoLabel? {
        guard let data = try? Data(contentsOf: url(for: section)) else { return nil }
        return try? JSONDecoder().decode(VideoLabel.self, from: data)
    }

    func save(_ label: VideoLabel, for section: VideoSampler.Section) throws {
        try JSONEncoder().encode(label).write(to: url(for: section), options: .atomic)
    }
}

extension VideoSampler {
    static func recognizedLines(_ image: CGImage) -> [String] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
        } catch { return [] }
        var seen = Set<String>()
        return (request.results ?? []).compactMap { observation -> String? in
            guard let match = observation.topCandidates(1).first, match.confidence >= 0.4 else { return nil }
            let line = match.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.count >= 2, seen.insert(line.lowercased()).inserted else { return nil }
            return String(line.prefix(90))
        }.prefix(24).map { $0 }
    }
}
