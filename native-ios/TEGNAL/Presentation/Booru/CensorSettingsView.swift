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

    /// A finished veil, without making one.
    func cachedVeil(_ image: UIImage) -> UIImage? { cache.object(forKey: image) }

    /// The veil at about the size of the picture it stands for, so a page laid out by its picture's size keeps its place.
    func veilSized(_ image: UIImage) -> UIImage? {
        guard let veiled = veilNow(image)?.cgImage, image.size.width > 0 else { return nil }
        return UIImage(cgImage: veiled, scale: CGFloat(veiled.width) / image.size.width, orientation: .up)
    }
}

/// A picture from any mode as grids, cards and covers show it: the picture itself, or while Censor is on only a strong
/// blur of it (nothing is checked). `content` gets nil until the blur is ready, so the picture never shows uncovered.
struct CensorVeiled<Content: View>: View {
    let image: UIImage?
    @ViewBuilder let content: (UIImage?) -> Content
    @SwiftUI.AppStorage(CensorSettings.enabledKey, store: ReaderPreferences.booruDefaults) private var censored = false
    @State private var veiled: (source: UIImage, veil: UIImage)?

    init(_ image: UIImage?, @ViewBuilder content: @escaping (UIImage?) -> Content) {
        self.image = image
        self.content = content
    }

    var body: some View {
        content(shown)
            .task(id: censored ? image.map(ObjectIdentifier.init) : nil) {
                guard censored, let image, shown == nil else { return }
                if let made = await CensorVeil.shared.veil(image), !Task.isCancelled { veiled = (image, made) }
            }
    }

    private var shown: UIImage? {
        guard censored else { return image }
        guard let image else { return nil }
        if let veiled, veiled.source === image { return veiled.veil }
        return CensorVeil.shared.cachedVeil(image)
    }
}

/// The Censor row in every mode's Start & Safe Mode page. One setting covers every mode.
struct CensorSettingsLink: View {
    private var settings: CensorSettings { CensorState.shared.settings }
    var body: some View {
        Section {
            NavigationLink { CensorSettingsView() } label: {
                LabeledContent {
                    Text(settings.enabled ? CensorStyle.selectionTitle(settings.selection) : L10n.text("settings.value.off"))
                } label: {
                    Label(L10n.text("Censor"), systemImage: "checkerboard.rectangle")
                }
            }.accessibilityIdentifier("censor.settingsLink")
        } footer: {
            Text(L10n.text("censor.link.footer"))
        }
    }
}

/// The censor settings being edited, saved on every change so every mode follows at once.
@MainActor @Observable
final class CensorSettingsModel {
    let state = CensorState.shared
    var settings: CensorSettings {
        get { state.settings }
        set { state.edit(newValue) }
    }
    let models = CensorModelStore.shared

    func recipe(_ id: String) -> Binding<CensorRecipe> {
        Binding(get: { self.settings.recipe(for: id) }, set: { self.settings.setRecipe($0, for: id) })
    }
    func layer(_ layerID: String, in recipeID: String) -> Binding<CensorLayer>? {
        guard settings.recipe(for: recipeID).layers.contains(where: { $0.id == layerID }) else { return nil }
        return Binding(
            get: { self.settings.recipe(for: recipeID).layers.first { $0.id == layerID } ?? CensorLayer(id: layerID, blocks: []) },
            set: { new in
                var recipe = self.settings.recipe(for: recipeID)
                guard let index = recipe.layers.firstIndex(where: { $0.id == layerID }) else { return }
                recipe.layers[index] = new
                self.settings.setRecipe(recipe, for: recipeID)
            })
    }

    /// Model classes by model id: the listed and installed models, or the published ones before the list loads.
    var classes: [String: [String]] {
        var all = CensorPart.publishedClasses
        for listing in models.models { all[listing.id] = listing.classes }
        return all
    }
    /// Every block some model finds, in catalog order.
    var availableBlocks: [CensorPart] { CensorPart.parts(for: Set(classes.values.flatMap { $0 })) }
    /// A block whose models are not downloaded yet.
    func waitsForModel(_ part: CensorPart) -> Bool {
        let installed = Set(models.installed.flatMap(\.classes))
        return Set(part.classNames).isDisjoint(with: installed)
    }
    func modelTitles(_ part: CensorPart) -> String {
        part.models(in: classes).map { id in models.models.first { $0.id == id }?.title ?? id }.joined(separator: ", ")
    }
}

/// Names, symbols and colors for presets, effects and blocks.
enum CensorStyle {
    static func selectionTitle(_ id: String) -> String {
        id == CensorPreset.customID ? L10n.text("censor.advanced") : CensorPreset.named(id)?.title ?? id
    }
    static func symbol(_ effect: CensorEffect) -> String {
        switch effect {
        case .mosaic: "checkerboard.rectangle"
        case .blur: "drop.fill"
        case .black: "square.fill"
        case .band: "minus.rectangle.fill"
        }
    }
    static func tint(_ effect: CensorEffect) -> Color {
        switch effect {
        case .mosaic: .orange
        case .blur: .blue
        case .black: .gray
        case .band: .indigo
        }
    }
    static func symbol(_ part: CensorPart) -> String {
        switch part.id {
        case "eyes": return "eye.fill"
        case "feet": return "shoeprints.fill"
        case "head", "femaleFace", "maleFace": return "person.crop.circle.fill"
        case "wings": return "bird.fill"
        default: break
        }
        switch part.category {
        case .explicit: return "exclamationmark.triangle.fill"
        case .body: return "figure.stand"
        case .pose: return "figure.cooldown"
        case .head: return "pawprint.fill"
        case .act: return "hand.raised.fill"
        case .other: return "sparkles"
        }
    }
    static func tint(_ category: CensorPartCategory) -> Color {
        switch category {
        case .explicit: .red
        case .body: .orange
        case .pose: .pink
        case .head: .teal
        case .act: .purple
        case .other: .mint
        }
    }
    /// One line saying what a layer does.
    static func summary(_ layer: CensorLayer) -> String {
        guard layer.enabled else { return L10n.text("settings.value.off") }
        var parts = layer.effect == .band ? [layer.effect.title] : [layer.effect.title, layer.effectiveShape.title]
        if layer.mode == .keep { parts.append(CensorMode.keep.title) }
        if !layer.overlayText.isEmpty { parts.append("“" + layer.overlayText + "”") }
        parts.append(L10n.text("censor.blocks.count", String(layer.blocks.count)))
        return parts.joined(separator: " · ")
    }
}

// MARK: - Main page

struct CensorSettingsView: View {
    @State private var model = CensorSettingsModel()
    @State private var detail: String?
    @State private var editing = false
    @State private var breaking = false

    var body: some View {
        @Bindable var model = model
        let models = model.models
        let held = model.state.locked
        List {
            if held {
                Section {
                    Label(L10n.text("censor.locked.title"), systemImage: "lock.fill")
                    Button(L10n.text("censor.locked.release"), role: .destructive) { breaking = true }
                        .accessibilityIdentifier("censor.locked.release")
                } footer: {
                    Text(L10n.text("censor.locked.footer"))
                }
            }
            Section {
                Toggle(isOn: $model.settings.enabled) {
                    Label(L10n.text("Censor Images"), systemImage: "checkerboard.rectangle")
                }
                .disabled(held || (models.installed.isEmpty && !model.settings.enabled))
                .accessibilityIdentifier("censor.enabled")
            } footer: {
                Text(L10n.text(models.installed.isEmpty ? "Download a detection model below to turn this on." : "censor.enabled.footer"))
            }
            Section {
                CensorPreview(model: model, recipe: model.settings.recipe, height: 260)
            } footer: {
                Text(L10n.text("Shown on TEGNAL's own illustration. Touch and hold to see it uncovered."))
            }
            if !models.missing.isEmpty { CensorDownloadSection(models: models) }
            Section {
                ForEach(CensorPreset.all) { preset in
                    CensorChoiceRow(symbol: preset.symbol, tint: .accentColor, title: preset.title, summary: preset.summary,
                                    edited: model.settings.isEdited(preset.id), selected: model.settings.selection == preset.id,
                                    select: { model.settings.selection = preset.id }, open: { detail = preset.id })
                        .accessibilityIdentifier("censor.preset." + preset.id)
                        .disabled(held)
                }
            } header: { Text(L10n.text("censor.presets")) } footer: { Text(L10n.text("censor.presets.footer")) }
            Section {
                CensorChoiceRow(symbol: "square.stack.3d.up.fill", tint: .purple, title: L10n.text("censor.advanced"),
                                summary: L10n.text("censor.layers.count", String(model.settings.custom.layers.count)),
                                edited: false, selected: model.settings.selection == CensorPreset.customID,
                                select: { model.settings.selection = CensorPreset.customID }, open: { editing = true })
                    .accessibilityIdentifier("censor.preset.custom")
                    .disabled(held)
            } header: { Text(L10n.text("censor.advanced")) } footer: { Text(L10n.text("censor.advanced.footer")) }
            Section {
                NavigationLink { CensorModelsView(model: model) } label: {
                    LabeledContent(L10n.text("Detection Models"), value: "\(models.installed.count)/\(max(models.models.count, models.installed.count))")
                }
                .disabled(held)
                .accessibilityIdentifier("censor.models")
            }
            if case .failed(let message) = models.phase {
                Section {
                    Text(message).foregroundStyle(.secondary)
                    Button(L10n.text("Try Again")) { models.loadList() }
                }
            }
        }
        .navigationTitle(L10n.text("Censor")).navigationBarTitleDisplayMode(.inline)
        .alert(L10n.text("censor.locked.confirm"), isPresented: $breaking) {
            Button(L10n.text("censor.locked.release"), role: .destructive) { model.state.releaseByPerson() }
            Button(L10n.text("Cancel"), role: .cancel) {}
        } message: {
            Text(L10n.text("censor.locked.confirmBody"))
        }
        .navigationDestination(item: $detail) { CensorPresetView(model: model, presetID: $0) }
        .navigationDestination(isPresented: $editing) { CensorRecipeEditor(model: model) }
        .onAppear { if models.available.isEmpty { models.loadList() } }
    }
}

/// A preset or Advanced: tapping the row chooses it, the button at its end opens its page.
private struct CensorChoiceRow: View {
    let symbol: String
    let tint: Color
    let title: String
    let summary: String
    let edited: Bool
    let selected: Bool
    let select: () -> Void
    let open: () -> Void
    var body: some View {
        HStack(spacing: 12) {
            Button(action: select) {
                HStack(spacing: 12) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(tint.gradient, in: RoundedRectangle(cornerRadius: 7))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(title).foregroundStyle(.primary)
                            if edited {
                                Text(L10n.text("censor.edited")).font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 1)
                                    .background(Color.orange.opacity(0.18), in: Capsule()).foregroundStyle(.orange)
                            }
                        }
                        Text(summary).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Color.accentColor).opacity(selected ? 1 : 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: open) {
                Image(systemName: "slider.horizontal.3").font(.body)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.text("censor.details"))
        }
    }
}

private struct CensorDownloadSection: View {
    let models: CensorModelStore
    var body: some View {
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
            Text(L10n.text("censor.download.footer"))
        }
    }
}

// MARK: - Preset page

/// One preset: choose it, change each of its layers, or put it back. Its blocks can be switched off and on again;
/// new blocks and layers are added in Advanced.
struct CensorPresetView: View {
    let model: CensorSettingsModel
    let presetID: String
    @State private var confirmCopy = false
    @State private var copied = false

    var body: some View {
        let preset = CensorPreset.named(presetID)
        let recipe = model.settings.recipe(for: presetID)
        List {
            Section {
                CensorPreview(model: model, recipe: recipe, height: 220)
                if model.settings.selection != presetID {
                    Button(L10n.text("censor.preset.use"), systemImage: "checkmark.circle") { model.settings.selection = presetID }
                        .accessibilityIdentifier("censor.preset.use")
                } else {
                    Label(L10n.text("censor.preset.inUse"), systemImage: "checkmark.circle.fill").foregroundStyle(.secondary)
                }
            } footer: { if let preset { Text(preset.summary) } }
            ForEach(recipe.layers) { layer in
                if let binding = model.layer(layer.id, in: presetID) {
                    Section {
                        CensorLayerFields(model: model, layer: binding, original: preset?.recipe.layers.first { $0.id == layer.id }, structural: false)
                    } header: {
                        CensorLayerHeader(layer: binding)
                    }
                }
            }
            Section {
                Button(L10n.text("censor.preset.copy"), systemImage: "square.stack.3d.up") { confirmCopy = true }
                    .accessibilityIdentifier("censor.preset.copy")
                if model.settings.isEdited(presetID) {
                    Button(L10n.text("censor.preset.restore"), role: .destructive) {
                        if let preset { model.settings.setRecipe(preset.recipe, for: presetID) }
                    }.accessibilityIdentifier("censor.preset.restore")
                }
            } footer: { Text(L10n.text("censor.preset.copy.footer")) }
        }
        .navigationTitle(preset?.title ?? presetID).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(L10n.text("censor.preset.copy.confirm"), isPresented: $confirmCopy, titleVisibility: .visible) {
            Button(L10n.text("censor.preset.copy.replace"), role: .destructive) {
                model.settings.custom = CensorRecipe(layers: recipe.layers.map { $0.copy() })
                model.settings.selection = CensorPreset.customID
                copied = true
            }
        } message: { Text(L10n.text("censor.preset.copy.message")) }
        .navigationDestination(isPresented: $copied) { CensorRecipeEditor(model: model) }
    }
}

/// A layer's name and switch, above its fields.
private struct CensorLayerHeader: View {
    @Binding var layer: CensorLayer
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: CensorStyle.symbol(layer.effect)).foregroundStyle(CensorStyle.tint(layer.effect))
            Text(layer.displayTitle)
        }
    }
}

/// A layer's settings as list rows: blocks, mode, effect, area, words and fine tuning. `structural` lets blocks be added
/// and removed (Advanced); otherwise the original's blocks can only be switched off and on.
private struct CensorLayerFields: View {
    let model: CensorSettingsModel
    @Binding var layer: CensorLayer
    var original: CensorLayer?
    let structural: Bool
    @State private var finer = false
    @State private var picking = false

    var body: some View {
        let keep = layer.mode == .keep
        Toggle(L10n.text("Use This Layer"), isOn: $layer.enabled).accessibilityIdentifier("censor.layerEnabled")
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text(keep ? "Parts to Keep" : "Parts to Cover")).font(.footnote).foregroundStyle(.secondary)
            CensorBlockPills(model: model, layer: $layer, original: original, structural: structural, add: { picking = true })
        }
        .padding(.vertical, 4)
        .sheet(isPresented: $picking) { CensorBlockPicker(model: model, layer: $layer) }
        Picker(L10n.text("Mode"), selection: $layer.mode) {
            ForEach(CensorMode.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).accessibilityIdentifier("censor.mode")
        Picker(L10n.text("Effect"), selection: $layer.effect) {
            ForEach(CensorEffect.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.segmented).accessibilityIdentifier("censor.effect")
        if layer.effect != .band {
            Picker(L10n.text("Area"), selection: $layer.shape) {
                ForEach(CensorShape.allCases.filter { $0 != .outline && !(keep && $0 == .whole) }) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier("censor.shape")
        }
        LabeledContent(L10n.text("Repeated Words")) {
            TextField(L10n.text("censor.text.placeholder"), text: Binding(
                get: { layer.text }, set: { layer.text = String($0.prefix(CensorSettings.maximumText)) }))
                .multilineTextAlignment(.trailing).submitLabel(.done)
                .accessibilityIdentifier("censor.text")
        }
        DisclosureGroup(isExpanded: $finer) {
            if layer.effect.hasStrength {
                CensorShareRow(title: L10n.text("Strength"), value: $layer.strength, range: CensorSettings.strengthRange, identifier: "censor.strength")
            }
            CensorShareRow(title: L10n.text(keep ? "Visible Margin" : "Margin"), value: $layer.margin, range: CensorSettings.marginRange, identifier: "censor.margin")
            if !layer.overlayText.isEmpty && layer.effect != .band {
                CensorShareRow(title: L10n.text("Word Size"), value: $layer.textSize, range: CensorSettings.textSizeRange, identifier: "censor.textSize")
            }
        } label: { Text(L10n.text("Fine Tuning")) }
        .onChange(of: layer.mode) { _, mode in if mode == .keep && layer.shape == .whole { layer.shape = .box } }
    }
}

private struct CensorShareRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let identifier: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) { Text(value.formatted(.percent.precision(.fractionLength(1)))).monospacedDigit() }
            Slider(value: $value, in: range, step: 0.005)
        }.accessibilityIdentifier(identifier)
    }
}

/// The layer's blocks as pills. In Advanced each has a remove mark and a + pill adds more; on a preset's page the
/// original's blocks show, dimmed while switched off, and a tap switches them.
private struct CensorBlockPills: View {
    let model: CensorSettingsModel
    @Binding var layer: CensorLayer
    var original: CensorLayer?
    let structural: Bool
    let add: () -> Void

    var body: some View {
        let shown: [String] = structural ? layer.blocks : (original?.blocks ?? []) + layer.blocks.filter { !(original?.blocks ?? []).contains($0) }
        FlowLayout(spacing: 6) {
            ForEach(shown, id: \.self) { id in
                if let part = CensorPart.named(id) {
                    let on = layer.blocks.contains(id)
                    Button {
                        if on { layer.blocks.removeAll { $0 == id } } else { layer.blocks.append(id) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: CensorStyle.symbol(part)).font(.caption2.weight(.bold))
                            Text(part.title).font(.footnote.weight(.semibold)).lineLimit(1)
                            if structural { Image(systemName: "xmark").font(.caption2.weight(.bold)).opacity(0.7) }
                            if on && model.waitsForModel(part) { Image(systemName: "arrow.down.circle.fill").font(.caption2).accessibilityLabel(L10n.text("Model not downloaded")) }
                        }
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .foregroundStyle(on ? Color.white : Color.secondary)
                        .background(on ? AnyShapeStyle(CensorStyle.tint(part.category).gradient) : AnyShapeStyle(Color(uiColor: .tertiarySystemFill)), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(part.title)
                    .accessibilityValue(L10n.text(on ? "settings.value.on" : "settings.value.off"))
                    .accessibilityIdentifier("censor.block." + id)
                }
            }
            if structural {
                Button(action: add) {
                    Label(L10n.text("censor.block.add"), systemImage: "plus").font(.footnote.weight(.semibold))
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .overlay(Capsule().strokeBorder(Color.accentColor.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain).foregroundStyle(Color.accentColor)
                .accessibilityIdentifier("censor.block.add")
            }
        }
    }
}

/// Every block some model finds, by group: checked blocks are in the layer.
private struct CensorBlockPicker: View {
    let model: CensorSettingsModel
    @Binding var layer: CensorLayer
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        NavigationStack {
            List {
                let blocks = model.availableBlocks.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
                ForEach(CensorPartCategory.allCases) { category in
                    let group = blocks.filter { $0.category == category }
                    if !group.isEmpty {
                        Section {
                            ForEach(group) { part in
                                let on = layer.blocks.contains(part.id)
                                Button {
                                    if on { layer.blocks.removeAll { $0 == part.id } } else { layer.blocks.append(part.id) }
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: CensorStyle.symbol(part))
                                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                            .frame(width: 28, height: 28)
                                            .background(CensorStyle.tint(part.category).gradient, in: RoundedRectangle(cornerRadius: 7))
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(part.title).foregroundStyle(.primary)
                                            Text(model.waitsForModel(part) ? L10n.text("censor.block.needsModel", model.modelTitles(part)) : model.modelTitles(part))
                                                .font(.caption).foregroundStyle(model.waitsForModel(part) ? Color.orange : Color.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                            .font(.title3).foregroundStyle(on ? Color.accentColor : Color.secondary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(on ? .isSelected : [])
                                .accessibilityIdentifier("censor.pick." + part.id)
                            }
                        } header: {
                            HStack {
                                Text(category.title)
                                Spacer()
                                let allOn = group.allSatisfy { layer.blocks.contains($0.id) }
                                Button(L10n.text(allOn ? "Turn All Off" : "Turn All On")) {
                                    for part in group {
                                        if allOn { layer.blocks.removeAll { $0 == part.id } }
                                        else if !layer.blocks.contains(part.id) { layer.blocks.append(part.id) }
                                    }
                                }.font(.footnote).textCase(nil)
                            }
                        }
                    }
                }
            }
            .searchable(text: $query)
            .navigationTitle(L10n.text("censor.blocks")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.text("Done")) { dismiss() }.accessibilityIdentifier("censor.pick.done") } }
        }
    }
}

// MARK: - Advanced

/// Advanced: layers assembled from blocks, like actions in a shortcut. Each card is one layer, drawn over the cards below it.
struct CensorRecipeEditor: View {
    let model: CensorSettingsModel
    @State private var reordering = false
    @State private var renaming: String?
    @State private var newName = ""
    @State private var picking: String?
    @State private var confirmStart: String?

    private var recipeID: String { CensorPreset.customID }

    var body: some View {
        let recipe = model.settings.custom
        ScrollView {
            VStack(spacing: 0) {
                CensorPreview(model: model, recipe: recipe, height: 220)
                    .padding(.bottom, 8)
                if model.settings.selection != recipeID {
                    Button {
                        model.settings.selection = recipeID
                    } label: {
                        Label(L10n.text("censor.advanced.use"), systemImage: "checkmark.circle").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered).padding(.bottom, 12)
                    .accessibilityIdentifier("censor.advanced.use")
                }
                Text(L10n.text("censor.advanced.top")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4).padding(.bottom, 6)
                ForEach(Array(recipe.layers.enumerated()), id: \.element.id) { index, layer in
                    if let binding = model.layer(layer.id, in: recipeID) {
                        CensorLayerCard(model: model, layer: binding, number: index + 1,
                                        canMoveUp: index > 0, canMoveDown: index < recipe.layers.count - 1,
                                        move: { move(layer.id, by: $0) },
                                        duplicate: { duplicate(layer.id) },
                                        rename: { newName = layer.title; renaming = layer.id },
                                        delete: { delete(layer.id) },
                                        add: { picking = layer.id })
                        if index < recipe.layers.count - 1 {
                            Rectangle().fill(Color.secondary.opacity(0.35)).frame(width: 2, height: 14)
                        }
                    }
                }
                if recipe.layers.isEmpty {
                    Text(L10n.text("censor.advanced.empty")).font(.footnote).foregroundStyle(.secondary).padding(.vertical, 24)
                }
                Button {
                    var layer = CensorLayer(blocks: [])
                    layer.effect = .mosaic
                    var custom = model.settings.custom
                    custom.layers.append(layer)
                    model.settings.custom = custom
                    picking = layer.id
                } label: {
                    Label(L10n.text("censor.layer.add"), systemImage: "plus.circle.fill").font(.body.weight(.semibold)).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(recipe.layers.count >= CensorSettings.maximumLayers)
                .padding(.top, 16)
                .accessibilityIdentifier("censor.layer.add")
                Text(L10n.text("censor.advanced.bottom")).font(.caption).foregroundStyle(.secondary).padding(.top, 8)
            }
            .padding(16)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(L10n.text("censor.advanced")).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L10n.text("censor.reorder"), systemImage: "arrow.up.arrow.down") { reordering = true }
                        .disabled(recipe.layers.count < 2)
                    Menu(L10n.text("censor.advanced.startFrom")) {
                        ForEach(CensorPreset.all) { preset in Button(preset.title) { confirmStart = preset.id } }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityIdentifier("censor.advanced.menu")
            }
        }
        .sheet(isPresented: $reordering) { CensorLayerOrderView(model: model) }
        .sheet(item: Binding(get: { picking.map(PickTarget.init) }, set: { picking = $0?.id })) { target in
            if let binding = model.layer(target.id, in: recipeID) { CensorBlockPicker(model: model, layer: binding) }
        }
        .alert(L10n.text("censor.layer.rename"), isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField(L10n.text("censor.layer.rename.placeholder"), text: $newName)
            Button(L10n.text("Cancel"), role: .cancel) { renaming = nil }
            Button(L10n.text("Save")) {
                if let id = renaming, let binding = model.layer(id, in: recipeID) { binding.wrappedValue.title = String(newName.prefix(CensorSettings.maximumText)) }
                renaming = nil
            }
        }
        .confirmationDialog(L10n.text("censor.advanced.startFrom.confirm"), isPresented: Binding(get: { confirmStart != nil }, set: { if !$0 { confirmStart = nil } }), titleVisibility: .visible) {
            Button(L10n.text("censor.preset.copy.replace"), role: .destructive) {
                if let id = confirmStart, let preset = CensorPreset.named(id) {
                    model.settings.custom = CensorRecipe(layers: model.settings.recipe(for: preset.id).layers.map { $0.copy() })
                }
                confirmStart = nil
            }
        } message: { Text(L10n.text("censor.preset.copy.message")) }
    }

    private struct PickTarget: Identifiable { let id: String }

    private func move(_ id: String, by offset: Int) {
        var custom = model.settings.custom
        guard let index = custom.layers.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard custom.layers.indices.contains(target) else { return }
        custom.layers.swapAt(index, target)
        withAnimation { model.settings.custom = custom }
    }
    private func duplicate(_ id: String) {
        var custom = model.settings.custom
        guard custom.layers.count < CensorSettings.maximumLayers, let index = custom.layers.firstIndex(where: { $0.id == id }) else { return }
        var copy = custom.layers[index].copy()
        copy.kind = nil
        custom.layers.insert(copy, at: index + 1)
        withAnimation { model.settings.custom = custom }
    }
    private func delete(_ id: String) {
        var custom = model.settings.custom
        custom.layers.removeAll { $0.id == id }
        withAnimation { model.settings.custom = custom }
    }
}

/// One layer in Advanced, shaped like an action in a shortcut: a colored header with its effect, its blocks as pills,
/// and its settings as tokens.
private struct CensorLayerCard: View {
    let model: CensorSettingsModel
    @Binding var layer: CensorLayer
    let number: Int
    let canMoveUp: Bool
    let canMoveDown: Bool
    let move: (Int) -> Void
    let duplicate: () -> Void
    let rename: () -> Void
    let delete: () -> Void
    let add: () -> Void
    @State private var finer = false

    var body: some View {
        let keep = layer.mode == .keep
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: CensorStyle.symbol(layer.effect))
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(CensorStyle.tint(layer.effect).gradient, in: RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 1) {
                    Text(layer.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Text(L10n.text("censor.layer.number", String(number))).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $layer.enabled).labelsHidden()
                    .accessibilityLabel(layer.displayTitle).accessibilityIdentifier("censor.layerEnabled")
                Menu {
                    Button(L10n.text("censor.layer.up"), systemImage: "arrow.up") { move(-1) }.disabled(!canMoveUp)
                    Button(L10n.text("censor.layer.down"), systemImage: "arrow.down") { move(1) }.disabled(!canMoveDown)
                    Button(L10n.text("censor.layer.rename"), systemImage: "pencil", action: rename)
                    Button(L10n.text("censor.layer.duplicate"), systemImage: "plus.square.on.square", action: duplicate)
                    Button(L10n.text("Delete"), systemImage: "trash", role: .destructive, action: delete)
                } label: {
                    Image(systemName: "ellipsis").font(.body.weight(.semibold)).frame(width: 32, height: 32).contentShape(Rectangle())
                }
                .accessibilityLabel(L10n.text("censor.layer.actions"))
                .accessibilityIdentifier("censor.layer.menu")
            }
            HStack(spacing: 6) {
                CensorToken(title: layer.mode.title, tint: .accentColor) {
                    Picker(L10n.text("Mode"), selection: $layer.mode) { ForEach(CensorMode.allCases) { Text($0.title).tag($0) } }
                }
                Text(L10n.text(keep ? "censor.sentence.keep" : "censor.sentence.cover")).font(.footnote).foregroundStyle(.secondary)
            }
            CensorBlockPills(model: model, layer: $layer, original: nil, structural: true, add: add)
            FlowLayout(spacing: 6) {
                CensorToken(title: layer.effect.title, tint: CensorStyle.tint(layer.effect)) {
                    Picker(L10n.text("Effect"), selection: $layer.effect) { ForEach(CensorEffect.allCases) { Text($0.title).tag($0) } }
                }
                if layer.effect != .band {
                    CensorToken(title: layer.effectiveShape.title, tint: .secondary) {
                        Picker(L10n.text("Area"), selection: $layer.shape) {
                            ForEach(CensorShape.allCases.filter { $0 != .outline && !(keep && $0 == .whole) }) { Text($0.title).tag($0) }
                        }
                    }
                }
            }
            HStack {
                Image(systemName: "textformat").foregroundStyle(.secondary)
                TextField(L10n.text("censor.text.card"), text: Binding(get: { layer.text }, set: { layer.text = String($0.prefix(CensorSettings.maximumText)) }))
                    .font(.footnote).submitLabel(.done).accessibilityIdentifier("censor.text")
            }
            .padding(.horizontal, 10).padding(.vertical, 7)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
            DisclosureGroup(isExpanded: $finer) {
                VStack(spacing: 8) {
                    if layer.effect.hasStrength {
                        CensorShareRow(title: L10n.text("Strength"), value: $layer.strength, range: CensorSettings.strengthRange, identifier: "censor.strength")
                    }
                    CensorShareRow(title: L10n.text(keep ? "Visible Margin" : "Margin"), value: $layer.margin, range: CensorSettings.marginRange, identifier: "censor.margin")
                    if !layer.overlayText.isEmpty && layer.effect != .band {
                        CensorShareRow(title: L10n.text("Word Size"), value: $layer.textSize, range: CensorSettings.textSizeRange, identifier: "censor.textSize")
                    }
                }.padding(.top, 6)
            } label: { Text(L10n.text("Fine Tuning")).font(.footnote.weight(.semibold)) }
        }
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2).fill(CensorStyle.tint(layer.effect)).frame(width: 4).padding(.vertical, 14)
        }
        .opacity(layer.enabled ? 1 : 0.55)
        .onChange(of: layer.mode) { _, mode in if mode == .keep && layer.shape == .whole { layer.shape = .box } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("censor.layerCard")
    }
}

/// An inline parameter, as in a shortcut action: a tinted pill that opens a menu.
private struct CensorToken<Content: View>: View {
    let title: String
    let tint: Color
    @ViewBuilder let content: () -> Content
    var body: some View {
        Menu(content: content) {
            HStack(spacing: 3) {
                Text(title).font(.footnote.weight(.semibold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold))
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .foregroundStyle(tint == .secondary ? Color.primary : tint)
            .background((tint == .secondary ? Color.gray : tint).opacity(0.15), in: Capsule())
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
                        if let layer = model.settings.custom.layers.first(where: { $0.id == id }) {
                            HStack(spacing: 12) {
                                Image(systemName: CensorStyle.symbol(layer.effect))
                                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                                    .frame(width: 26, height: 26)
                                    .background(CensorStyle.tint(layer.effect).gradient, in: RoundedRectangle(cornerRadius: 6))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(layer.displayTitle)
                                    Text(CensorStyle.summary(layer)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }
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
                        var custom = model.settings.custom
                        let layers = custom.layers
                        custom.layers = order.compactMap { id in layers.first { $0.id == id } }
                        model.settings.custom = custom
                        dismiss()
                    }
                    .accessibilityIdentifier("censor.reorder.save")
                }
            }
            .onAppear { order = model.settings.custom.layers.map(\.id) }
        }
    }
}

// MARK: - Models

/// The detection models: what each finds, and download, update or delete.
struct CensorModelsView: View {
    let model: CensorSettingsModel
    @State private var deleting: CensorModelListing?

    var body: some View {
        let models = model.models
        List {
            if !models.missing.isEmpty { CensorDownloadSection(models: models) }
            ForEach(models.models) { listing in
                let installed = models.installedCopy(of: listing) != nil
                Section {
                    LabeledContent(L10n.text("Size"), value: ByteCountFormatter.string(fromByteCount: Int64(listing.size), countStyle: .file))
                    if !listing.license.isEmpty { LabeledContent(L10n.text("License"), value: listing.license) }
                    let blocks = CensorPart.parts(for: Set(listing.classes)).map(\.title)
                    if !blocks.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.text("censor.model.finds")).font(.footnote).foregroundStyle(.secondary)
                            Text(blocks.joined(separator: ", ")).font(.footnote)
                        }
                    }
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
                            Button(L10n.text("Delete Model"), role: .destructive) { deleting = listing }
                                .disabled(model.state.locked)
                                .accessibilityIdentifier("censor.deleteModel")
                        }
                    }
                } header: {
                    HStack {
                        Text(listing.title)
                        if installed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.text("Made by %@. It runs on this device; images are not sent anywhere.", listing.credit))
                        if let source = URL(string: listing.source) { Link(L10n.text("Model Page"), destination: source) }
                    }
                }
            }
            if models.phase == .loadingList { Section { ProgressView() } }
        }
        .navigationTitle(L10n.text("Detection Models")).navigationBarTitleDisplayMode(.inline)
        .onAppear { if models.available.isEmpty { models.loadList() } }
        .confirmationDialog(L10n.text("Delete the Detection Model?"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button(L10n.text("Delete"), role: .destructive) { if let deleting { models.remove(deleting) }; deleting = nil }
        } message: {
            Text(L10n.text(models.installed.count > 1
                ? "The other models keep checking images; parts only this model finds are no longer covered."
                : "Censor turns off until you download a model again."))
        }
    }
}

// MARK: - Preview

/// TEGNAL's own all-ages illustration, covered as `recipe` would cover an image. The models run on it once; changes
/// to blocks, effects, order and modes only redraw. Touch and hold to see it uncovered.
struct CensorPreview: View {
    let model: CensorSettingsModel
    let recipe: CensorRecipe
    var height: CGFloat
    @State private var finds: [CensorDetection]?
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
        .task(id: "\(recipe.signature)#\(finds == nil ? 0 : 1)#\(installed)") {
            guard let finds, let image = Self.source?.cgImage else { return }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let layers = CensorEngine.assign(finds, to: recipe.layers)
            let drawn = await Task.detached(priority: .userInitiated) { CensorRenderer.compose(image, layers: layers) }.value
            guard !Task.isCancelled else { return }
            covered = drawn.map { UIImage(cgImage: $0) } ?? Self.source
        }
    }
}
