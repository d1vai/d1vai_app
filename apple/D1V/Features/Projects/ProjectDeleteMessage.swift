import SwiftUI

/// The message of a project's delete confirmation. A device's default project says what
/// happens to the device that uses it.
struct ProjectDeleteMessage: View {
    let project: Project

    var body: some View {
        if project.isDeviceDefault {
            Text("This is a device's default project: D1V on that device uses its PAI key for the local agent. If the device is still in use, D1V creates a new default project there the next time it opens.")
        } else {
            Text("This permanently deletes the project and its cloud workspace. This can't be undone.")
        }
    }
}
