import SwiftUI

@main
struct Hotd0gWalletApp: App {
    init() {
        Hotd0g.consumeSavedTokens()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
    }
}