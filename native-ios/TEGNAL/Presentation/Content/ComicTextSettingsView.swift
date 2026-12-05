import SwiftUI

/// Translation settings → Comic Text Recognition: downloads and deletes the models that find comic
/// lettering and read Japanese. AI translation of a Japanese work needs them; with them, other
/// languages and image mode are read balloon by balloon too (Apple's text recognition reads each
/// block), and without them those keep reading the whole page with Apple's text recognition.
struct ComicTextSettingsView: View {
    @State private var store = ComicTextModelStore.shared
    @State private var deleting = false

    /// The settings row's value.
    static func status(installed: Bool) -> String {
        L10n.text(installed ? "Downloaded" : "Not Downloaded")
    }

    var body: some View {
        Form {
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.text("comicText.settings.footer"))
                    if let listing = store.installed ?? store.offered {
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
            Text(L10n.text("comicText.delete.message"))
        }
    }
}

/// Shown when AI translation starts (comics in any language, image mode) before the comic text models are here:
/// it cannot run without them, so this downloads them and then starts it.
struct ComicTextDownloadPrompt: View {
    @Environment(\.dismiss) private var dismiss
    @State private var store = ComicTextModelStore.shared
    /// Called once the models are installed, after the prompt closes.
    let ready: () -> Void

    private var busy: Bool { store.isBusy && store.phase != .loadingList }

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 44, weight: .regular))
                .foregroundStyle(.tint)
                .padding(.top, 28)
                .accessibilityHidden(true)
            VStack(spacing: 8) {
                Text(L10n.text("Download the Model for AI Translation"))
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)
                Text(L10n.text("comicText.prompt.body"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            VStack(spacing: 10) {
                switch store.phase {
                case .downloading(let done):
                    ProgressView(value: done).accessibilityIdentifier("comicText.prompt.progress")
                    Button(L10n.text("Cancel")) { store.cancel() }
                case .installing:
                    ProgressView { Text(L10n.text("Preparing the model…")).font(.footnote) }
                default:
                    if case .failed(let message) = store.phase {
                        Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    }
                    Button { store.download() } label: {
                        Text(downloadTitle).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.phase == .loadingList)
                    .accessibilityIdentifier("comicText.prompt.download")
                    Button(L10n.text("Not Now")) { dismiss() }
                        .accessibilityIdentifier("comicText.prompt.later")
                }
            }
            if let listing = store.offered {
                Text(L10n.text("Made by %@. It runs on this device; images are not sent anywhere.", listing.credit))
                    .font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 16)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(busy)
        .task { if store.offered == nil, store.installed == nil { store.loadList() } }
        .onChange(of: store.installed) { _, installed in
            guard installed != nil else { return }
            dismiss()
            ready()
        }
    }

    private var downloadTitle: String {
        guard let size = store.offered?.size else { return L10n.text("Download Model") }
        return L10n.text("Download (%@)", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
    }
}
