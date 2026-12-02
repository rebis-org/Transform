package import SwiftUI
import Backend

extension View {
    package func onSharedDefaultsDrift(perform action: @escaping @MainActor @Sendable () -> Void) -> some View {
        task {
            for await _ in Notices.stream([.userDefaultsDidChange, .defaultsValuesRemoved]) {
                await MainActor.run { action() }
            }
        }
    }
}
