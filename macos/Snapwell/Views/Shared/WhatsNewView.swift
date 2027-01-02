import SwiftUI

/// A short tour of version 2.0 for people who update to it.
struct WhatsNewView: View {
    private let pages = WhatsNewPage.all
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLast: Bool { index == pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            page(pages[index])
                .id(index)
                .transition(.opacity)
            controls
        }
        .frame(width: 640)
        .presentationBackground(Color.snapCard)
        // The pictures are dark, so the tour is too, in every appearance.
        .preferredColorScheme(.dark)
    }

    private func page(_ page: WhatsNewPage) -> some View {
        VStack(spacing: 0) {
            Image(page.image)
                .resizable()
                .frame(width: 640, height: 380)
                .accessibilityLabel(page.imageDescription)

            VStack(spacing: 6) {
                Text("What’s New in Snapwell 2")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(Color.snapMutedForeground)
                Text(page.title)
                    .font(.title.weight(.semibold))
                    .foregroundStyle(Color.snapForeground)
                    .accessibilityAddTraits(.isHeader)
                Text(page.text)
                    .font(.body)
                    .foregroundStyle(Color.snapMutedForeground)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .frame(width: 440, height: 124, alignment: .top)
            .padding(.top, 22)
        }
    }

    private var controls: some View {
        ZStack {
            WhatsNewPageDots(count: pages.count, current: index)
            HStack {
                // The last page has Done instead. Escape still closes it there.
                Button("Skip") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .opacity(isLast ? 0 : 1)
                    .accessibilityHidden(isLast)
                Spacer()
                if index > 0 {
                    Button("Back") { show(index - 1) }
                }
                Button(isLast ? "Done" : "Continue") {
                    if isLast { dismiss() } else { show(index + 1) }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
        }
        .padding([.horizontal, .bottom], 20)
    }

    private func show(_ newIndex: Int) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { index = newIndex }
    }
}

/// Opens the tour once over the library, in one window only.
struct WhatsNewSheet: ViewModifier {
    @State private var isPresented = false

    func body(content: Content) -> some View {
        content
            .task {
                let store = WhatsNewStore()
                guard store.isPending else { return }
                // The library appears first, so that the tour has something to introduce.
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, store.isPending else { return }
                store.markShown()
                isPresented = true
            }
            .sheet(isPresented: $isPresented) { WhatsNewView() }
    }
}

#Preview {
    WhatsNewView()
}
