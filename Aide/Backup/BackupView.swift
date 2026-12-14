import SwiftUI
import UniformTypeIdentifiers

/// Backup: the iCloud Drive folder picked once, the passphrase (said plainly: a forgotten one
/// cannot be recovered), Back up now with the last backup's time, the device list, and Restore.
struct BackupView: View {
    @Bindable var library: DocumentLibrary
    /// Opened from "Restore from backup?" on a new phone: the restore part comes first.
    var restoring = false
    @Environment(\.dismiss) private var dismiss
    @State private var picking: Picking?
    @State private var passphrase = ""
    @State private var again = ""
    @State private var restoreFolder: URL?
    @State private var restorePassphrase = ""
    @State private var result: String?
    @State private var devices: [DeviceRecord] = []
    @State private var removing: DeviceRecord?
    @State private var loadingDevices = false
    @State private var devicesProblem: String?

    private enum Picking {
        case backupFolder, restoreFolder
    }

    var body: some View {
        NavigationStack {
            Form {
                if let result {
                    Section {
                        Text(result)
                            .font(.footnote)
                            .foregroundStyle(Theme.textPrimary)
                            .textSelection(.enabled)
                    }
                }
                if library.isBackingUp {
                    Section {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Working - this can take a minute...")
                                .foregroundStyle(Theme.textSecondary)
                        }
                    }
                }
                if restoring {
                    restoreSection
                }
                folderSection
                passphraseSection
                backupSection
                devicesSection
                if !restoring {
                    restoreSection
                }
                Section("If an iPhone is lost for good") {
                    Text("Mark it removed above, then erase it with Find My: icloud.com/find > the iPhone > Erase This Device (it erases when it is next online). Remove its Google sign-in at myaccount.google.com > Security & sign-in > Your devices > Manage all devices > Sign out. See the README.")
                        .font(.footnote)
                        .foregroundStyle(Theme.textSecondary)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .fileImporter(isPresented: Binding(get: { picking != nil }, set: { if !$0 { picking = nil } }),
                          allowedContentTypes: [.folder]) { outcome in
                let mode = picking
                picking = nil
                guard case .success(let url) = outcome else { return }
                if mode == .restoreFolder {
                    restoreFolder = url
                } else {
                    library.chooseBackupFolder(url)
                    result = library.status
                    refreshDevices()
                }
            }
            .confirmationDialog("Mark \(removing?.name ?? "it") removed?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible) {
                Button("Mark removed", role: .destructive) {
                    let chosen = removing
                    removing = nil
                    Task {
                        if let chosen { result = await library.markRemoved(chosen.id) }
                        refreshDevices()
                    }
                }
                Button("Cancel", role: .cancel) { removing = nil }
            } message: {
                Text("The next time Friday opens on that iPhone with iCloud Drive reachable, it erases all of its data there.")
            }
        }
        .tint(Theme.accent)
        .interactiveDismissDisabled(library.isBackingUp)
        .onAppear { refreshDevices() }
    }

    private var folderSection: some View {
        Section {
            if let name = library.backupFolderName {
                LabeledContent("Folder", value: name)
            }
            Button(library.backupFolderName == nil ? "Pick a folder in iCloud Drive" : "Pick another folder") {
                picking = .backupFolder
            }
        } header: {
            Text("Where")
        } footer: {
            Text("Pick or make a folder under iCloud Drive, so the backup survives losing this iPhone. Friday writes a \"Friday backup\" folder inside it.")
        }
    }

    @ViewBuilder
    private var passphraseSection: some View {
        if library.backup?.hasPassphrase == true {
            Section("Passphrase") {
                Label("The backup is locked with your passphrase.", systemImage: "lock.fill")
            }
        } else {
            Section {
                SecureField("Passphrase (at least \(BackupCrypto.shortestPassphrase) characters)", text: $passphrase)
                    .textContentType(.newPassword)
                SecureField("The same again", text: $again)
                    .textContentType(.newPassword)
                Button("Set passphrase and back up") {
                    let chosen = passphrase
                    passphrase = ""
                    again = ""
                    Task {
                        result = await library.setPassphrase(chosen)
                        refreshDevices()
                    }
                }
                .disabled(library.backupFolderName == nil || passphrase != again
                          || BackupCrypto.normalized(passphrase).count < BackupCrypto.shortestPassphrase || library.isBackingUp)
            } header: {
                Text("Passphrase")
            } footer: {
                Text("If you forget this passphrase, the backup cannot be opened - not by Friday, not by Apple, not by anyone. There is no reset. Write it down or keep it in your password manager. If the folder already has a backup, use the passphrase it was made with: what it holds comes onto this iPhone first, so nothing in it is lost.")
            }
        }
    }

    private var backupSection: some View {
        Section {
            Text(library.lastBackupLine)
                .font(.footnote)
                .foregroundStyle(Theme.textSecondary)
            Button("Back up now") {
                Task {
                    result = await library.backUpNow()
                    refreshDevices()
                }
            }
            .disabled(library.backup?.isSetUp != true || library.isBackingUp)
        } header: {
            Text("Backup")
        } footer: {
            Text("Every week when Friday opens, and whenever you tap this or say \"back up now\": documents, notes, medicines and Friday's settings, encrypted, only what changed.")
        }
    }

    private var devicesSection: some View {
        Section {
            if loadingDevices {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Reading from iCloud Drive...")
                        .foregroundStyle(Theme.textSecondary)
                }
            } else if let devicesProblem {
                Text(devicesProblem)
                    .font(.footnote)
                    .foregroundStyle(Theme.error)
            } else if devices.isEmpty {
                Text("No devices yet. Each iPhone with Friday adds itself when it backs up.")
                    .font(.footnote)
                    .foregroundStyle(Theme.textSecondary)
            }
            ForEach(devices) { device in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name + (device.id == library.thisDeviceID ? " (this iPhone)" : ""))
                        Text(deviceLine(device))
                            .font(.caption)
                            .foregroundStyle(device.removed ? Theme.error : Theme.textSecondary)
                    }
                    Spacer()
                    if device.id != library.thisDeviceID, !device.removed {
                        Button("Mark removed", role: .destructive) { removing = device }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        } header: {
            Text("Devices")
        }
    }

    private var restoreSection: some View {
        Section {
            Button(restoreFolder == nil ? "Pick the backup folder" : "Folder: \(restoreFolder!.lastPathComponent)") {
                picking = .restoreFolder
            }
            SecureField("Passphrase", text: $restorePassphrase)
                .textContentType(.password)
            Button("Restore everything") {
                guard let folder = restoreFolder else { return }
                let chosen = restorePassphrase
                restorePassphrase = ""
                Task {
                    result = await library.restore(from: folder, passphrase: chosen)
                    refreshDevices()
                }
            }
            .disabled(restoreFolder == nil || restorePassphrase.isEmpty || library.isBackingUp)
        } header: {
            Text("Restore from backup")
        } footer: {
            Text("On a new iPhone: pick the folder in iCloud Drive that holds \"Friday backup\", type your passphrase, and everything comes back.")
        }
    }

    private func deviceLine(_ device: DeviceRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        if device.removed {
            return "Removed" + (device.removedAt.map { " " + formatter.string(from: $0) } ?? "")
        }
        return device.lastBackup.map { "Last backup " + formatter.string(from: $0) } ?? "No backup yet"
    }

    /// Read away from the screen: iCloud Drive may have to download the list first.
    private func refreshDevices() {
        loadingDevices = true
        Task {
            let read = await library.devices()
            devices = read.devices
            devicesProblem = read.problem
            loadingDevices = false
        }
    }
}
