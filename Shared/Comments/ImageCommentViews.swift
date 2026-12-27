import SwiftUI

private enum CommentMetrics {
    static let pin: CGFloat = 25
    static let bubbleWidth: CGFloat = 272
    static let margin: CGFloat = 12
    #if os(macOS)
    static let pinTarget: CGFloat = 32
    static let button: CGFloat = 26
    static let editorRow: CGFloat = 30
    #else
    static let pinTarget: CGFloat = 44
    static let button: CGFloat = 44
    static let editorRow: CGFloat = 32
    #endif
}

private enum CommentColor {
    #if os(macOS)
    static let active = Color.accentColor
    #else
    // The app's tint is almost white in dark mode, like the other pins and a white arrow.
    static let active = Color.blue
    #endif
}

private enum CommentMotion {
    static func spring(reduced: Bool) -> Animation {
        reduced ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.75)
    }

    /// Fades in where it is, growing a little out of the pin beside it.
    static func appear(from anchor: UnitPoint, reduced: Bool) -> AnyTransition {
        let transition: AnyTransition = reduced ? .opacity : .scale(scale: 0.96, anchor: anchor).combined(with: .opacity)
        return transition.animation(.easeOut(duration: 0.15))
    }
}

// MARK: - Glass

/// Liquid Glass where there is some, with enough tint to read text over any image.
private struct CommentGlass: ViewModifier {
    let cornerRadius: CGFloat
    var tint = 0.5
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        #if compiler(>=6.3)
        if #available(macOS 26, iOS 26, *) {
            content
                .background((colorScheme == .dark ? Color.black : .white).opacity(tint), in: shape)
                .glassEffect(.regular, in: shape)
        } else {
            material(content, in: shape)
        }
        #else
        material(content, in: shape)
        #endif
    }

    private func material(_ content: Content, in shape: RoundedRectangle) -> some View {
        content
            .background(.regularMaterial, in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.1)) }
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}

// MARK: - Pins

/// The place of the active pin, for the bubble beside it.
struct ActiveCommentPinKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}

/// The comments on an image. Goes over the image at its displayed size, so that pins follow
/// zoom and pan but don't grow.
struct ImageCommentPins: View {
    let session: ImageCommentSession
    let itemId: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(macOS)
    @Environment(\.accessibilityVoiceOverEnabled) private var isVoiceOverOn
    @State private var hoveredID: String?
    #endif
    @State private var hasAppeared = false

    var body: some View {
        let comments = session.showsPins ? session.comments(on: itemId) : []
        let active = comments.first { $0.id == session.activeID }
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                #if os(macOS)
                if session.isPlacing { placingLayer(size: geometry.size) }
                #endif
                ForEach(comments) { comment in
                    let frame = pinFrame(of: comment, in: geometry.size)
                    pin(comment)
                        .position(x: frame.midX, y: frame.midY)
                        // A positioned pin is as large as the image, so it has to grow from its spot
                        // and not from a corner.
                        .transition(
                            reduceMotion ? .opacity
                                : .scale(scale: 0.4, anchor: UnitPoint(x: comment.x, y: comment.y))
                                    .combined(with: .offset(y: -18)).combined(with: .opacity)
                        )
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            // Where the pin ends up. Its own bounds move while it appears, and the bubble would follow.
            .anchorPreference(
                key: ActiveCommentPinKey.self, value: .rect(active.map { pinFrame(of: $0, in: geometry.size) } ?? .zero)
            ) { active == nil ? nil : $0 }
        }
        .animation(CommentMotion.spring(reduced: reduceMotion), value: comments.map(\.id))
        .animation(CommentMotion.spring(reduced: reduceMotion), value: session.activeID)
        .opacity(hasAppeared ? 1 : 0)
        .onAppear {
            withAnimation(.easeOut(duration: 0.18)) { hasAppeared = true }
        }
        .task {
            // iCloud doesn't say when another device adds a comment.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await session.store.refresh()
                session.retryUnsaved()
            }
        }
    }

    /// The sharp corner at the bottom left touches the spot.
    private func pinFrame(of comment: ImageComment, in size: CGSize) -> CGRect {
        CGRect(
            x: comment.x * size.width, y: comment.y * size.height - CommentMetrics.pin,
            width: CommentMetrics.pin, height: CommentMetrics.pin
        )
    }

    /// On the Mac, pins show while the pointer is over the image.
    private func isShown(_ comment: ImageComment) -> Bool {
        #if os(macOS)
        session.isPointerOnImage || hoveredID != nil || session.isPlacing || isVoiceOverOn
            || session.activeID == comment.id
        #else
        true
        #endif
    }

    /// On the Mac, a pin is a faded outline until the pointer is on it.
    private func isSolid(_ comment: ImageComment) -> Bool {
        #if os(macOS)
        session.activeID == comment.id || hoveredID == comment.id
        #else
        true
        #endif
    }

    #if os(macOS)
    private func placingLayer(size: CGSize) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard size.width > 0, size.height > 0 else { return }
                session.add(at: CGPoint(x: location.x / size.width, y: location.y / size.height), itemId: itemId)
            }
            .pointerStyle(.rectSelection)
    }
    #endif

    private func pin(_ comment: ImageComment) -> some View {
        let isActive = session.activeID == comment.id
        let isShown = isShown(comment)
        let isSolid = isSolid(comment)
        let radius = CommentMetrics.pin / 2
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: radius, bottomLeadingRadius: 2, bottomTrailingRadius: radius, topTrailingRadius: radius
        )
        return Button {
            session.open(isActive ? nil : comment)
        } label: {
            shape
                .fill(isActive ? CommentColor.active : .white.opacity(isSolid ? 1 : 0))
                .overlay {
                    if isSolid {
                        shape.strokeBorder(isActive ? Color.white : .black.opacity(0.15), lineWidth: isActive ? 1.5 : 1)
                    } else {
                        // White with dark edges, to stand out on any image.
                        shape.strokeBorder(.black.opacity(0.55), lineWidth: 4)
                        shape.inset(by: 1).strokeBorder(.white, lineWidth: 2)
                    }
                }
                .frame(width: CommentMetrics.pin, height: CommentMetrics.pin)
                // Inside an outline, a shadow would look like a smudge.
                .shadow(color: .black.opacity(isSolid ? 0.3 : 0), radius: 4, y: 2)
                .scaleEffect(isActive ? 1.15 : 1, anchor: .bottomLeading)
                .frame(width: CommentMetrics.pinTarget, height: CommentMetrics.pinTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // While a spot is picked, a pin nearby isn't in the way.
        .allowsHitTesting(!session.isPlacing)
        #if os(macOS)
        // A pin can stick out of the image, where the image doesn't notice the pointer.
        .onHover { isInside in
            if isInside { hoveredID = comment.id } else if hoveredID == comment.id { hoveredID = nil }
        }
        #endif
        .opacity(isShown ? (isSolid ? 1 : 0.5) : 0)
        .animation(.easeOut(duration: 0.15), value: isSolid)
        .animation(.easeOut(duration: 0.2), value: isShown)
        .accessibilityLabel(comment.text.isEmpty ? "New comment" : "Comment: \(comment.text)")
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .accessibilityIdentifier("comment-pin")
    }
}

/// Marks how far to scroll so that a comment on a tall image is in view. Goes behind the
/// scrolled content, `imageTop` being where the image starts in it.
struct CommentScrollTarget: View {
    static let id = "comment-scroll-target"

    let comment: ImageComment?
    let imageTop: CGFloat
    let imageHeight: CGFloat
    let viewportHeight: CGFloat

    private var offset: CGFloat {
        guard let comment else { return 0 }
        let y = imageTop + comment.y * imageHeight
        return y > viewportHeight * 0.85 ? y - viewportHeight / 2 : 0
    }

    var body: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: offset)
            Color.clear.frame(height: 1).id(Self.id)
            Spacer(minLength: 0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Bubble

/// Places the bubble beside its pin, inside the viewport.
private struct CommentBubbleLayout: Layout {
    let pin: CGRect
    let topInset: CGFloat

    static func fitsRight(of pin: CGRect, in width: CGFloat) -> Bool {
        pin.maxX + gap + min(CommentMetrics.bubbleWidth, width - CommentMetrics.margin * 2) <= width - CommentMetrics.margin
    }

    private static let gap: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let margin = CommentMetrics.margin, gap = Self.gap
        let width = min(CommentMetrics.bubbleWidth, bounds.width - margin * 2)
        let top = topInset + margin
        for subview in subviews {
            let height = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            var x = pin.maxX + gap, y = pin.minY - 6
            if !Self.fitsRight(of: pin, in: bounds.width) {
                x = pin.minX - gap - width
                if x < margin {
                    // Too narrow for either side.
                    x = min(max(pin.midX - width / 2, margin), max(bounds.width - margin - width, margin))
                    y = pin.maxY + gap
                    if y + height > bounds.height - margin { y = pin.minY - gap - height }
                }
            }
            y = max(min(y, bounds.height - margin - height), top)
            subview.place(
                at: CGPoint(x: bounds.minX + x, y: bounds.minY + y),
                proposal: ProposedViewSize(width: width, height: height)
            )
        }
    }
}

extension View {
    /// Shows the open comment beside its pin. Goes on the viewport, outside the image's gestures.
    /// On iOS a comment is written at the bottom of the screen instead, see `ImageCommentComposer`.
    func imageCommentBubble(
        session: ImageCommentSession, itemId: String, topInset: CGFloat, onDelete: @escaping (ImageComment) -> Void
    ) -> some View {
        overlayPreferenceValue(ActiveCommentPinKey.self) { anchor in
            GeometryReader { geometry in
                ImageCommentBubble(
                    session: session, itemId: itemId, topInset: topInset,
                    pin: anchor.map { geometry[$0] }, viewport: geometry.size, onDelete: onDelete
                )
            }
        }
    }
}

private struct ImageCommentBubble: View {
    let session: ImageCommentSession
    let itemId: String
    let topInset: CGFloat
    let pin: CGRect?
    let viewport: CGSize
    let onDelete: (ImageComment) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let pin = pin ?? .zero
        // Zooming, panning and scrolling can move the pin out of the window.
        let isPinVisible = self.pin != nil && pin.intersects(CGRect(origin: .zero, size: viewport))
        let transition = CommentMotion.appear(
            from: CommentBubbleLayout.fitsRight(of: pin, in: viewport.width) ? .topLeading : .topTrailing,
            reduced: reduceMotion
        )
        CommentBubbleLayout(pin: pin, topInset: topInset) {
            if self.pin != nil {
                #if os(macOS)
                if let draft = session.draft, draft.itemId == itemId {
                    ImageCommentEditor(session: session)
                        .modifier(CommentGlass(cornerRadius: 20))
                        .id(draft.id + "-edit")
                        .transition(transition)
                        .geometryGroup()
                }
                #endif
                if let comment = session.openComment(on: itemId) {
                    reading(comment)
                        .opacity(isPinVisible ? 1 : 0)
                        .allowsHitTesting(isPinVisible)
                        .id(comment.id)
                        .transition(transition)
                        .geometryGroup()
                }
            }
        }
        // Its place follows the pin, also while the image zooms. Animating that too would make it lag behind.
        .transaction { $0.animation = nil }
    }

    private func reading(_ comment: ImageComment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            // Long text scrolls, so that the buttons below it stay on screen.
            ViewThatFits(in: .vertical) {
                commentText(comment)
                ScrollView { commentText(comment) }
            }
            .frame(maxHeight: max(viewport.height * 0.4, 80))
            HStack(spacing: 2) {
                Text(comment.createdAt.formatted(date: .abbreviated, time: .omitted))
                    .font(.caption)
                    .foregroundStyle(Color.primary.opacity(0.7))
                Spacer(minLength: 8)
                iconButton("Edit Comment", systemImage: "pencil") { session.edit(comment) }
                iconButton("Delete Comment", systemImage: "trash") { onDelete(comment) }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        // A click beside the text isn't a click on the image.
        .onTapGesture {}
        .modifier(CommentGlass(cornerRadius: 20))
        .accessibilityElement(children: .contain)
    }

    private func commentText(_ comment: ImageComment) -> some View {
        Text(comment.text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("comment-body")
    }

    private func iconButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color.primary.opacity(0.7))
                .frame(width: CommentMetrics.button, height: CommentMetrics.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        #if os(macOS)
        .help(title)
        #endif
    }
}

// MARK: - Writing

/// The text of the comment being written, with a button to save it.
private struct ImageCommentEditor: View {
    let session: ImageCommentSession
    /// Stays while the editor fades out, when there is no draft anymore.
    @State private var lastText = ""
    @FocusState private var isFocused: Bool

    private var isEmpty: Bool {
        session.draft?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Add a comment", text: Binding(
                get: { session.draft?.text ?? lastText },
                set: { session.draft?.text = $0 }
            ), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($isFocused)
                .padding(.vertical, 5)
                // As high as the button, so that one line is level with it.
                .frame(minHeight: CommentMetrics.editorRow)
                .accessibilityIdentifier("comment-text")
                #if os(macOS)
                .font(.callout)
                // Letters sit low in their line, which shows beside the round button.
                .offset(y: -1)
                .onSubmit { session.save() }
                .onKeyPress(.escape) {
                    session.cancelDraft()
                    return .handled
                }
                .onExitCommand { session.cancelDraft() }
                #endif
            Button { session.save() } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 26))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, isEmpty ? Color.secondary.opacity(0.5) : CommentColor.active)
                    #if os(iOS)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
                    .padding((CommentMetrics.editorRow - 44) / 2)
                    #else
                    .frame(width: CommentMetrics.editorRow, height: CommentMetrics.editorRow)
                    #endif
            }
            .buttonStyle(.plain)
            .disabled(isEmpty)
            .accessibilityLabel("Save Comment")
            .accessibilityIdentifier("comment-save")
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        .task { isFocused = true }
        .onChange(of: session.draft?.text, initial: true) { _, text in
            if let text { lastText = text }
        }
    }
}

#if os(iOS)
/// Where a comment is written on iOS: above the keyboard, out of the way of the image.
struct ImageCommentComposer: View {
    let session: ImageCommentSession

    var body: some View {
        ImageCommentEditor(session: session)
            .modifier(CommentGlass(cornerRadius: 24))
            .padding(.horizontal, CommentMetrics.margin)
            .padding(.bottom, 8)
            .frame(maxWidth: 520)
    }
}
#endif

/// Says what to do after choosing to add a comment.
struct ImageCommentHint: View {
    var body: some View {
        #if os(macOS)
        let text = "Click where you want to comment"
        #else
        let text = "Tap where you want to comment"
        #endif
        Text(text)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .modifier(CommentGlass(cornerRadius: 20))
            .allowsHitTesting(false)
    }
}

// MARK: - Lists

/// The comments of an item among its details, each with the part of the image it's about.
struct ImageCommentList: View {
    let comments: [ImageComment]
    let image: Image?
    /// Width divided by height.
    let aspectRatio: CGFloat
    let onOpen: (ImageComment) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Comments")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(comments) { comment in
                Button { onOpen(comment) } label: {
                    HStack(spacing: 12) {
                        ImageCommentCrop(comment: comment, image: image, aspectRatio: aspectRatio)
                        Text(comment.text)
                            .font(.subheadline)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows this comment on the image")
            }
        }
    }
}

private struct ImageCommentCrop: View {
    let comment: ImageComment
    let image: Image?
    let aspectRatio: CGFloat

    private let side: CGFloat = 46

    var body: some View {
        // Close enough to recognise the part, with some of what is around it.
        let shorterSide = side * 2.2
        let ratio = max(aspectRatio, 0.01)
        let size = CGSize(width: shorterSide * max(ratio, 1), height: shorterSide / min(ratio, 1))
        Color.primary.opacity(0.08)
            .frame(width: side, height: side)
            .overlay(alignment: .topLeading) {
                image?
                    .resizable()
                    .frame(width: size.width, height: size.height)
                    .offset(
                        x: min(max(side / 2 - comment.x * size.width, side - size.width), 0),
                        y: min(max(side / 2 - comment.y * size.height, side - size.height), 0)
                    )
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// Why a search found this item, over its thumbnail.
struct ImageCommentCaption: View {
    let text: String
    let query: String

    var body: some View {
        Text(SearchIndexService.highlighting(query, in: text))
            .font(.caption)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .modifier(CommentGlass(cornerRadius: 10))
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    func imageCommentSaveAlert(_ session: ImageCommentSession) -> some View {
        alert("Couldn’t save comment", isPresented: Binding(
            get: { session.saveFailed }, set: { session.saveFailed = $0 }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Your Snapwell folder isn’t available, or this comment is still downloading from iCloud. Snapwell keeps your text and tries again while it’s open.")
        }
    }
}
