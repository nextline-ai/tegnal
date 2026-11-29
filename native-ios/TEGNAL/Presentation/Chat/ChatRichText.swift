import SwiftUI
import UIKit

/// How novel mode sets its page (§8.3).
enum ChatNovelStyle {
    /// The body size before Dynamic Type: a step above chat bubbles (17).
    static let bodySize: CGFloat = 18
    /// Extra space between lines, as a share of the body size: lines sit about 1.7 apart.
    static let lineSpacing: CGFloat = 0.5
    /// Between paragraphs: about one line.
    static let blockGap: CGFloat = 20
    /// The widest the text runs (about 34 Hangul or 70 Latin characters a line) on iPad and Mac.
    static let measure: CGFloat = 640
    /// Narration: a soft grey that still reads easily; dialogue is the full text colour (white in the dark).
    static let narration = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.6) : UIColor(white: 0, alpha: 0.55) })
    static let dialogue = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .white : .label })
}

/// An answer drawn as Markdown (§7.7) with the bot's pictures where it wrote `<img name="…">` (§7.5). In novel style
/// (§8.3) the text is larger and airier and dialogue stands out from narration.
struct ChatRichText: View {
    enum Style { case chat, novel }
    let text: String
    var images: [ChatBotImage] = []
    var tint: Color = .accentColor
    /// Narration (a start's situation) reads quieter.
    var secondary = false
    var style: Style = .chat
    @ScaledMetric(relativeTo: .body) private var novelSize = ChatNovelStyle.bodySize

    private var novel: Bool { style == .novel }
    private var bodyFont: Font { novel ? .system(size: novelSize) : .body }

    var body: some View {
        let blocks = ChatMarkdown.blocks(ChatImageTags.hidingIncomplete(text))
        VStack(alignment: .leading, spacing: novel ? ChatNovelStyle.blockGap * novelSize / ChatNovelStyle.bodySize : 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(block) }
        }
        .foregroundStyle(secondary ? .secondary : .primary)
    }

    @ViewBuilder private func view(_ block: ChatMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            if novel {
                inline(text, font: .system(size: novelSize * (level <= 1 ? 1.3 : level == 2 ? 1.15 : 1.0), weight: .semibold), plain: true)
                    .padding(.top, level <= 2 ? novelSize * 0.4 : 0)
            } else {
                inline(text, font: level <= 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
            }
        case .paragraph(let text):
            inline(text, font: bodyFont)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(tint.opacity(0.5)).frame(width: 3)
                inline(text, font: bodyFont).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: novel ? 8 : 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ordered ? "\(start + index)." : "•").font(bodyFont.monospacedDigit()).foregroundStyle(.secondary)
                        inline(item, font: bodyFont)
                    }
                }
            }
        case .code(_, let text, _) where novel:
            // On the novel page a status window wraps: its lines are short prose, and sideways scrolling hides them.
            Text(ChatImageTags.plain(text))
                .font(.system(size: novelSize * 0.8, design: .monospaced))
                .lineSpacing(3)
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint.opacity(0.25)))
                .accessibilityIdentifier("chat.codeBlock")
        case .code(_, let text, _):
            // Status windows in a chat bubble keep their columns and scroll sideways.
            ScrollView(.horizontal) {
                Text(ChatImageTags.plain(text))
                    .font(novel ? .system(size: novelSize * 0.8, design: .monospaced) : .system(.footnote, design: .monospaced))
                    .lineSpacing(novel ? 3 : 0)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(novel ? 14 : 12)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(novel ? tint.opacity(0.25) : .clear))
            .accessibilityIdentifier("chat.codeBlock")
        case .rule:
            if novel {
                Text("⁂").font(.system(size: novelSize)).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.vertical, 4)
            } else {
                Divider().padding(.vertical, 4)
            }
        }
    }

    /// One block's text, with any pictures in it set between the lines.
    @ViewBuilder private func inline(_ text: String, font: Font, plain: Bool = false) -> some View {
        let pieces = ChatImageTags.pieces(text, known: { name in images.contains { $0.name == name } })
        if pieces.count == 1, case .text(let only) = pieces[0] {
            line(only, font: font, plain: plain)
        } else {
            VStack(alignment: .leading, spacing: novel ? 14 : 8) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .text(let part):
                        let trimmed = part.trimmingCharacters(in: .newlines)
                        if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty { line(trimmed, font: font, plain: plain) }
                    case .image(let name):
                        if let link = images.first(where: { $0.name == name })?.link { ChatBotPicture(url: link, name: name) }
                    }
                }
            }
        }
    }

    private func line(_ text: String, font: Font, plain: Bool) -> some View {
        Text(novel && !plain && !secondary ? Self.novelAttributed(text) : Self.attributed(text))
            .font(font)
            .lineSpacing(novel ? novelSize * ChatNovelStyle.lineSpacing : 0)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Inline Markdown (bold, italics, code, links); line breaks kept.
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }

    /// Novel mode: the same, with dialogue in the full text colour and narration in grey (`ChatNovel`). The colouring reads
    /// the text as drawn (Markdown marks gone), one block at a time.
    static func novelAttributed(_ text: String) -> AttributedString {
        var result = attributed(text)
        var index = result.startIndex
        for segment in ChatNovel.segments(String(result.characters)) {
            let end = result.characters.index(index, offsetBy: segment.text.count)
            result[index..<end].foregroundColor = segment.dialogue ? ChatNovelStyle.dialogue : ChatNovelStyle.narration
            index = end
        }
        return result
    }
}

/// Novel mode: what the user said, as a quiet inset line between the paragraphs.
struct ChatNovelUserLine: View {
    let text: String
    let tint: Color
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Capsule().fill(tint.opacity(0.55)).frame(width: 2.5)
            Text(ChatRichText.attributed(text)).font(.callout).foregroundStyle(.secondary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.leading, 14).padding(.vertical, 2)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("chat.you") + ": " + text)
        .accessibilityIdentifier("chat.novel.user")
    }
}

/// A bot's picture in the conversation: fitted to the width, tap to see it whole.
struct ChatBotPicture: View {
    let url: URL
    let name: String
    @State private var image: UIImage?
    @State private var failed = false
    @State private var enlarged = false
    var body: some View {
        Group {
            if let image {
                Button { enlarged = true } label: {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(maxHeight: 360)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(uiColor: .tertiarySystemFill))
                    .frame(height: 180)
                    .overlay { if failed { Image(systemName: "photo").foregroundStyle(.secondary) } else { ProgressView() } }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.text("chat.picture", name))
        .accessibilityAddTraits(.isImage)
        .task(id: url) {
            if let cached = await ChatPictureCache.shared.image(url) { image = cached } else { failed = true }
        }
        .fullScreenCover(isPresented: $enlarged) { if let image { ChatPictureViewer(image: image, name: name) } }
    }
}

/// The picture on its own, to zoom in.
struct ChatPictureViewer: View {
    let image: UIImage
    let name: String
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1
    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image).resizable().scaledToFit()
                .scaleEffect(max(1, min(5, scale * pinch)))
                .gesture(MagnifyGesture().updating($pinch) { value, state, _ in state = value.magnification }
                    .onEnded { scale = max(1, min(5, scale * $0.magnification)) })
                .onTapGesture(count: 2) { withAnimation(.snappy) { scale = scale > 1 ? 1 : 2.5 } }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(L10n.text("chat.picture", name))
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .padding(16)
            .accessibilityLabel(L10n.text("Close"))
        }
    }
}

/// Bot pictures, kept in memory once loaded (and in the URL cache on disk).
@MainActor
final class ChatPictureCache {
    static let shared = ChatPictureCache()
    private let cache = NSCache<NSURL, UIImage>()
    private var loading: [URL: Task<UIImage?, Never>] = [:]

    func image(_ url: URL) async -> UIImage? {
        if let hit = cache.object(forKey: url as NSURL) { return hit }
        if let running = loading[url] { return await running.value }
        let task = Task<UIImage?, Never> {
            #if DEBUG
            if url.host == "fixture.invalid" { return Self.fixture(url.lastPathComponent) }
            #endif
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 8 * 1024 * 1024 else { return nil }
            return await Task.detached { UIImage(data: data)?.preparingForDisplay() }.value
        }
        loading[url] = task
        let image = await task.value
        loading[url] = nil
        if let image { cache.setObject(image, forKey: url as NSURL) }
        return image
    }

    #if DEBUG
    /// A drawn picture for fixtures, so screens can be checked without the network.
    private static func fixture(_ name: String) -> UIImage {
        let hues: [CGFloat] = [0.58, 0.08, 0.83, 0.33, 0.12]
        let hue = hues[abs(name.hashValue) % hues.count]
        return UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).image { context in
            UIColor(hue: hue, saturation: 0.45, brightness: 0.85, alpha: 1).setFill(); context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            UIColor(hue: hue, saturation: 0.6, brightness: 0.6, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 330, y: 140, width: 240, height: 240))
            context.fill(CGRect(x: 250, y: 400, width: 400, height: 200))
        }
    }
    #endif
}
