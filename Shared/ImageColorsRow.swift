import SwiftUI

/// The main colours of an item as small dots in its record. Takes no space until they are known.
struct ImageColorsRow: View {
    let itemID: String
    let thumbnail: URL?

    @State private var colors: [PaletteColor] = []
    @State private var hovered: PaletteColor?
    @State private var copied: String?
    @State private var copies = 0

    private struct Request: Equatable {
        let itemID: String
        let revision: Int
    }

    #if os(macOS)
    private let font = Font.system(size: 12)
    private let codeFont = Font.system(size: 12, design: .monospaced)
    private let dotSize: CGFloat = 12
    private let dotSpacing: CGFloat = 7
    private let rowPadding: CGFloat = 15
    #else
    private let font = Font.footnote
    private let codeFont = Font.footnote.monospaced()
    private let dotSize: CGFloat = 16
    private let dotSpacing: CGFloat = 14
    private let rowPadding: CGFloat = 13
    #endif

    var body: some View {
        // The container stays in place while empty, so that its task runs.
        VStack(spacing: 0) {
            if !colors.isEmpty {
                HStack(spacing: 12) {
                    label
                    Spacer(minLength: 0)
                    dots
                }
                .font(font)
                .padding(.vertical, rowPadding)
                .overlay(alignment: .bottom) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.1))
                        .frame(height: 1)
                }
            }
        }
        .task(id: Request(itemID: itemID, revision: ImagePalettes.shared.revision)) {
            guard let thumbnail else { return }
            let palette = await ImagePalettes.shared.palette(for: itemID, thumbnail: thumbnail)
            if !Task.isCancelled { colors = palette?.colors ?? [] }
        }
        .task(id: copies) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { copied = nil }
        }
    }

    @ViewBuilder
    private var label: some View {
        if let copied {
            Text(copied)
                .lineLimit(1)
        } else if let hovered {
            Text(hovered.hex)
                .font(codeFont)
                .lineLimit(1)
        } else {
            Text("Colors")
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(colors, id: \.hex) { color in
                Button {
                    copy(color.hex, message: "Copied \(color.hex)")
                } label: {
                    PaletteDot(color: color, size: dotSize)
                        .padding(.horizontal, dotSpacing / 2)
                        .padding(.vertical, rowPadding)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { isInside in
                    if isInside {
                        hovered = color
                    } else if hovered == color {
                        hovered = nil
                    }
                }
                .contextMenu { menu(for: color) }
                .accessibilityLabel("Color \(color.hex)")
                .accessibilityHint("Copies the color code")
            }
        }
        // The dots line up with the values above, and their click areas fill the row.
        .padding(.horizontal, -dotSpacing / 2)
        .padding(.vertical, -rowPadding)
    }

    @ViewBuilder
    private func menu(for color: PaletteColor) -> some View {
        ForEach([color.hex, color.rgb, color.hsl], id: \.self) { code in
            Button("Copy \(code)") { copy(code, message: "Copied") }
        }
        Divider()
        Button("Copy All Colors") { copy(colors.map(\.hex).joined(separator: "\n"), message: "Copied") }
    }

    private func copy(_ text: String, message: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
        copied = message
        copies += 1
        AccessibilityNotification.Announcement("Copied").post()
    }
}

struct PaletteDot: View {
    let color: PaletteColor
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(color.swiftUIColor)
            // Keeps black and white visible on a background of the same colour.
            .overlay { Circle().strokeBorder(Color.primary.opacity(0.2), lineWidth: 0.5) }
            .frame(width: size, height: size)
    }
}

extension PaletteColor {
    var swiftUIColor: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}
