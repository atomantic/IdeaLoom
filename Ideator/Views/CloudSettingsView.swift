import SwiftUI

struct CloudSettingsView: View {
    private let sync = CloudSync.shared
    @State private var confirm = false

    var body: some View {
        Form {
            Section {
                if sync.available {
                    Toggle("Sync with iCloud", isOn: Binding(get: { sync.enabled }, set: { value in
                        if value { confirm = true } else { sync.setEnabled(false) }
                    }))
                    Text(sync.status)
                    if sync.enabled {
                        Button("Sync Now") { sync.syncNow() }.disabled(sync.running)
                    }
                } else {
                    Text("This build saves your library on this device. iCloud sync requires a build signed for iCloud on an iPhone or iPad.")
                }
            } footer: {
                Text("Opting in merges drafts, completed lists, custom prompts, favorites and stars with your private iCloud library. Purchases, vault permissions, streaks and settings stay local.")
            }
            Section("Changes on other devices") {
                Text("Sync runs when you open the app or change your library. When two devices edit the same list, your version is kept as a separate draft. Deleting a list also deletes it on other devices, even if edited offline.")
                Text("Turning sync off keeps both copies. Obsidian sync uses your selected folder independently.")
            }
        }
        .navigationTitle("iCloud Library")
        .alert("Merge with iCloud?", isPresented: $confirm) {
            Button("Merge and Sync") { sync.setEnabled(true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your ideas will be uploaded to your current iCloud account. Changes and deletions will sync across devices.")
        }
    }
}
