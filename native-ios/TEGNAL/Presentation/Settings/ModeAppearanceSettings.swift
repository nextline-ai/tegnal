import SwiftUI

/// Bindings resolve to the current mode; the two libraries keep independent preferences.
struct ModeAppearanceSettings: View {
    @Environment(AppEnvironment.self) private var env
    @SwiftUI.AppStorage("booru.fitThumbnails", store: ReaderPreferences.booruDefaults) private var fitThumbnails = false
    @SwiftUI.AppStorage(BooruImageQuality.thumbnailKey, store: ReaderPreferences.booruDefaults) private var thumbnailQuality = BooruImageQuality.automatic
    var body: some View {
        @Bindable var env = env
        Section(L10n.text("Appearance")) {
            Picker(L10n.text("Appearance"), selection: $env.appTheme) {
                ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            columnPicker("Folder Columns", selection: $env.folderColumns, identifier: "settings.folderColumns")
            columnPicker("Grid Columns", selection: $env.gridColumns, identifier: "settings.gridColumns",
                         note: env.mode == .manga && !env.mangaUsesLegacySingleColumn ? "1 Column is the tag list: a small cover with the work's tags beside it, and your saved tags first." : nil)
            Toggle(isOn: $env.removesGridPadding) {
                SettingsHelpLabel("Show Without Spacing", help: "Removes the gaps and outer margins around artwork and folder thumbnails.")
            }.accessibilityIdentifier("settings.noGridPadding")
            if env.mode == .booru {
                Toggle(isOn: $fitThumbnails) {
                    SettingsHelpLabel("Fit Entire Thumbnails", help: "Shows the whole image inside each thumbnail. When off, thumbnails fill the card and may crop the edges.")
                }
                HStack {
                    SettingsHelpLabel("Thumbnail Quality", help: "How large the pictures in grids load. Automatic uses the website’s thumbnails, in a sharper size where the website offers one. Low uses the smallest. High and Highest load larger pictures, which look sharper but use more data and take longer to load.")
                    Spacer()
                    Picker(L10n.text("Thumbnail Quality"), selection: $thumbnailQuality) {
                        ForEach(BooruImageQuality.thumbnailLevels) { Text($0.title).tag($0) }
                    }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("settings.thumbnailQuality")
                }
            }
            if env.mode == .manga {
                HStack {
                    SettingsHelpLabel("Preview Columns", help: "Automatic shows twice as many columns as the artwork grid. Choose a number to keep the preview layout fixed.")
                    Spacer()
                    Picker(L10n.text("Preview Columns"), selection: $env.mangaPreviewColumns) {
                        Text(L10n.text("Automatic (2× Grid)")).tag(0)
                        ForEach(1...10, id: \.self) { Text(String($0)).tag($0) }
                    }.labelsHidden().pickerStyle(.menu).accessibilityIdentifier("settings.previewColumns")
                }
                Picker(L10n.text("Preview Rows per Page"), selection: $env.mangaPreviewRows) {
                    ForEach(1...10, id: \.self) { Text(String($0)).tag($0) }
                }.pickerStyle(.menu).accessibilityIdentifier("settings.previewRows")
                Toggle(L10n.text("Show Work Titles"), isOn: $env.showsMangaTitles).accessibilityIdentifier("settings.showMangaTitles")
                Toggle(L10n.text("Show Work Artists"), isOn: $env.showsMangaArtists).accessibilityIdentifier("settings.showMangaArtists")
                Toggle(isOn: $env.showsMangaCategories) {
                    SettingsHelpLabel("Show Work Categories", help: "Shows each work's category, such as doujinshi or manga, in the bottom-left corner of its thumbnail.")
                }.accessibilityIdentifier("settings.showMangaCategories")
                Toggle(isOn: $env.mangaUsesLegacySingleColumn) {
                    SettingsHelpLabel("Use Legacy 1 Column", help: "1 Column shows one large cover in each row, as before, instead of the tag list.")
                }.accessibilityIdentifier("settings.legacySingleColumn")
            }
        }
    }
    private func columnPicker(_ title: String, selection: Binding<Int>, identifier: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SettingsHelpLabel(title, help: "Automatic fits the columns to the screen, and cards grow a little on larger screens such as iPad. A number sets the columns on a phone; larger screens add columns in proportion.").font(.subheadline)
            Picker(L10n.text(title), selection: selection) {
                Text(L10n.text("Automatic")).tag(0)
                ForEach(1...5, id: \.self) { Text(String($0)).tag($0) }
            }.pickerStyle(.segmented).accessibilityIdentifier(identifier)
            if let note { Text(L10n.text(note)).font(.footnote).foregroundStyle(.secondary) }
        }.padding(.vertical, 4)
    }
}
