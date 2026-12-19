import SwiftUI

extension View {
    /// Confirmation for `docker rm` on stopped containers, shared by the
    /// sidebar, the overview and the container detail. `pending` holds the
    /// containers to remove; running ones are never removed (see
    /// `AppModel.removeStoppedContainers`).
    func containerRemovalDialog(model: AppModel, pending: Binding<[DockerContainer]?>) -> some View {
        let targets = pending.wrappedValue ?? []
        let title = targets.count == 1
            ? "Remove container \"\(targets[0].name)\"?"
            : "Remove \(targets.count) stopped containers?"
        return confirmationDialog(
            title,
            isPresented: Binding(
                get: { pending.wrappedValue?.isEmpty == false },
                set: { if !$0 { pending.wrappedValue = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(targets.count == 1 ? "Remove" : "Remove \(targets.count) containers", role: .destructive) {
                Task { await model.removeStoppedContainers(targets) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            let names = targets.prefix(8).map(\.name).joined(separator: ", ")
            let more = targets.count > 8 ? " and \(targets.count - 8) more" : ""
            Text("docker rm \(names)\(more). Named volumes are kept. This cannot be undone.")
        }
    }
}
