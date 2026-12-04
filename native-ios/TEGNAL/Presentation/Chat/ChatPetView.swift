import SwiftUI
import UIKit

/// Where the resident character has been dragged, per surface. She sits on that screen until the play ends.
@MainActor @Observable
final class ChatPetSession {
    static let shared = ChatPetSession()
    var open = false
    private var shifts: [String: CGSize] = [:]

    private init() {
        for place in ["library", "viewer", "chat"] {
            let x = UserDefaults.standard.object(forKey: "chat.pet.dx.\(place)") as? Double
            let y = UserDefaults.standard.object(forKey: "chat.pet.dy.\(place)") as? Double
            if let x, let y { shifts[place] = CGSize(width: x, height: y) }
        }
    }

    func shift(_ place: String) -> CGSize { shifts[place] ?? .zero }

    func move(_ place: String, to size: CGSize) {
        shifts[place] = size
        UserDefaults.standard.set(Double(size.width), forKey: "chat.pet.dx.\(place)")
        UserDefaults.standard.set(Double(size.height), forKey: "chat.pet.dy.\(place)")
    }
}

/// The character who holds the censor, sitting on the screen: a picture, a timer, and a bubble to talk and to mark the task.
struct ChatPet: View {
    enum Place { case library, viewer, chat
        var key: String {
            switch self {
            case .library: "library"
            case .viewer: "viewer"
            case .chat: "chat"
            }
        }
        /// The bubble grows away from the edge she is anchored to.
        var opensDown: Bool { self != .library }
    }

    var place: Place
    @Environment(AppEnvironment.self) private var env
    @Environment(\.dismiss) private var dismiss
    private var session: ChatPetSession { .shared }
    @State private var draft = ""
    @State private var dragging: CGSize = .zero
    @State private var keyboard: CGFloat = 0

    private var thread: UUID? { env.chat.playThread }
    private var run: ChatExerciseRun? {
        guard let run = env.chat.run, run.resident, run.threadID == thread else { return nil }
        return run
    }
    private var tint: Color {
        guard let thread, let bot = env.chat.bot(of: thread) else { return Color(red: 0.88, green: 0.11, blue: 0.28) }
        return ChatAvatar.color(bot)
    }
    /// Her picture for whatever is happening, from the order she listed. The file itself stays on R2.
    private var picture: URL? {
        guard let thread, let bot = env.chat.bot(of: thread) else { return nil }
        return bot.poseImage(matching: moments)
    }
    /// Moments the app can see. She decides which picture each one uses, and which one wins.
    private var moments: Set<String> {
        var on: Set<String> = []
        if CensorState.shared.broken { on.insert("unlocked") }
        if session.open || (thread.map { env.chat.isSending($0) } ?? false) { on.insert("speaking") }
        if run?.goalReached == true { on.insert("finished") }
        if run?.paused == true { on.insert("paused") }
        if run == nil { on.insert("staying") } else { on.insert("playing") }
        return on
    }

    var body: some View {
        if thread != nil {
            let base = session.shift(place.key)
            column
                .offset(x: base.width + dragging.width, y: base.height + dragging.height + keyboardLift)
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
                    guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                    let screen = note.object as? UIScreen ?? UIScreen.main
                    keyboard = max(0, screen.bounds.maxY - frame.minY)
                }
        }
    }

    private var keyboardLift: CGFloat {
        guard session.open, place == .library else { return 0 }
        return -min(keyboard, 320)
    }

    private var column: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if session.open, place.opensDown { sprite }
            if session.open { bubble }
            if !session.open || !place.opensDown { sprite }
        }
    }

    private var sprite: some View {
        Button { session.open.toggle() } label: {
            ZStack(alignment: .bottom) {
                ChatPetPicture(url: picture)
                if let run { timer(run).padding(.bottom, 4) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("chat.pet.character"))
        .accessibilityIdentifier("chat.pet")
        .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { dragging = $0.translation }.onEnded { value in
            let base = session.shift(place.key)
            session.move(place.key, to: clamped(CGSize(width: base.width + value.translation.width, height: base.height + value.translation.height)))
            dragging = .zero
        })
    }

    private func timer(_ run: ChatExerciseRun) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            Text(run.isTime ? ChatExerciseText.clock(run.remaining(at: context.date)) : L10n.text("chat.count.of", String(run.count), String(run.exercise.goal.value)))
                .font(.caption.weight(.bold)).monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(tint.opacity(0.92), in: Capsule())
        }
        .accessibilityIdentifier("chat.pet.timer")
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
                Text(line.isEmpty ? " " : line)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 96)
            if let thread, let failure = env.chat.failures[thread] {
                Text(failure.localizedDescription).font(.caption).foregroundStyle(.orange)
            }
            HStack(spacing: 8) {
                TextField(L10n.text("chat.pet.say"), text: $draft, axis: .vertical)
                    .lineLimit(1...3)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("chat.pet.field")
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title2).foregroundStyle(canSend ? tint : Color.secondary)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .accessibilityLabel(L10n.text("chat.pet.send"))
                .accessibilityIdentifier("chat.pet.send")
            }
            controls
        }
        .padding(12)
        .frame(width: 280)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(tint.opacity(0.45)))
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 8) {
            if let run {
                if run.isTime {
                    petButton(run.paused ? "play.fill" : "pause.fill", L10n.text(run.paused ? "chat.exercise.resume" : "chat.exercise.pause")) { run.togglePause() }
                        .disabled(run.goalReached)
                } else {
                    petButton("plus", L10n.text("Increase Count")) { run.adjust(1) }
                }
                Button { finish(true) } label: {
                    Text(L10n.text("chat.exercise.done")).font(.subheadline.weight(.bold)).foregroundStyle(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6).background(tint, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.pet.done")
                Button { finish(false) } label: {
                    Text(L10n.text("chat.exercise.skip")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.pet.skip")
            } else {
                Button { env.chat.putPetAway() } label: {
                    Text(L10n.text("chat.pet.away")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("chat.pet.away")
            }
            Spacer(minLength: 0)
            switch place {
            case .chat:
                petButton("photo", L10n.text("chat.play.pictures")) { env.chat.returnToPictures() }
            case .library:
                petButton("bubble.left.fill", L10n.text("chat.play.talk")) { if let thread { env.chat.present(thread) } }
            case .viewer:
                petButton("bubble.left.fill", L10n.text("chat.play.talk")) { openChatFromViewer() }
            }
        }
    }

    private func petButton(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.subheadline.weight(.bold)).frame(width: 28, height: 28)
                .background(Color.white.opacity(0.14), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var line: String {
        guard let thread else { return "" }
        if env.chat.isSending(thread), let text = env.chat.streaming?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        return env.chat.messages(thread).last(where: { $0.role == .assistant })?.text ?? ""
    }

    private var canSend: Bool {
        guard let thread else { return false }
        return !env.chat.closed && !env.chat.isSending(thread) && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard let thread, canSend else { return }
        let text = draft
        draft = ""
        env.chat.send(text, in: thread)
    }

    /// Done or Skip stays here. Her answer arrives in the bubble, and a new task moves the pictures on its own.
    private func finish(_ completed: Bool) {
        session.open = true
        env.chat.finishRun(completed: completed, returnToChat: false)
    }

    private func openChatFromViewer() {
        guard let thread else { return }
        dismiss()
        Task { try? await Task.sleep(for: .milliseconds(450)); env.chat.present(thread) }
    }

    private func clamped(_ size: CGSize) -> CGSize {
        let x = min(36, max(-300, size.width))
        let y: CGFloat
        if place == .library { y = min(36, max(-560, size.height)) }
        else { y = min(640, max(-24, size.height)) }
        return CGSize(width: x, height: y)
    }
}

/// Until a generated picture is in the app, a small stand-in so the bubble can be tried.
private struct ChatPetPlaceholder: View {
    var body: some View {
        ZStack {
            Circle().fill(Color(red: 0.96, green: 0.55, blue: 0.70)).frame(width: 78, height: 78).offset(x: -26, y: -18)
            Circle().fill(Color(red: 0.96, green: 0.55, blue: 0.70)).frame(width: 78, height: 78).offset(x: 26, y: -18)
            Capsule().fill(Color(red: 0.88, green: 0.11, blue: 0.28)).frame(width: 10, height: 36).rotationEffect(.degrees(-28)).offset(x: -16, y: -58)
            Capsule().fill(Color(red: 0.88, green: 0.11, blue: 0.28)).frame(width: 10, height: 36).rotationEffect(.degrees(28)).offset(x: 16, y: -58)
            Circle().fill(Color(red: 1, green: 0.86, blue: 0.78)).frame(width: 64, height: 64).offset(y: -8)
            Capsule().fill(Color(red: 0.18, green: 0.08, blue: 0.12)).frame(width: 34, height: 6).offset(y: 6)
            Circle().fill(Color(red: 0.88, green: 0.11, blue: 0.28)).frame(width: 14, height: 14).offset(x: 46, y: 36)
        }
        .accessibilityHidden(true)
    }
}

/// One pose, downloaded from the character's picture address. Nothing is stored in the app.
private struct ChatPetPicture: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit().frame(width: 132)
            } else {
                ChatPetPlaceholder().frame(width: 112, height: 148)
            }
        }
        .task(id: url) {
            image = await ChatPetArt.fetch(url)
        }
    }
}

/// A downloaded pose. A near-white backdrop becomes transparent so she can sit on the screen.
enum ChatPetArt {
    private static var cache: [URL: UIImage] = [:]

    static func fetch(_ url: URL?) async -> UIImage? {
        guard let url else { return nil }
        if let cached = cache[url] { return cached }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let raw = UIImage(data: data) else { return nil }
        let cut = cutout(raw)
        cache[url] = cut
        return cut
    }

    /// White, and only white, drops out. Skin is warm, so a pixel has to be both bright and colorless.
    private static func cutout(_ image: UIImage) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let width = cg.width, height = cg.height
        let count = width * height * 4
        var bytes = [UInt8](repeating: 0, count: count)
        guard let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        for index in stride(from: 0, to: count, by: 4) {
            let red = Int(bytes[index]), green = Int(bytes[index + 1]), blue = Int(bytes[index + 2])
            let high = max(red, green, blue), low = min(red, green, blue)
            guard high - low < 16 else { continue }
            if low > 242 {
                bytes[index] = 0; bytes[index + 1] = 0; bytes[index + 2] = 0; bytes[index + 3] = 0
            } else if low > 220 {
                let alpha = UInt8((242 - low) * 255 / 22)
                bytes[index] = UInt8(red * Int(alpha) / 255)
                bytes[index + 1] = UInt8(green * Int(alpha) / 255)
                bytes[index + 2] = UInt8(blue * Int(alpha) / 255)
                bytes[index + 3] = alpha
            }
        }
        guard let made = context.makeImage() else { return image }
        return UIImage(cgImage: made, scale: image.scale, orientation: image.imageOrientation)
    }
}
