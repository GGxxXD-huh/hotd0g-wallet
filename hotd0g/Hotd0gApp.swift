import SwiftUI

@main
struct Hotd0gApp: App {
    @AppStorage("accent") private var accent = 0
    @AppStorage("mode") private var mode = 1 // dark by default (Void style)

    private var scheme: ColorScheme? {
        switch mode {
        case 1: return .dark
        case 2: return .light
        default: return nil
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .tint(Theme.accent(accent))
                .preferredColorScheme(scheme)
        }
    }
}
