import SwiftUI

/// A short tour of version 2.0 for people who update to it.
struct WhatsNewView: View {
    private let pages = WhatsNewPage.all
    @State private var index = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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
                VStack(alignment: .leading, spacing: 24) {
                    Color.clear
                        .frame(height: pictureHeight(in: geo.size))
                        .overlay {
                            Image(page.image)
                                .resizable()
                                .scaledToFill()
                        }
                        .clipped()
                        .accessibilityElement()
                        .accessibilityAddTraits(.isImage)
                        .accessibilityLabel(page.imageDescription)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("What’s New in Snapwell 2")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Color.snapMutedForeground)
                        Text(page.title)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(Color.snapForeground)
                            .accessibilityAddTraits(.isHeader)
                        Text(page.text)
                            .font(.body)
                            .foregroundStyle(Color.snapMutedForeground)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    /// As tall as the picture, unless the text needs the room. iPad has its own, wider pictures.
    private func pictureHeight(in size: CGSize) -> CGFloat {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let natural = size.width * (isPad ? 960.0 / 1408 : 1230.0 / 1200)
        return min(natural, size.height * (dynamicTypeSize.isAccessibilitySize ? 0.3 : 0.62))
    }
}

#Preview {
    Color.snapBackground
        .sheet(isPresented: .constant(true)) { WhatsNewView() }
}
