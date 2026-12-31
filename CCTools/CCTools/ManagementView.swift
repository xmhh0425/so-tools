import SwiftUI

struct ManagementView: View {
    let coordinator: AppCoordinator

    var body: some View {
        ConfigView(settings: coordinator.settings)
    }
}
