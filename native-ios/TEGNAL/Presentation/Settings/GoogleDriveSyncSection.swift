import SwiftUI

/// Google Drive, under iCloud in both Library Management screens and on its own page from Data &
/// Storage. On iPhone it is an extra, never a prompt: iCloud already keeps the library, and Drive is
/// for people who also use TEGNAL on Android, Windows or Linux. One button connects; once connected
/// the account, a switch, the status and Sync Now show.
struct GoogleDriveSyncSection: View {
    @Environment(AppEnvironment.self) private var env
    @State private var error: String?
    @State private var confirmingOff = false
    @State private var confirmingDisconnect = false

    var body: some View {
        let drive = env.driveSync
        Section {
            if let account = drive.account {
                LabeledContent(L10n.text("Google Account"), value: account.email)
                    .accessibilityIdentifier("settings.googleDriveAccount")
                Toggle(isOn: Binding(get: { drive.enabled }, set: { value in
                    if value { drive.enabled = true; Task { await drive.synchronize(env: env) } } else { confirmingOff = true }
                })) {
                    SettingsHelpLabel("Google Drive Sync", help: "Keeps both libraries, folders and general settings in sync with TEGNAL on your other devices, Android, Windows and Linux included, through a TEGNAL folder in your Google Drive. Layout, viewer preferences, downloaded media and sign-in details stay on each device.")
                }
                .accessibilityIdentifier("settings.googleDrive")
                if drive.enabled {
                    if let bytes = drive.cloudBytes, drive.cloudDocumentCount > 0 {
                        LabeledContent(L10n.text("Google Drive Sync Documents"), value: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    }
                    Button(L10n.text("Sync Now"), systemImage: "arrow.triangle.2.circlepath") { Task { await drive.synchronize(env: env) } }
                        .disabled(drive.syncing)
                }
                Button(L10n.text("Disconnect Google Account"), role: .destructive) { confirmingDisconnect = true }
                    .accessibilityIdentifier("settings.googleDriveDisconnect")
            } else {
                Button {
                    Task { error = await drive.connect(env: env) }
                } label: {
                    HStack {
                        Label(L10n.text("Connect Google Account"), systemImage: "person.crop.circle.badge.plus")
                        if drive.connecting { Spacer(); ProgressView() }
                    }
                }
                .disabled(!drive.isConfigured || drive.connecting)
                .accessibilityIdentifier("settings.googleDriveConnect")
            }
        } header: {
            Text(L10n.text("Google Drive"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let error { Text(error).foregroundStyle(.red) }
                if drive.account == nil {
                    Text(L10n.text(drive.isConfigured
                        ? "Optional. Use the same library in TEGNAL on Android, Windows and Linux. iCloud Sync keeps working as it is."
                        : "Google Drive is not available in this version of TEGNAL."))
                    Text(L10n.text("TEGNAL can see only the files it creates in a TEGNAL folder. Your other Google Drive files stay private."))
                } else if drive.enabled {
                    Text(drive.status).accessibilityIdentifier("settings.googleDriveStatus")
                } else {
                    Text(L10n.text("Google Drive sync is off. Changes cannot reach your other devices until it is enabled."))
                }
            }
        }
        .confirmationDialog(L10n.text("Turn Off Google Drive Sync?"), isPresented: $confirmingOff, titleVisibility: .visible) {
            Button(L10n.text("Turn Off"), role: .destructive) { drive.enabled = false }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Changes on this device will stop syncing. Existing data on this device and in Google Drive will be kept. Turning sync on again will merge changes."))
        }
        .confirmationDialog(L10n.text("Disconnect Google Account"), isPresented: $confirmingDisconnect, titleVisibility: .visible) {
            Button(L10n.text("Disconnect Google Account"), role: .destructive) { Task { await drive.disconnect() } }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("Changes on this device will stop syncing. Existing data on this device and in Google Drive will be kept. Turning sync on again will merge changes."))
        }
    }
}

/// Google Drive on a page of its own, from Settings › Data & Storage.
struct GoogleDriveSettingsView: View {
    var body: some View {
        List { GoogleDriveSyncSection() }
            .listStyle(.insetGrouped)
            .navigationTitle(L10n.text("Google Drive"))
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// The Data & Storage row: the account's state at a glance.
struct GoogleDriveSettingsLink: View {
    @Environment(AppEnvironment.self) private var env
    var body: some View {
        NavigationLink { GoogleDriveSettingsView() } label: {
            LabeledContent {
                Text(env.driveSync.account == nil ? L10n.text("Not Connected") : env.driveSync.enabled ? L10n.text("On") : L10n.text("Off"))
            } label: {
                Label(L10n.text("Google Drive"), systemImage: "externaldrive.badge.icloud")
            }
        }
        .accessibilityIdentifier("settings.googleDriveLink")
    }
}
