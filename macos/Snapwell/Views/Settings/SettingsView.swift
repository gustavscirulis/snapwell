import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsTab()
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            GuidanceSettingsTab()
                .tabItem {
                    Label("Guidance", systemImage: "text.quote")
                }

            StorageSettingsTab()
                .tabItem {
                    Label("Storage", systemImage: "externaldrive.connected.to.line.below")
                }

            LibraryBackupSettings(controller: .shared)
                .tabItem {
                    Label("Backup", systemImage: "clock.arrow.circlepath")
                }

            MCPSettingsTab()
                .tabItem {
                    Label("MCP", systemImage: "point.3.connected.trianglepath.dotted")
                }

            if PageCapture.isAvailable {
                BrowserSettingsTab()
                    .tabItem {
                        Label("Browser", systemImage: "globe")
                    }
            }

            #if DEBUG
            DeveloperSettingsTab()
                .tabItem {
                    Label("Developer", systemImage: "wrench.and.screwdriver")
                }
            #endif
        }
        .frame(width: 520, height: 460)
    }
}
