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

            AIAppsSettingsTab()
                .tabItem {
                    Label("AI Apps", systemImage: "point.3.connected.trianglepath.dotted")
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
