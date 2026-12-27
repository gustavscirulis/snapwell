import Foundation

/// What the description sheet says below the text.
enum SpaceFillStatus: Equatable {
    case downloading
    case needsProvider(String)
    case checking(Int, Int)
    case failed(String)
    case added(Int)
    case none

    @MainActor
    init(_ space: Space, filler: SpaceFiller, providerAdvice: String?) {
        if !filler.store.readable.contains(space.id) {
            self = .downloading
        } else if let progress = filler.progress[space.id] {
            self = .checking(progress.checked, progress.total)
        } else if let providerAdvice {
            self = .needsProvider(providerAdvice)
        } else if !filler.store.isActive(space.id) {
            self = .none
        } else if let problem = filler.problem {
            self = .failed(problem)
        } else {
            self = .added(filler.addedCount(in: space))
        }
    }

    var text: String? {
        switch self {
        case .downloading: "Waiting for iCloud…"
        case .needsProvider(let advice): advice
        case .checking(let checked, let total): "Checking \(checked) of \(total)…"
        case .failed(let problem): problem
        case .added(let count): count == 0 ? "Nothing added yet" : "\(count) added automatically"
        case .none: nil
        }
    }
}
