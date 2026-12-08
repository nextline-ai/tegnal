import SwiftUI

/// Shared by the native reader and the local WebKit media document.
enum ReaderShortcut: String, CaseIterable {
    case exit = "Escape", previous = "ArrowLeft", next = "ArrowRight"
    /// In reading order whichever way the work reads: Space, ↓ and Page Down on, Shift-Space, ↑ and Page Up back,
    /// as a keyboard pages through a document.
    case forward = "ArrowDown", back = "ArrowUp"
    case menu = "m", favorite = "f", details = "i"

    var title: String {
        switch self {
        case .exit: return "Exit"
        case .previous: return "Previous"
        case .next: return "Next"
        case .forward: return "Next Page"
        case .back: return "Previous Page"
        case .menu: return "Quick Menu"
        case .favorite: return "Toggle Saved"
        case .details: return "Work Details"
        }
    }
    var displayKey: String {
        switch self {
        case .exit: return "Esc"
        case .previous: return "←"
        case .next: return "→"
        case .forward: return "Space  ↓"
        case .back: return "⇧Space  ↑"
        default: return rawValue.uppercased()
        }
    }
}

/// A viewer-scoped responder. Activate only on appearance or after a modal closes;
/// never steal focus on routine renders or while typing into a dialog.
struct ReaderKeyboardCommands: UIViewControllerRepresentable {
    let enabled: Bool
    let action: (ReaderShortcut) -> Void
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ host: Host, context: Context) {
        host.responder.action = action
        host.responder.commandsEnabled = enabled
    }
    final class Host: UIViewController {
        let responder = ShortcutResponder()
        override func loadView() { view = responder }
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            responder.activate()
        }
    }
    final class ShortcutResponder: UIView {
        var action: ((ReaderShortcut) -> Void)?
        var commandsEnabled = false {
            didSet {
                if !commandsEnabled { if isFirstResponder { resignFirstResponder() } }
                else if !oldValue { activate() }
            }
        }
        override var canBecomeFirstResponder: Bool { commandsEnabled }
        override func didMoveToWindow() { super.didMoveToWindow(); activate() }
        func activate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.commandsEnabled, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        }
        override var keyCommands: [UIKeyCommand]? {
            guard commandsEnabled else { return [] }
            return ReaderShortcut.allCases.flatMap { shortcut in
                let keys: [(String, UIKeyModifierFlags)]
                switch shortcut {
                case .exit: keys = [(UIKeyCommand.inputEscape, [])]
                case .previous: keys = [(UIKeyCommand.inputLeftArrow, [])]
                case .next: keys = [(UIKeyCommand.inputRightArrow, [])]
                case .forward: keys = [(" ", []), (UIKeyCommand.inputDownArrow, []), (UIKeyCommand.inputPageDown, [])]
                case .back: keys = [(" ", .shift), (UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputPageUp, [])]
                default: keys = [(shortcut.rawValue, [])]
                }
                return keys.enumerated().map { index, key in
                    let command = UIKeyCommand(title: L10n.text(shortcut.title), action: #selector(performShortcut(_:)), input: key.0, modifierFlags: key.1)
                    command.wantsPriorityOverSystemBehavior = true
                    command.allowsAutomaticMirroring = false
                    // One line per shortcut in the list an iPad shows while ⌘ is held.
                    if index > 0 { command.attributes = .hidden }
                    return command
                }
            }
        }
        @objc private func performShortcut(_ command: UIKeyCommand) {
            guard commandsEnabled, let input = command.input else { return }
            let shortcut: ReaderShortcut?
            switch input {
            case UIKeyCommand.inputEscape: shortcut = .exit
            case UIKeyCommand.inputLeftArrow: shortcut = .previous
            case UIKeyCommand.inputRightArrow: shortcut = .next
            case UIKeyCommand.inputDownArrow, UIKeyCommand.inputPageDown: shortcut = .forward
            case UIKeyCommand.inputUpArrow, UIKeyCommand.inputPageUp: shortcut = .back
            case " ": shortcut = command.modifierFlags.contains(.shift) ? .back : .forward
            default: shortcut = ReaderShortcut(rawValue: input)
            }
            if let shortcut { action?(shortcut) }
        }
    }
}

/// A key and what it does, for screens with their own keys (the video player); the viewers use `ReaderShortcut`.
struct KeyCommand {
    let title: String
    let input: String
    var modifiers: UIKeyModifierFlags = []
    /// Shown in the list an iPad shows while ⌘ is held; a second key for the same thing stays out of it.
    var listed = true
    let action: @MainActor () -> Void
}

/// Keys for a screen while it shows, on the same first-responder host as the viewers' (`ReaderKeyboardCommands`).
struct ScreenKeyCommands: UIViewControllerRepresentable {
    let enabled: Bool
    let commands: [KeyCommand]
    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ host: Host, context: Context) {
        host.responder.commands = commands
        host.responder.commandsEnabled = enabled
    }
    final class Host: UIViewController {
        let responder = Responder()
        override func loadView() { view = responder; view.isUserInteractionEnabled = false }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); responder.activate() }
    }
    final class Responder: UIView {
        var commands: [KeyCommand] = []
        var commandsEnabled = false {
            didSet {
                if !commandsEnabled { if isFirstResponder { resignFirstResponder() } }
                else if !oldValue { activate() }
            }
        }
        override var canBecomeFirstResponder: Bool { commandsEnabled }
        override func didMoveToWindow() { super.didMoveToWindow(); activate() }
        func activate() {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.commandsEnabled, self.window != nil else { return }
                self.becomeFirstResponder()
            }
        }
        override var keyCommands: [UIKeyCommand]? {
            guard commandsEnabled else { return [] }
            return commands.map { item in
                let command = UIKeyCommand(title: item.title, action: #selector(performCommand(_:)), input: item.input, modifierFlags: item.modifiers)
                command.wantsPriorityOverSystemBehavior = true
                command.allowsAutomaticMirroring = false
                if !item.listed { command.attributes = .hidden }
                return command
            }
        }
        @objc private func performCommand(_ command: UIKeyCommand) {
            guard commandsEnabled else { return }
            commands.first { $0.input == command.input && $0.modifiers == command.modifierFlags }?.action()
        }
    }
}

struct KeyboardShortcutsView: View {
    /// The video player's keys (`VideoPlayerOverlay.keyCommands`).
    private static let video: [(String, String)] = [("video.key.playPause", "Space"), ("video.key.back", "←"), ("video.key.forward", "→"),
        ("video.key.mute", "M"), ("video.key.fullScreen", "F"), ("video.key.next", "⇧N"), ("video.key.minimize", "Esc")]
    /// The menu commands (`AppCommands`).
    private static var app: [(String, String)] {
        [(L10n.text("Saved"), "⌘1"), (L10n.text("Explore"), "⌘2"), (L10n.text("Tags"), "⌘3"), (L10n.text("Smart"), "⌘4"), (L10n.text("Settings…"), "⌘,")]
            + AppMode.allCases.map { ($0.title, "⌥⌘\($0.order + 1)") } + [(L10n.text("Learning Mode"), "⌥⌘L"), (L10n.text("Search"), "⌘F")]
    }
    var body: some View {
        List {
            Section(L10n.text("Viewer")) {
                ForEach(ReaderShortcut.allCases, id: \.self) { command in
                    LabeledContent(L10n.text(command.title)) {
                        Text(command.displayKey).font(.body).foregroundStyle(.secondary)
                    }
                }
            }
            Section(L10n.text("Video Mode")) {
                ForEach(Self.video, id: \.0) { title, key in
                    LabeledContent(L10n.text(title)) { Text(key).font(.body).foregroundStyle(.secondary) }
                }
            }
            Section(L10n.text("Go")) {
                ForEach(Self.app, id: \.0) { title, key in
                    LabeledContent(title) { Text(key).font(.body).foregroundStyle(.secondary) }
                }
            }
            Section {
                Text(L10n.text("Arrow keys follow the reading direction. Shortcuts pause while a dialog or text field is open."))
                Text(L10n.text("Image viewer: click the center or right-click to open the menu. Double-click to zoom. Click the sides to turn when tap navigation is enabled."))
            }
        }.navigationTitle(L10n.text("Keyboard & Mouse")).navigationBarTitleDisplayMode(.inline)
    }
}
