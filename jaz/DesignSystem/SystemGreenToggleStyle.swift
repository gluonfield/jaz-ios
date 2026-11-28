import SwiftUI

/// A switch fills with the tint when on, and the app's ink tint would make it
/// white. This keeps the system's green on every switch of the form it styles.
/// Menus go without it: there it would colour each toggle's icon.
struct SystemGreenToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .tint(.green)
    }
}

extension ToggleStyle where Self == SystemGreenToggleStyle {
    static var systemGreen: SystemGreenToggleStyle { SystemGreenToggleStyle() }
}
