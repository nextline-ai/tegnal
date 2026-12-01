import SwiftUI

/// Strong-blur copies of thumbnails and held frames, made once per image.
final class CensorVeil: @unchecked Sendable {
    static let shared = CensorVeil()
    private let cache: NSCache<UIImage, UIImage> = {
        let cache = NSCache<UIImage, UIImage>()
        cache.countLimit = 512
        return cache
    }()

    /// Made here and now; for the viewer's single held frame.
    func veilNow(_ image: UIImage) -> UIImage? {
        if let done = cache.object(forKey: image) { return done }
        guard let source = image.cgImage, let veiled = CensorRenderer.veil(source) else { return nil }
        let made = UIImage(cgImage: veiled)
        cache.setObject(made, forKey: image)
        return made
    }

    /// Made off the main thread; for grids, where many arrive at once.
    func veil(_ image: UIImage) async -> UIImage? {
        if let done = cache.object(forKey: image) { return done }
        return await Task.detached(priority: .userInitiated) { self.veilNow(image) }.value
    }
}

/// The row in Image Mode's Start & Safe Mode page.
struct CensorSettingsLink: View {
    @SwiftUI.AppStorage(CensorSettings.enabledKey, store: ReaderPreferences.booruDefaults) private var enabled = false
    var body: some View {
        Section {
            NavigationLink { CensorSettingsView() } label: {
                LabeledContent {
                    Text(L10n.text(enabled ? "settings.value.on" : "settings.value.off"))
                } label: {
                    Label(L10n.text("Censor"), systemImage: "checkerboard.rectangle")
                }
            }.accessibilityIdentifier("censor.settingsLink")
        } footer: {
            Text(L10n.text("Covers explicit parts of images on this device."))
        }
    }
}

struct CensorSettingsView: View {
    @State private var models = CensorModelStore.shared
    @State private var deleting: CensorModelListing?
    private static let defaults = ReaderPreferences.booruDefaults
    @SwiftUI.AppStorage(CensorSettings.enabledKey, store: Self.defaults) private var enabled = false
    @SwiftUI.AppStorage(CensorSettings.effectKey, store: Self.defaults) private var effect = CensorEffect.mosaic.rawValue
    @SwiftUI.AppStorage(CensorSettings.shapeKey, store: Self.defaults) private var shape = CensorSettings.defaultShape.rawValue
    @SwiftUI.AppStorage(CensorSettings.strengthKey, store: Self.defaults) private var strength = CensorSettings.defaultStrength
    @SwiftUI.AppStorage(CensorSettings.marginKey, store: Self.defaults) private var margin = CensorSettings.defaultMargin
    /// Redraws the part toggles after "all on" or "all off".
    @State private var partsRevision = 0

    var body: some View {
        List {
            Section {
                Toggle(isOn: $enabled) {
                    Label(L10n.text("Censor Images"), systemImage: "checkerboard.rectangle")
                }
                .disabled(models.installed.isEmpty && !enabled)
                .accessibilityIdentifier("censor.enabled")
            } footer: {
                Text(L10n.text(models.installed.isEmpty
                    ? "Download a detection model below to turn this on."
                    : "The viewer checks each image on this device and covers the parts chosen below. Until an image is checked, and if it cannot be, it stays strongly blurred. Thumbnails, animations and videos are blurred whole."))
            }
            modelSection
            Section {
                Picker(L10n.text("Effect"), selection: $effect) {
                    ForEach(CensorEffect.allCases) { Text($0.title).tag($0.rawValue) }
                }.pickerStyle(.segmented).accessibilityIdentifier("censor.effect")
                Picker(L10n.text("Area"), selection: $shape) {
                    ForEach(CensorShape.allCases) { Text($0.title).tag($0.rawValue) }
                }.pickerStyle(.segmented).accessibilityIdentifier("censor.shape")
                if effect != CensorEffect.black.rawValue {
                    shareRow(L10n.text("Strength"), value: $strength, range: CensorSettings.strengthRange, identifier: "censor.strength")
                }
                if shape != CensorShape.whole.rawValue {
                    shareRow(L10n.text("Margin"), value: $margin, range: CensorSettings.marginRange, identifier: "censor.margin")
                }
            } header: { Text(L10n.text("Effect")) } footer: {
                Text(L10n.text("Part Outline follows the part where the model draws one. Box covers the whole box around each find, Whole Image covers everything once anything is found. Strength is the mosaic block or blur size and Margin widens the cover, both as a share of the image's longer side."))
            }
            ForEach(CensorPartCategory.allCases) { category in
                let parts = CensorPart.parts(for: offeredClasses).filter { $0.category == category }
                if !parts.isEmpty {
                    Section {
                        ForEach(parts) { PartToggle(part: $0) }
                    } header: {
                        HStack {
                            Text(category.title)
                            Spacer()
                            Button(L10n.text(parts.allSatisfy(isOn) ? "Turn All Off" : "Turn All On")) {
                                let value = !parts.allSatisfy(isOn)
                                for part in parts { Self.defaults.set(value, forKey: CensorSettings.partKey(part)) }
                                partsRevision += 1
                            }.font(.footnote).textCase(nil)
                        }
                    } footer: {
                        if category == .act { Text(L10n.text("The model's author never described these; the names are TEGNAL's reading of what they find.")) }
                    }
                    .id("\(category.rawValue)-\(partsRevision)")
                }
            }
        }
        .navigationTitle(L10n.text("Censor")).navigationBarTitleDisplayMode(.inline)
        .onAppear { if models.available.isEmpty { models.loadList() } }
        .confirmationDialog(L10n.text("Delete the Detection Model?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { listing in
            Button(L10n.text("Delete"), role: .destructive) { models.remove(listing) }
        } message: { listing in
            Text(L10n.text(models.installed.count > 1
                ? "The other models keep checking images; parts only this model finds are no longer covered."
                : "Censor turns off until you download a model again."))
        }
    }

    private func shareRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit() }
            Slider(value: value, in: range, step: 0.005)
        }.accessibilityIdentifier(identifier)
    }

    /// Classes of the models listed or installed: the parts list shows only what some model can find.
    private var offeredClasses: Set<String> { Set(models.models.flatMap(\.classes)) }
    private func isOn(_ part: CensorPart) -> Bool { Self.defaults.object(forKey: CensorSettings.partKey(part)) as? Bool ?? true }

    @ViewBuilder private var modelSection: some View {
        Section {
            ForEach(models.models) { listing in modelRow(listing) }
            switch models.phase {
            case .loadingList:
                ProgressView()
            case .failed(let message):
                Text(message).foregroundStyle(.secondary)
                Button(L10n.text("Try Again")) { models.loadList() }
            default:
                EmptyView()
            }
        } header: { Text(L10n.text("Detection Models")) } footer: {
            Text(L10n.text("Every downloaded model checks each image, and anything one of them finds is covered. More models cover more but take longer. They run on this device; images are not sent anywhere."))
        }
    }

    @ViewBuilder private func modelRow(_ listing: CensorModelListing) -> some View {
        let mine = models.installedCopy(of: listing)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(listing.title)
                    HStack(spacing: 6) {
                        Text(L10n.text("Made by %@", listing.credit))
                        if let source = URL(string: listing.source) { Link(L10n.text("Model Page"), destination: source) }
                    }.font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: Int64(listing.size), countStyle: .file))
                    .font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            }
            switch models.phase {
            case .downloading(listing.id, let done):
                HStack {
                    ProgressView(value: done)
                    Button(L10n.text("Cancel")) { models.cancel() }.buttonStyle(.borderless)
                }
            case .installing(listing.id):
                ProgressView { Text(L10n.text("Preparing the model…")) }
            default:
                HStack(spacing: 16) {
                    if mine == nil {
                        modelButton(L10n.text("Download Model"), symbol: "arrow.down.circle") { models.download(listing) }
                    } else {
                        Label(L10n.text("Installed"), systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.subheadline)
                        if models.updateAvailable(listing) {
                            modelButton(L10n.text("Update Model"), symbol: "arrow.triangle.2.circlepath") { models.download(listing) }
                        }
                        Spacer()
                        Button(L10n.text("Delete"), role: .destructive) { deleting = mine }.buttonStyle(.borderless)
                            .accessibilityIdentifier("censor.deleteModel." + listing.id)
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("censor.model." + listing.id)
    }

    private func modelButton(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .buttonStyle(.borderless)
            .disabled(isBusy)
    }
    private var isBusy: Bool {
        switch models.phase {
        case .downloading, .installing, .loadingList: true
        default: false
        }
    }
}

private struct PartToggle: View {
    let part: CensorPart
    @SwiftUI.AppStorage private var on: Bool
    init(part: CensorPart) {
        self.part = part
        _on = SwiftUI.AppStorage(wrappedValue: true, CensorSettings.partKey(part), store: ReaderPreferences.booruDefaults)
    }
    var body: some View {
        Toggle(part.title, isOn: $on).accessibilityIdentifier("censor.part." + part.id)
    }
}
