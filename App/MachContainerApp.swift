import SwiftUI

@main
struct MachContainerApp: App {
    @State private var controller = ContainerController()

    var body: some Scene {
        WindowGroup {
            RootShellView(controller: controller)
        }
    }
}
