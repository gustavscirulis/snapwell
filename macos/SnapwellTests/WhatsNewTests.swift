import AppKit
import SwiftUI
import Testing
@testable import Snapwell

@Suite("What's new tour", .tags(.model))
struct WhatsNewTests {

    private func makeStore() -> WhatsNewStore {
        WhatsNewStore(defaults: UserDefaults(suiteName: "WhatsNewTests-\(UUID().uuidString)")!)
    }

    @Test("Someone who updates sees it once")
    func existingUserSeesItOnce() {
        let store = makeStore()
        store.recordLaunch(isExistingUser: true)
        #expect(store.isPending)

        store.markShown()
        store.recordLaunch(isExistingUser: true)
        #expect(!store.isPending)
    }

    @Test("A new user never sees it, also after the first launch left its traces")
    func newUserNeverSeesIt() {
        let store = makeStore()
        store.recordLaunch(isExistingUser: false)
        store.recordLaunch(isExistingUser: true)
        #expect(!store.isPending)
    }

    @Test("It waits for the library when the first launch can't show it")
    func staysPendingUntilShown() {
        let store = makeStore()
        store.recordLaunch(isExistingUser: true)
        store.recordLaunch(isExistingUser: true)
        #expect(store.isPending)
    }

    @Test("Every page has its picture")
    func picturesExist() {
        for page in WhatsNewPage.all {
            #expect(WhatsNewTestImage.exists(page.image), "\(page.image)")
        }
    }
}

@Suite("Quitting during the What's new tour", .tags(.model), .serialized)
@MainActor
struct WhatsNewQuitTests {

    @Test("The app can quit while the tour is open")
    func tourAllowsQuitting() async throws {
        guard #available(macOS 15.4, *) else { return }
        #expect(try await canQuit(during: WhatsNewView()))
    }

    @Test("An ordinary sheet stops the app from quitting, so the test above means something")
    func ordinarySheetBlocksQuitting() async throws {
        #expect(try await !canQuit(during: Text("Sheet").frame(width: 200, height: 100)))
    }

    /// Asks the app to quit with a sheet open. macOS consults the delegate only when the sheet allows it.
    private func canQuit(during sheet: some View) async throws -> Bool {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 800, height: 700), styleMask: [.titled], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(
            rootView: Color.clear.frame(width: 800, height: 700).sheet(isPresented: .constant(true)) { sheet })
        window.orderFront(nil)
        defer {
            if let attached = window.attachedSheet { window.endSheet(attached) }
            window.close()
        }
        for _ in 0..<100 where window.attachedSheet == nil { try await Task.sleep(for: .milliseconds(50)) }
        try #require(window.attachedSheet != nil)
        try await Task.sleep(for: .milliseconds(500))

        let original = NSApp.delegate
        let recorder = QuitRecorder()
        NSApp.delegate = recorder
        defer { NSApp.delegate = original }
        NSApp.terminate(nil)
        return recorder.wasAsked
    }
}

/// Records a request to quit and turns it down, so that the tests keep running.
@MainActor
private final class QuitRecorder: NSObject, NSApplicationDelegate {
    var wasAsked = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        wasAsked = true
        return .terminateCancel
    }
}

private enum WhatsNewTestImage {
    static func exists(_ name: String) -> Bool { NSImage(named: name) != nil }
}
