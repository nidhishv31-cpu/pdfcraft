import SwiftUI

@main
struct PdfCraftApp: App {
    var body: some Scene {
        WindowGroup {
            LibraryView()
                .tint(AppTheme.accent)
        }
    }
}
