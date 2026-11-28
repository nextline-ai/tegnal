import SwiftUI
import UIKit

/// An answer drawn as Markdown (§7.7) with the bot's pictures where it wrote `<img name="…">` (§7.5).
struct ChatRichText: View {
    let text: String
    var images: [ChatBotImage] = []
    var tint: Color = .accentColor
    /// Narration (a start's situation) reads quieter.
    var secondary = false

    var body: some View {
        let blocks = ChatMarkdown.blocks(ChatImageTags.hidingIncomplete(text))
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in view(block) }
        }
        .foregroundStyle(secondary ? .secondary : .primary)
    }

    @ViewBuilder private func view(_ block: ChatMarkdown.Block) -> some View {
        switch block {
        case .heading(let level, let text):
            inline(text, font: level <= 1 ? .title3.weight(.bold) : level == 2 ? .headline : .subheadline.weight(.semibold))
        case .paragraph(let text):
            inline(text, font: .body)
        case .quote(let text):
            HStack(alignment: .top, spacing: 10) {
                Capsule().fill(tint.opacity(0.5)).frame(width: 3)
                inline(text, font: .body).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        case .list(let ordered, let start, let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(ordered ? "\(start + index)." : "•").font(.body.monospacedDigit()).foregroundStyle(.secondary)
                        inline(item, font: .body)
                    }
                }
            }
        case .code(_, let text, _):
            ScrollView(.horizontal) {
                Text(ChatImageTags.plain(text))
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(12)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    /// One block's text, with any pictures in it set between the lines.
    @ViewBuilder private func inline(_ text: String, font: Font) -> some View {
        let pieces = ChatImageTags.pieces(text, known: { name in images.contains { $0.name == name } })
        if pieces.count == 1, case .text(let only) = pieces[0] {
            Text(Self.attributed(only)).font(font).fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                    switch piece {
                    case .text(let part):
                        let trimmed = part.trimmingCharacters(in: .newlines)
                        if !trimmed.trimmingCharacters(in: .whitespaces).isEmpty {
                            Text(Self.attributed(trimmed)).font(font).fixedSize(horizontal: false, vertical: true)
                        }
                    case .image(let name):
                        if let link = images.first(where: { $0.name == name })?.link { ChatBotPicture(url: link, name: name) }
                    }
                }
            }
        }
    }

    /// Inline Markdown (bold, italics, code, links); line breaks kept.
    static func attributed(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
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
