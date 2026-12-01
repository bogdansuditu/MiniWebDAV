import SwiftUI

@main
struct MiniWebDAVApp: App {
    @State private var controller = ServerController()

    var body: some Scene {
        MenuBarExtra {
            ContentView(controller: controller)
        } label: {
            Image(systemName: controller.isRunning ? "externaldrive.connected.to.line.below" : "externaldrive")
        }
        .menuBarExtraStyle(.window)
    }
}
