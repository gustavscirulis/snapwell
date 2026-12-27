import ImageIO
import SwiftData
import SwiftUI

/// The Backup tab on the Mac and the Backup page in Settings on iOS.
struct LibraryBackupSettings: View {
    @Bindable var controller: LibraryBackupController
    @State private var isChoosingLocation = false
    @State private var isRestoring = false

    var body: some View {
        Form {
            if controller.hasLocation {
                Section {
                    status
                    #if os(iOS)
                    backUpButton
                    #endif
                }
                Section {
                    LabeledContent("Location") {
                        HStack {
                            Text(controller.locationName ?? "").foregroundStyle(.secondary)
                            #if os(macOS)
                            changeButton
                            #endif
                        }
                    }
                    #if os(iOS)
                    changeButton
                    #else
                    Toggle("Back up every day", isOn: $controller.isAutomatic)
                    #endif
                } footer: {
                    if controller.isLocationInICloud {
                        footer("This folder is in iCloud. Choose a drive for a backup that doesn’t depend on it.")
                    } else {
                        #if os(macOS)
                        footer(contents)
                        #endif
                    }
                }
            } else {
                Section {
                    LabeledContent {
                        Button("Choose Location…") { isChoosingLocation = true }
                    } label: {
                        Text("Not backed up")
                    }
                    if let message = controller.errorMessage { errorText(message) }
                } footer: {
                    footer(contents)
                }
            }

            Section {
                #if os(macOS)
                LabeledContent("Restore") {
                    Button("Restore from Backup…") { isRestoring = true }
                        .disabled(controller.isBusy)
                }
                #else
                Button("Restore from Backup…") { isRestoring = true }
                    .disabled(controller.isBusy)
                #endif
            } footer: {
                footer("Adds what is missing. Nothing in your library is replaced.")
            }
        }
        .formStyle(.grouped)
        .fileImporter(isPresented: $isChoosingLocation, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { controller.chooseLocation(url) }
        }
        .sheet(isPresented: $isRestoring) { RestoreBackupView(controller: controller) }
    }

    private var contents: LocalizedStringKey {
        #if os(macOS)
        "Saves your originals, descriptions, comments, Spaces and canvas layouts as ordinary files, without iCloud. An external drive is safest."
        #else
        "Saves your originals, descriptions, comments, Spaces and canvas layouts, without iCloud. Choose a drive or another service in Files, because a folder on this device is lost if the device is."
        #endif
    }

    private func footer(_ text: LocalizedStringKey) -> some View {
        Text(text)
            #if os(macOS)
            // iOS already dims footers.
            .font(.caption)
            .foregroundStyle(.secondary)
            #endif
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var changeButton: some View {
        #if os(macOS)
        let title: LocalizedStringKey = "Change…"
        #else
        let title: LocalizedStringKey = "Change Location…"
        #endif
        return Button(title) { isChoosingLocation = true }
            .disabled(controller.isBusy)
    }

    private func errorText(_ message: String) -> some View {
        Text(message)
            .font(.callout)
            .foregroundStyle(.orange)
    }

    private var backUpButton: some View {
        Group {
            if case .backingUp = controller.activity {
                Button("Stop") { controller.cancel() }
            } else {
                Button("Back Up Now") { controller.backUp() }
                    .disabled(controller.isBusy)
            }
        }
        .accessibilityIdentifier("back-up-now")
    }

    @ViewBuilder
    private var status: some View {
        HStack(spacing: 12) {
            if case .backingUp(let progress) = controller.activity {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Backing up…").fontWeight(.semibold)
                    if progress.total > 0 {
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                    } else {
                        ProgressView(value: 0)
                    }
                }
            } else {
                statusIcon
                VStack(alignment: .leading, spacing: 2) {
                    if let backup = controller.lastBackup {
                        Text("Last backup: \(BackupDate.text(backup.checkedAt))").fontWeight(.semibold)
                        Text(BackupDate.contents(of: backup)).foregroundStyle(.secondary)
                        let tooLarge = backup.tooLargeCount ?? 0
                        if tooLarge > 0 {
                            errorText("\(BackupDate.count(tooLarge, "item")) \(tooLarge == 1 ? "is" : "are") too large for this drive’s format. A drive formatted as APFS or ExFAT can hold \(tooLarge == 1 ? "it" : "them").")
                        }
                        if backup.incompleteCount > tooLarge {
                            errorText("\(BackupDate.count(backup.incompleteCount - tooLarge, "item")) couldn’t be copied. The next backup tries again.")
                        }
                    } else {
                        Text("Not backed up yet").fontWeight(.semibold)
                    }
                    if let message = controller.errorMessage { errorText(message) }
                }
            }
            #if os(macOS)
            Spacer()
            backUpButton
            #endif
        }
        .padding(.vertical, 4)
    }

    private var statusIcon: some View {
        let isFine = controller.lastBackup?.incompleteCount == 0 && controller.errorMessage == nil && !controller.isOverdue()
        return Image(systemName: isFine ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
            .font(.system(size: 28))
            .foregroundStyle(isFine ? .green : .orange)
            .accessibilityHidden(true)
    }
}

private enum BackupDate {
    @MainActor private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter
    }()

    @MainActor static func text(_ date: Date) -> String { formatter.string(from: date) }

    static func contents(of backup: BackupSummary) -> String {
        "\(count(backup.itemCount, "item")), \(count(backup.spaceCount, "Space"))"
    }

    static func count(_ number: Int, _ word: String) -> String { "\(number) \(word)\(number == 1 ? "" : "s")" }
}

/// Shows what a backup has that the library doesn't, and brings back what is chosen.
struct RestoreBackupView: View {
    let controller: LibraryBackupController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var source: LibraryBackupController.Source?
    @State private var backupID: String?
    @State private var plan: RestorePlan?
    @State private var itemIDs = Set<String>()
    @State private var spaceIDs = Set<String>()
    /// Off, because single comments and layouts of items that are still there were most likely deleted on purpose.
    @State private var includesDetails = false
    @State private var isChoosingFolder = false
    @State private var message: String?
    /// The message is about restoring, not about opening the backup.
    @State private var didStop = false
    @State private var result: RestoreResult?
    @State private var restoring: Task<Void, Never>?
    @State private var isClosed = false
    @State private var isConfirmingEmptyLibrary = false
    /// Goes up to look again at what is missing.
    @State private var revision = 0

    private struct PlanRequest: Equatable {
        let backupID: String?
        let revision: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding([.horizontal, .top], 20).padding(.bottom, 12)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            actions.padding(16)
        }
        #if os(macOS)
        .frame(width: 600, height: 560)
        #endif
        .interactiveDismissDisabled(restoring != nil)
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { Task { await open(url) } }
        }
        .task {
            if controller.hasLocation { await open(nil) }
        }
        .task(id: PlanRequest(backupID: backupID, revision: revision)) { await loadPlan() }
        .onDisappear {
            isClosed = true
            restoring?.cancel()
            source?.close()
        }
    }

    // MARK: - Parts

    /// Large text gets two rows.
    private var header: some View {
        let title = Text("Restore from Backup").font(.title3.weight(.semibold))
        return ViewThatFits(in: .horizontal) {
            HStack {
                title
                Spacer()
                backupMenu.fixedSize()
            }
            VStack(alignment: .leading, spacing: 8) {
                title
                backupMenu
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private var backupMenu: some View {
        if let source, result == nil {
            Menu {
                Picker("Backup", selection: $backupID) {
                    ForEach(source.backups) { backup in
                        Text(BackupDate.text(backup.createdAt)).tag(Optional(backup.id))
                    }
                }
                .pickerStyle(.inline)
                Button("Other Folder…") { isChoosingFolder = true }
            } label: {
                HStack(spacing: 4) {
                    Text(source.backups.first { $0.id == backupID }.map { BackupDate.text($0.createdAt) } ?? "")
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                    #if os(iOS)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                    #endif
                }
            }
            .disabled(restoring != nil)
            .accessibilityLabel("Backup")
        }
    }

    @ViewBuilder
    private var content: some View {
        if let result {
            ContentUnavailableView {
                Label(
                    result.restoredItems == 0 && result.failedItems > 0
                        ? "Nothing was restored"
                        : result.restoredItems == 0 ? "Restored" : "Restored \(BackupDate.count(result.restoredItems, "item"))",
                    systemImage: result.failedItems + result.failedDetails == 0 ? "checkmark.circle" : "exclamationmark.triangle"
                )
            } description: {
                if result.failedItems > 0 {
                    Text("\(BackupDate.count(result.failedItems, "item")) couldn’t be restored, because the copy is damaged.")
                } else if result.failedDetails > 0 {
                    Text("Some comments, layouts or places in Spaces couldn’t be restored, because their copies are damaged.")
                }
            }
        } else if let message {
            ContentUnavailableView {
                Label(didStop ? "The restore stopped" : "Can’t open the backup", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(didStop ? "\(message) Anything already restored stays in your library." : message)
            } actions: {
                if didStop {
                    Button("Try Again") { revision += 1 }
                } else {
                    Button("Choose Folder…") { isChoosingFolder = true }
                }
            }
        } else if source == nil, !controller.hasLocation {
            ContentUnavailableView {
                Label("Choose your backup", systemImage: "externaldrive")
            } description: {
                Text("Select the “Snapwell Backup” folder.")
            } actions: {
                Button("Choose Folder…") { isChoosingFolder = true }
            }
        } else if let plan {
            if plan.isEmpty {
                ContentUnavailableView {
                    Label(damage(in: plan) == nil ? "Nothing is missing" : "Nothing can be restored",
                          systemImage: damage(in: plan) == nil ? "checkmark.circle" : "exclamationmark.triangle")
                } description: {
                    Text(damage(in: plan) ?? "Everything in this backup is in your library.")
                }
            } else {
                missing(plan)
            }
        } else {
            ProgressView()
        }
    }

    private func missing(_ plan: RestorePlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(summary(of: plan)).foregroundStyle(.secondary)
                if let damage = damage(in: plan) {
                    Label(damage, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if controller.isLibraryInICloud, plan.items.count > 1, plan.items.count * 2 > plan.backup.itemCount {
                    Label(
                        "Much of this backup isn’t in your library. If your library is still arriving from iCloud, wait until it has.",
                        systemImage: "icloud.and.arrow.down"
                    )
                    .foregroundStyle(.orange)
                }
                if !plan.spaces.isEmpty || !plan.details.isEmpty {
                    VStack(spacing: 10) {
                        ForEach(plan.spaces) { space in
                            Toggle(isOn: membership(of: space.id, in: $spaceIDs)) {
                                row(space.space.name, detail: "Space, \(BackupDate.count(space.itemIDs.count, "item"))")
                            }
                        }
                        if !plan.details.isEmpty {
                            Toggle(isOn: $includesDetails) {
                                row("Deleted comments and layouts", detail: "\(plan.details.count)")
                            }
                        }
                    }
                    .toggleStyle(.switch)
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100, maximum: 160), spacing: 10)], spacing: 10) {
                    ForEach(plan.items) { item in
                        BackupItemCell(
                            item: item, thumbnail: item.thumbnail.flatMap { source?.folder.url(of: $0) },
                            isSelected: itemIDs.contains(item.id)
                        ) {
                            if itemIDs.remove(item.id) == nil { itemIDs.insert(item.id) }
                        }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .disabled(restoring != nil)
    }

    private func row(_ title: String, detail: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(title)
                Text(detail).foregroundStyle(.secondary)
                Spacer()
            }
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func membership(of id: String, in ids: Binding<Set<String>>) -> Binding<Bool> {
        Binding(
            get: { ids.wrappedValue.contains(id) },
            set: { if $0 { ids.wrappedValue.insert(id) } else { ids.wrappedValue.remove(id) } }
        )
    }

    private func damage(in plan: RestorePlan) -> String? {
        if plan.damagedCount > 0, plan.hasDamagedSpaces {
            return "\(BackupDate.count(plan.damagedCount, "missing item")) and the Spaces in this backup can’t be restored, because the copies are damaged. Another backup may have good ones."
        }
        if plan.damagedCount > 0 {
            return "\(BackupDate.count(plan.damagedCount, "missing item")) can’t be restored, because the copy is damaged. Another backup may have a good one."
        }
        return plan.hasDamagedSpaces ? "The Spaces in this backup are damaged. Try another backup to restore Spaces." : nil
    }

    private func summary(of plan: RestorePlan) -> String {
        var parts: [String] = []
        if !plan.items.isEmpty { parts.append(BackupDate.count(plan.items.count, "item")) }
        if !plan.spaces.isEmpty { parts.append(BackupDate.count(plan.spaces.count, "Space")) }
        guard !parts.isEmpty else { return "All items in this backup are in your library." }
        let isOne = plan.items.count + plan.spaces.count == 1
        return "\(parts.joined(separator: " and ")) \(isOne ? "isn’t" : "aren’t") in your library."
    }

    /// In more rows when large text doesn't fit in one.
    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                selectionActions
                Spacer()
                mainActions
            }
            VStack(spacing: 12) {
                selectionActions
                HStack { mainActions }
            }
            VStack(spacing: 12) {
                selectionActions
                mainActions
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var selectionActions: some View {
        Group {
            if case .restoring(let progress) = controller.activity {
                ProgressView(value: Double(progress.completed), total: Double(max(progress.total, 1)))
                    .frame(maxWidth: 200)
            } else if let plan, !plan.items.isEmpty, result == nil, message == nil {
                Button(itemIDs.count == plan.items.count ? "Deselect All" : "Select All") {
                    itemIDs = itemIDs.count == plan.items.count ? [] : Set(plan.items.map(\.id))
                }
            }
        }
    }

    private var mainActions: some View {
        Group {
            if result != nil || (plan?.isEmpty == true && message == nil) {
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .modifier(MainActionStyle())
            } else {
                Button(restoring == nil ? "Cancel" : "Stop", role: .cancel) {
                    if let restoring { restoring.cancel() } else { dismiss() }
                }
                .keyboardShortcut(.cancelAction)
                if let plan, !plan.isEmpty, message == nil {
                    Button(itemIDs.isEmpty ? "Restore" : "Restore \(BackupDate.count(itemIDs.count, "Item"))") {
                        if plan.isLibraryEmpty { isConfirmingEmptyLibrary = true } else { restore(plan) }
                    }
                        .keyboardShortcut(.defaultAction)
                        .modifier(MainActionStyle())
                        .disabled(restoring != nil || !hasSelection(plan))
                        .confirmationDialog("Is your iCloud library empty?", isPresented: $isConfirmingEmptyLibrary, titleVisibility: .visible) {
                            Button("Restore") { restore(plan) }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("No files from iCloud are on this device yet. If you have Snapwell on another device, wait until they arrive. Restoring now could mix older versions with newer ones.")
                        }
                }
            }
        }
    }

    private func hasSelection(_ plan: RestorePlan) -> Bool {
        !itemIDs.isEmpty || !spaceIDs.isEmpty || (includesDetails && !plan.details.isEmpty)
    }

    // MARK: - Work

    private func open(_ url: URL?) async {
        message = nil
        didStop = false
        plan = nil
        backupID = nil
        source?.close()
        source = nil
        do {
            let opened = try await controller.openBackups(at: url)
            guard !isClosed else { return opened.close() }
            source = opened
            backupID = opened.backups.first?.id
        } catch {
            message = error.localizedDescription
        }
    }

    private func loadPlan() async {
        guard let source, let backup = source.backups.first(where: { $0.id == backupID }) else { return }
        message = nil
        didStop = false
        plan = nil
        do {
            let loaded = try await controller.plan(for: backup, in: source)
            guard !Task.isCancelled else { return }
            itemIDs = Set(loaded.items.map(\.id))
            spaceIDs = Set(loaded.spaces.map(\.id))
            includesDetails = false
            plan = loaded
        } catch is CancellationError {
        } catch {
            message = error.localizedDescription
        }
    }

    private func restore(_ plan: RestorePlan) {
        guard let source, restoring == nil else { return }
        restoring = Task {
            defer { restoring = nil }
            do {
                result = try await controller.restore(
                    plan, from: source, itemIDs: itemIDs, spaceIDs: spaceIDs, includesDetails: includesDetails,
                    context: modelContext
                )
            } catch is CancellationError {
                // Shows what is still missing.
                revision += 1
            } catch {
                didStop = true
                message = error.localizedDescription
            }
        }
    }
}

private struct MainActionStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        // The app's tint is white in dark mode, and so is the label by default.
        content
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .buttonStyle(.borderedProminent)
            .tint(Color.snapForeground)
            .foregroundStyle(Color.snapBackground)
        #else
        content.buttonStyle(.borderedProminent)
        #endif
    }
}

private struct BackupItemCell: View {
    let item: RestorePlan.Item
    let thumbnail: URL?
    let isSelected: Bool
    let toggle: () -> Void
    @State private var image: CGImage?

    var body: some View {
        Button(action: toggle) {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: item.isVideo ? "film" : "photo").foregroundStyle(.secondary)
                    }
                }
                .background(.quaternary.opacity(0.5))
                .overlay(alignment: .bottomLeading) {
                    if item.isVideo, image != nil {
                        Image(systemName: "play.fill")
                            .font(.caption)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(8)
                    }
                }
                .opacity(isSelected ? 1 : 0.45)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.blue : Color.white)
                        .font(.system(size: 20))
                        .shadow(radius: 2)
                        .padding(6)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(item.isVideo ? "Video" : "Image") added \(BackupDate.text(item.createdAt))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: thumbnail) {
            guard let thumbnail else { return }
            image = await Task.detached(priority: .userInitiated) { Self.load(thumbnail) }.value
        }
    }

    private nonisolated static func load(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
        ] as CFDictionary)
    }
}
