import SwiftUI
import MPVKit

@main
struct SZcloudApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}

struct ContentView: View {
    var body: some View {
        VStack(spacing: 12) {
            Text("SZcloud").font(.title).bold()
            Text("iOS 版骨架 · M0").foregroundColor(.secondary)
            Text("mpv api: \(String(mpv_client_api_version())).\(String(mpv_client_api_version() >> 16))")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }
}
