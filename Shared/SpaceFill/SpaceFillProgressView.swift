import SwiftUI

/// What an empty Space says when it fills itself.
enum SpaceFillEmptyState: Equatable {
    /// Without numbers until the first item is being checked.
    case checking(SpaceFiller.Progress?)
    case stopped(String)
    case noMatches

    @MainActor
    init?(_ spaceId: String, filler: SpaceFiller) {
        guard filler.store.isActive(spaceId) else { return nil }
        if let progress = filler.progress[spaceId] {
            self = .checking(progress)
        } else if let advice = filler.providerAdvice {
            self = .stopped(advice)
        } else if let problem = filler.problem {
            self = .stopped(problem)
        } else if filler.isWaiting(spaceId) {
            self = .checking(nil)
        } else {
            self = .noMatches
        }
    }

    var title: String {
        switch self {
        case .checking: "Finding what belongs here"
        case .stopped: "Can't fill this Space yet"
        case .noMatches: "Nothing matches yet"
        }
    }

    var subtitle: String? {
        switch self {
        case .checking: nil
        case .stopped(let problem): problem
        case .noMatches: "New items that match appear here by themselves."
        }
    }
}

extension SpaceFiller.Progress {
    var text: String { "Checked \(checked) of \(total)" }
}

struct SpaceFillProgressView: View {
    let progress: SpaceFiller.Progress?

    var body: some View {
        VStack(spacing: 10) {
            if let progress, progress.total > 0 {
                ProgressView(value: Double(min(progress.checked, progress.total)), total: Double(progress.total))
                Text(progress.text)
                    .font(.callout)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .frame(width: 220)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("space-fill-progress")
    }
}

#Preview {
    VStack(spacing: 40) {
        SpaceFillProgressView(progress: nil)
        SpaceFillProgressView(progress: SpaceFiller.Progress(checked: 120, total: 404))
    }
    .padding(40)
}
