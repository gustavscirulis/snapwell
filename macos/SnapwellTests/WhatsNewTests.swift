import AppKit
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

private enum WhatsNewTestImage {
    static func exists(_ name: String) -> Bool { NSImage(named: name) != nil }
}
