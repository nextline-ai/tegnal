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
    private var enabled: Bool { CensorState.shared.settings.enabled }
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
            Text(L10n.text("Covers explicit parts of images on this device. While it is on, Comics Mode and Video Mode are closed, as in Safe Mode."))
        }
    }
}

/// The censor settings being edited, saved on every change so the viewer and thumbnails follow at once.
@MainActor @Observable
final class CensorSettingsModel {
    let state = CensorState.shared
    var settings: CensorSettings {
        get { state.settings }
        set { state.settings = newValue }
    }
    let models = CensorModelStore.shared

    /// Layers for every model listed or installed, top first.
    var layers: [CensorLayer] {
        get { settings.layers(for: models.models.map(\.id)) }
        set { settings.layers = newValue }
    }
    func binding(_ modelID: String) -> Binding<CensorLayer> {
        Binding(get: { self.settings.layer(modelID) }, set: { self.settings.update($0) })
    }
    func listing(_ modelID: String) -> CensorModelListing? { models.models.first { $0.id == modelID } }
    func resetLayers() { settings.layers = CensorSettings.defaultLayers }
}

/// How Settings names and draws each published model's layer.
enum CensorLayerStyle {
    static func title(_ modelID: String, listing: CensorModelListing?) -> String {
        switch modelID {
        case "deepghs-eye-v1-n": L10n.text("censor.layer.eyes")
        case "booru-yolo-aa22": L10n.text("censor.layer.body")
        case "deepghs-censor-v1-n", "deepghs-censor-v1-s": L10n.text("censor.layer.exposed")
        case "foot-anime-v3": L10n.text("censor.layer.feet")
        default: listing?.title ?? modelID
        }
    }
    static func symbol(_ modelID: String) -> String {
        switch modelID {
        case "deepghs-eye-v1-n": "eye.fill"
        case "booru-yolo-aa22": "figure.stand"
        case "foot-anime-v3": "shoeprints.fill"
        default: "exclamationmark.shield.fill"
        }
    }
    static func tint(_ modelID: String) -> Color {
        switch modelID {
        case "deepghs-eye-v1-n": .indigo
        case "booru-yolo-aa22": .orange
        case "foot-anime-v3": .teal
        default: .red
        }
    }
    /// One line saying what the layer does, for its row.
    static func summary(_ layer: CensorLayer, classes: [String]) -> String {
        guard layer.enabled else { return L10n.text("settings.value.off") }
        var parts = layer.effect == .band ? [layer.effect.title] : [layer.effect.title, layer.effectiveShape.title]
        if layer.mode == .keep { parts.append(CensorMode.keep.title) }
        if !layer.overlayText.isEmpty { parts.append("“" + layer.overlayText + "”") }
        let all = CensorPart.parts(for: Set(classes))
        let on = all.filter { !layer.disabledParts.contains($0.id) }.count
        if on < all.count { parts.append(L10n.text("%@ of %@ parts", String(on), String(all.count))) }
        return parts.joined(separator: " · ")
    }
}

struct CensorSettingsView: View {
    @State private var model = CensorSettingsModel()
    @State private var confirmReset = false
    /// Reordering happens in its own sheet with handles, as folders and websites are reordered elsewhere in the app.
    @State private var reordering = false

    var body: some View {
        @Bindable var model = model
        let models = model.models
        List {
            Section {
                Toggle(isOn: $model.settings.enabled) {
                    Label(L10n.text("Censor Images"), systemImage: "checkerboard.rectangle")
                }
                .disabled(models.installed.isEmpty && !model.settings.enabled)
                .accessibilityIdentifier("censor.enabled")
            } footer: {
                Text(L10n.text(models.installed.isEmpty
                    ? "Download a detection model below to turn this on."
                    : "The viewer checks each image on this device and covers the parts chosen below. Until an image is checked, and if it cannot be, it stays strongly blurred. Thumbnails, animations and videos are blurred whole."))
            }
            Section {
                CensorPreview(model: model, height: 280)
            } footer: {
                Text(L10n.text("Shown on TEGNAL's own illustration. Touch and hold to see it uncovered."))
            }
            if !models.missing.isEmpty {
                Section {
                    let size = models.missing.reduce(0) { $0 + $1.size }
                    Button {
                        models.download(models.missing)
                    } label: {
                        Label(L10n.text("Download All Models (%@)", ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)),
                              systemImage: "arrow.down.circle.fill")
                    }
                    .disabled(models.isBusy)
                    .accessibilityIdentifier("censor.downloadAll")
                    if let progress = models.progressText { Text(progress).font(.footnote).foregroundStyle(.secondary) }
                } footer: {
                    Text(L10n.text("Each layer needs its own model. Download them all at once, or one at a time on each layer's page."))
                }
            }
            Section {
                ForEach($model.layers) { $layer in
                    NavigationLink {
                        CensorLayerView(model: model, modelID: layer.modelID)
                    } label: {
                        CensorLayerRow(model: model, layer: $layer)
                    }
                    .accessibilityIdentifier("censor.layer." + layer.modelID)
                }
            } header: {
                HStack {
                    Text(L10n.text("Layers"))
                    Spacer()
                    Button(L10n.text("censor.reorder")) { reordering = true }
                    .font(.footnote).textCase(nil)
                    .accessibilityIdentifier("censor.reorder")
                }
            } footer: {
                Text(L10n.text("censor.layers.footer.v2"))
            }
            if case .failed(let message) = models.phase {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button(L10n.text("Try Again")) { models.loadList() }
                }
            } else if models.phase == .loadingList {
                Section { ProgressView() }
            }
            Section {
                Button(L10n.text("Restore Default Layers"), role: .destructive) { confirmReset = true }
                    .accessibilityIdentifier("censor.reset")
            }
        }
        .sheet(isPresented: $reordering) { CensorLayerOrderView(model: model) }
        .navigationTitle(L10n.text("Censor")).navigationBarTitleDisplayMode(.inline)
        .onAppear { if models.available.isEmpty { models.loadList() } }
        .confirmationDialog(L10n.text("Restore Default Layers?"), isPresented: $confirmReset, titleVisibility: .visible) {
            Button(L10n.text("Restore"), role: .destructive) { model.resetLayers() }
        } message: {
            Text(L10n.text("Every layer's order, effect, mode and parts go back to how they started. Downloaded models stay."))
        }
    }
}

/// The layers' order, changed by their handles and kept only on Save (`FolderOrderView`'s pattern).
private struct CensorLayerOrderView: View {
    let model: CensorSettingsModel
    @Environment(\.dismiss) private var dismiss
    @State private var order: [String] = []
    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(order, id: \.self) { id in
                        HStack(spacing: 12) {
                            Image(systemName: CensorLayerStyle.symbol(id))
                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                .frame(width: 26, height: 26)
                                .background(CensorLayerStyle.tint(id).gradient, in: RoundedRectangle(cornerRadius: 6))
                            Text(CensorLayerStyle.title(id, listing: model.listing(id)))
                        }
                    }
                    .onMove { order.move(fromOffsets: $0, toOffset: $1) }
                } footer: {
                    Text(L10n.text("censor.reorder.footer"))
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle(L10n.text("censor.reorder")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L10n.text("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Save")) {
                        let layers = model.layers
                        model.layers = order.compactMap { id in layers.first { $0.modelID == id } }
                        dismiss()
                    }
                    .accessibilityIdentifier("censor.reorder.save")
                }
            }
            .onAppear { order = model.layers.map(\.modelID) }
        }
    }
}

private struct CensorLayerRow: View {
    let model: CensorSettingsModel
    @Binding var layer: CensorLayer
    var body: some View {
        let listing = model.listing(layer.modelID)
        let installed = listing.flatMap(model.models.installedCopy(of:)) != nil
        HStack(spacing: 12) {
            Image(systemName: CensorLayerStyle.symbol(layer.modelID))
                .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(CensorLayerStyle.tint(layer.modelID).gradient, in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(CensorLayerStyle.title(layer.modelID, listing: listing))
                Text(installed ? CensorLayerStyle.summary(layer, classes: listing?.classes ?? [])
                               : L10n.text("Model not downloaded"))
                    .font(.footnote).foregroundStyle(installed ? Color.secondary : Color.orange)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if installed {
                Toggle("", isOn: $layer.enabled).labelsHidden()
                    .accessibilityLabel(CensorLayerStyle.title(layer.modelID, listing: listing))
            }
        }
        .padding(.vertical, 2)
    }
}

/// One model's layer: what it does with its finds, how it covers, and which parts count.
struct CensorLayerView: View {
    let model: CensorSettingsModel
    let modelID: String
    @State private var finer = false
    @State private var deleting = false

    var body: some View {
        let layer = model.binding(modelID)
        let listing = model.listing(modelID)
        let installed = listing.flatMap(model.models.installedCopy(of:)) != nil
        let parts = CensorPart.parts(for: Set(listing?.classes ?? []))
        let keep = layer.wrappedValue.mode == .keep
        List {
            Section {
                CensorPreview(model: model, height: 220)
            }
            Section {
                Toggle(L10n.text("Use This Layer"), isOn: layer.enabled).accessibilityIdentifier("censor.layerEnabled")
            }
            Section {
                Picker(L10n.text("Mode"), selection: layer.mode) {
                    ForEach(CensorMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("censor.mode")
            } footer: {
                Text(L10n.text(keep
                    ? "Keep: only the parts chosen below stay as they are, and the effect covers everything else. When none is found, it covers the whole image."
                    : "Cover: the effect covers the parts chosen below."))
            }
            Section {
                Picker(L10n.text("Effect"), selection: layer.effect) {
                    ForEach(CensorEffect.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).accessibilityIdentifier("censor.effect")
                if layer.wrappedValue.effect != .band {
                    Picker(L10n.text("Area"), selection: layer.shape) {
                        ForEach(shapes(listing: listing, keep: keep)) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented).accessibilityIdentifier("censor.shape")
                }
                LabeledContent(L10n.text("Repeated Words")) {
                    TextField(L10n.text("censor.text.placeholder"), text: Binding(
                        get: { layer.wrappedValue.text },
                        set: { layer.wrappedValue.text = String($0.prefix(CensorSettings.maximumText)) }))
                        .multilineTextAlignment(.trailing)
                        .submitLabel(.done)
                        .accessibilityIdentifier("censor.text")
                }
                DisclosureGroup(isExpanded: $finer) {
                    if layer.wrappedValue.effect.hasStrength {
                        shareRow(L10n.text("Strength"), value: layer.strength, range: CensorSettings.strengthRange, identifier: "censor.strength")
                    }
                    shareRow(L10n.text(keep ? "Visible Margin" : "Margin"), value: layer.margin, range: CensorSettings.marginRange, identifier: "censor.margin")
                    if !layer.wrappedValue.overlayText.isEmpty && layer.wrappedValue.effect != .band {
                        shareRow(L10n.text("Word Size"), value: layer.textSize, range: CensorSettings.textSizeRange, identifier: "censor.textSize")
                    }
                } label: {
                    Text(L10n.text("Fine Tuning"))
                }
            } header: { Text(L10n.text("Effect")) } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if layer.wrappedValue.effect == .band {
                        Text(L10n.text("Band: finds side by side, such as a pair of eyes, are covered by one long black bar along them."))
                    }
                    Text(L10n.text("Repeated Words: shown again and again over the covered area. Leave empty for none."))
                    Text(L10n.text(keep
                        ? "Strength is the mosaic block or blur size. Visible Margin widens what stays visible around each kept part. Both are shares of the image's longer side."
                        : "Strength is the mosaic block or blur size. Margin widens the cover past each part. Both are shares of the image's longer side."))
                }
            }
            ForEach(CensorPartCategory.allCases) { category in
                let group = parts.filter { $0.category == category }
                if !group.isEmpty {
                    Section {
                        ForEach(group) { part in
                            Toggle(part.title, isOn: Binding(
                                get: { !layer.wrappedValue.disabledParts.contains(part.id) },
                                set: { on in
                                    if on { layer.wrappedValue.disabledParts.remove(part.id) } else { layer.wrappedValue.disabledParts.insert(part.id) }
                                })).accessibilityIdentifier("censor.part." + part.id)
                        }
                    } header: {
                        HStack {
                            Text(sectionTitle(category, single: Set(parts.map(\.category)).count == 1, keep: keep))
                            Spacer()
                            let allOn = group.allSatisfy { !layer.wrappedValue.disabledParts.contains($0.id) }
                            Button(L10n.text(allOn ? "Turn All Off" : "Turn All On")) {
                                for part in group {
                                    if allOn { layer.wrappedValue.disabledParts.insert(part.id) } else { layer.wrappedValue.disabledParts.remove(part.id) }
                                }
                            }.font(.footnote).textCase(nil)
                        }
                    } footer: {
                        if category == .act { Text(L10n.text("The model's author never described these; the names are TEGNAL's reading of what they find.")) }
                    }
                }
            }
            if let listing { modelSection(listing, installed: installed) }
        }
        .navigationTitle(CensorLayerStyle.title(modelID, listing: listing)).navigationBarTitleDisplayMode(.inline)
        .onChange(of: layer.wrappedValue.mode) { _, mode in
            if mode == .keep && layer.wrappedValue.shape == .whole { layer.wrappedValue.shape = .box }
        }
        .confirmationDialog(L10n.text("Delete the Detection Model?"), isPresented: $deleting, titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { if let listing { model.models.remove(listing) } }
        } message: {
            Text(L10n.text(model.models.installed.count > 1
                ? "The other models keep checking images; parts only this model finds are no longer covered."
                : "Censor turns off until you download a model again."))
        }
    }

    /// Part Outline only for models that draw outlines; Whole Image only when covering.
    private func shapes(listing: CensorModelListing?, keep: Bool) -> [CensorShape] {
        CensorShape.allCases.filter { shape in
            switch shape {
            case .outline: listing?.masks == true
            case .whole: !keep
            default: true
            }
        }
    }

    private func sectionTitle(_ category: CensorPartCategory, single: Bool, keep: Bool) -> String {
        let base = L10n.text(keep ? "Parts to Keep" : "Parts to Cover")
        return single ? base : base + " · " + category.title
    }

    private func shareRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(value.wrappedValue.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit() }
            Slider(value: value, in: range, step: 0.005)
        }.accessibilityIdentifier(identifier)
    }

    @ViewBuilder private func modelSection(_ listing: CensorModelListing, installed: Bool) -> some View {
        let models = model.models
        Section {
            LabeledContent(L10n.text("Model"), value: listing.title)
            LabeledContent(L10n.text("Size"), value: ByteCountFormatter.string(fromByteCount: Int64(listing.size), countStyle: .file))
            if !listing.license.isEmpty { LabeledContent(L10n.text("License"), value: listing.license) }
            switch models.phase {
            case .downloading(listing.id, let done):
                HStack { ProgressView(value: done); Button(L10n.text("Cancel")) { models.cancel() }.buttonStyle(.borderless) }
            case .installing(listing.id):
                ProgressView { Text(L10n.text("Preparing the model…")) }
            default:
                if !installed {
                    Button(L10n.text("Download Model"), systemImage: "arrow.down.circle") { models.download(listing) }
                        .disabled(models.isBusy).accessibilityIdentifier("censor.downloadModel")
                } else {
                    if models.updateAvailable(listing) {
                        Button(L10n.text("Update Model"), systemImage: "arrow.triangle.2.circlepath") { models.download(listing) }.disabled(models.isBusy)
                    }
                    Button(L10n.text("Delete Model"), role: .destructive) { deleting = true }
                        .accessibilityIdentifier("censor.deleteModel")
                }
            }
        } header: { Text(L10n.text("Detection Model")) } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text("Made by %@. It runs on this device; images are not sent anywhere.", listing.credit))
                if let source = URL(string: listing.source) { Link(L10n.text("Model Page"), destination: source) }
            }
        }
    }
}

/// TEGNAL's own all-ages illustration, covered as the current layers would cover an image. The models run on it
/// once; changes to effects, order, modes and parts only redraw. Touch and hold to see it uncovered.
struct CensorPreview: View {
    let model: CensorSettingsModel
    var height: CGFloat
    @State private var finds: [String: [CensorDetection]]?
    @State private var covered: UIImage?
    @State private var showsOriginal = false
    private static let source = UIImage(named: "StudyMascot-full-body")

    var body: some View {
        let installed = model.models.installed.map { "\($0.id)-\($0.version)" }.joined(separator: ",")
        ZStack {
            Color.black.opacity(0.85)
            if let image = showsOriginal ? Self.source : (covered ?? Self.source) {
                Image(uiImage: image).resizable().scaledToFit()
                    .opacity(covered == nil && !showsOriginal && !model.models.installed.isEmpty ? 0.35 : 1)
            }
            if model.models.installed.isEmpty {
                Label(L10n.text("Download a model to see the preview."), systemImage: "arrow.down.circle")
                    .font(.footnote.weight(.semibold)).padding(10).background(.thinMaterial, in: Capsule())
            } else if finds == nil {
                ProgressView()
            }
        }
        .frame(height: height).frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
        .contentShape(Rectangle())
        .onLongPressGesture(minimumDuration: 0.2, maximumDistance: 30, perform: {}, onPressingChanged: { showsOriginal = $0 })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("Preview"))
        .accessibilityIdentifier("censor.preview")
        .task(id: installed) {
            guard !model.models.installed.isEmpty, let image = Self.source?.cgImage else { finds = nil; covered = nil; return }
            finds = try? await CensorEngine.shared.previewFinds(image)
        }
        .task(id: "\(model.settings.signature)#\(finds == nil ? 0 : 1)#\(installed)") {
            guard let finds, let image = Self.source?.cgImage else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let layers = model.layers.compactMap { layer -> (layer: CensorLayer, finds: [CensorDetection])? in
                guard let found = finds[layer.modelID] else { return nil }
                let excluded = layer.excludedClassNames
                return (layer, found.filter { !excluded.contains($0.className) })
            }
            let drawn = await Task.detached(priority: .userInitiated) { CensorRenderer.compose(image, layers: layers) }.value
            guard !Task.isCancelled else { return }
            covered = drawn.map { UIImage(cgImage: $0) } ?? Self.source
        }
    }
}
