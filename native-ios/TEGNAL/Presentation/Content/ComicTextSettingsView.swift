import SwiftUI

/// Translation settings → Comic Text Recognition: downloads the models that read Japanese comic
/// lettering, and switches between them and Apple's text recognition.
struct ComicTextSettingsView: View {
    @State private var store = ComicTextModelStore.shared
    @SwiftUI.AppStorage(ComicTextPreferences.enabledKey) private var enabled = true
    @State private var deleting = false

    /// The settings row's value: off, on, or not downloaded.
    static func status(installed: Bool, enabled: Bool) -> String {
        L10n.text(!installed ? "Not Downloaded" : enabled ? "On" : "Off")
    }

    var body: some View {
        Form {
            Section {
                // Shown off until the models are here, whatever the saved choice.
                Toggle(isOn: Binding(get: { enabled && store.installed != nil }, set: { enabled = $0 })) {
                    SettingsHelpLabel("Read Comics with the Comic Models", help: "Japanese pages are read by models made for comic lettering: vertical balloons, furigana and stylized fonts. Off, Apple’s text recognition reads them as before. Other languages always use Apple’s.")
                }
                .disabled(store.installed == nil)
                .accessibilityIdentifier("comicText.enabled")
            } footer: {
                Text(L10n.text("Finds each balloon and caption, then reads its lettering whole. Japanese only. The models run on this device; pages are not sent anywhere."))
            }
            Section {
                if let listing = store.installed ?? store.offered {
                    LabeledContent(L10n.text("Model"), value: listing.title)
                    LabeledContent(L10n.text("Size"), value: ByteCountFormatter.string(fromByteCount: Int64(listing.size), countStyle: .file))
                    if !listing.license.isEmpty { LabeledContent(L10n.text("License"), value: listing.license) }
                }
                switch store.phase {
                case .downloading(let done):
                    HStack { ProgressView(value: done); Button(L10n.text("Cancel")) { store.cancel() }.buttonStyle(.borderless) }
                case .installing:
                    ProgressView { Text(L10n.text("Preparing the model…")) }
                case .loadingList:
                    ProgressView()
                default:
                    if store.installed == nil {
                        Button(L10n.text("Download Model"), systemImage: "arrow.down.circle") { store.download() }
                            .accessibilityIdentifier("comicText.download")
                    } else {
                        if store.updateAvailable {
                            Button(L10n.text("Update Model"), systemImage: "arrow.triangle.2.circlepath") { store.download() }
                        }
                        Button(L10n.text("Delete Model"), role: .destructive) { deleting = true }
                            .accessibilityIdentifier("comicText.delete")
                    }
                }
                if case .failed(let message) = store.phase {
                    Text(message).font(.footnote).foregroundStyle(.red)
                }
            } header: { Text(L10n.text("Model")) } footer: {
                if let listing = store.installed ?? store.offered {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Made by %@. It runs on this device; images are not sent anywhere.", listing.credit))
                        if let source = URL(string: listing.source) { Link(L10n.text("Model Page"), destination: source) }
                    }
                }
            }
        }
        .navigationTitle(L10n.text("Comic Text Recognition")).navigationBarTitleDisplayMode(.inline)
        .task { if store.offered == nil { store.loadList() } }
        .confirmationDialog(L10n.text("Delete the Comic Text Models?"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { store.remove() }
        } message: {
            Text(L10n.text("Japanese pages are read with Apple’s text recognition until you download them again."))
        }
    }
}
