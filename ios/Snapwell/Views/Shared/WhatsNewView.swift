import SwiftUI

/// A short tour of version 2.0 for people who update to it.
struct WhatsNewView: View {
    private let pages = WhatsNewPage.all
    @State private var index = 0
    @State private var confetti = Confetti()
    @State private var label = CGRect.zero
    @State private var title = CGRect.zero
    /// The tallest text, so that every picture leaves room for it and has the same height.
    @State private var textHeight: CGFloat = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isLast: Bool { index == pages.count - 1 }

    var body: some View {
        VStack(spacing: 20) {
            TabView(selection: $index) {
                ForEach(Array(pages.enumerated()), id: \.element.id) { offset, page in
                    pageView(page).tag(offset)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            WhatsNewPageDots(count: pages.count, current: index)

            VStack(spacing: 4) {
                Button {
                    if isLast {
                        dismiss()
                    } else {
                        withAnimation(reduceMotion ? nil : .default) { index += 1 }
                    }
                } label: {
                    Text(isLast ? "Done" : "Continue")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .tint(Color.snapForeground)
                .foregroundStyle(Color.snapBackground)

                // Keeps its place on the last page, so that Done is where Continue was.
                Button("Skip") { dismiss() }
                    .buttonStyle(NudgeSecondaryButtonStyle())
                    .opacity(isLast ? 0 : 1)
                    .disabled(isLast)
                    .accessibilityHidden(isLast)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Color.snapCard)
        // The pictures are dark, so the tour is too, in every appearance.
        .preferredColorScheme(.dark)
    }

    private func pageView(_ page: WhatsNewPage) -> some View {
        GeometryReader { geo in
            ScrollView {
                if page == pages[0] {
                    pageContent(page, in: geo.size)
                        .modifier(WhatsNewConfetti(
                            confetti: confetti, title: page.title, label: label, titleFrame: title))
                } else {
                    pageContent(page, in: geo.size)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func pageContent(_ page: WhatsNewPage, in size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            Color.clear
                .frame(height: pictureHeight(in: size))
                .overlay(alignment: page.anchor) {
                    Image(page.image)
                        .resizable()
                        .scaledToFill()
                }
                .clipped()
                .accessibilityElement()
                .accessibilityAddTraits(.isImage)
                .accessibilityLabel(page.imageDescription)

            VStack(alignment: .leading, spacing: 8) {
                WhatsNewLabel()
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(WhatsNewConfetti.space))
                    } action: { if page == pages[0] { label = $0 } }
                    .padding(.bottom, 6)
                WhatsNewTitle(text: page.title)
                    .foregroundStyle(Color.snapForeground)
                    .accessibilityAddTraits(.isHeader)
                    .onGeometryChange(for: CGRect.self) {
                        $0.frame(in: .named(WhatsNewConfetti.space))
                    } action: { if page == pages[0] { title = $0 } }
                Text(page.text)
                    .font(.body)
                    .foregroundStyle(Color.snapMutedForeground)
            }
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: {
                textHeight = max(textHeight, $0)
            }
            .padding(.horizontal, 24)
        }
    }

    /// As tall as the picture, unless the text needs the room. iPad has its own, wider pictures.
    private func pictureHeight(in size: CGSize) -> CGFloat {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let natural = size.width * (isPad ? 960.0 / 1408 : 1230.0 / 1200)
        return max(0, min(natural, max(size.height * 0.3, size.height - textHeight - 24)))
    }
}

#Preview {
    Color.snapBackground
        .sheet(isPresented: .constant(true)) { WhatsNewView() }
}
