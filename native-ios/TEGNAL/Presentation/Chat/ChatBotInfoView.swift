import SwiftUI

/// A bot's page (§7.7): its picture and name, the introduction, hashtags, the start to begin with (when it has several),
/// and the name it calls the user by.
struct ChatBotInfoView: View {
    let bot: ChatBot
    let chat: ChatStore
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    private var tint: Color { ChatAvatar.color(bot) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 10) {
                        ChatAvatar(bot: bot, size: 96)
                        HStack(spacing: 6) {
                            Text(bot.name.text).font(.title2.weight(.bold))
                            if !bot.safe { ChatTesterBadge() }
                        }
                        if let summary = bot.summary, !summary.isEmpty {
                            Text(summary.text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }
                        if !bot.hashtags.isEmpty {
                            ChatFlowLayout(spacing: 6) {
                                ForEach(bot.hashtags, id: \.self) { tag in
                                    Text("#" + tag).font(.caption.weight(.semibold)).foregroundStyle(tint)
                                        .padding(.horizontal, 8).padding(.vertical, 4)
                                        .background(tint.opacity(0.12), in: Capsule())
                                }
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }
                if let description = bot.description, !description.isEmpty {
                    Section(L10n.text("chat.info.about")) {
                        ChatRichText(text: chat.display(description.text, bot: bot), images: bot.images, tint: tint)
                            .padding(.vertical, 4)
                            .accessibilityIdentifier("chat.info.description")
                    }
                }
                if bot.starts.count > 1 {
                    Section {
                        ForEach(bot.starts) { start in
                            Button { chat.setStart(start.id, botID: bot.id) } label: {
                                HStack(alignment: .top, spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(start.title).font(.body.weight(.semibold)).foregroundStyle(.primary)
                                        if !start.situation.isEmpty {
                                            Text(ChatImageTags.plain(chat.display(start.situation, bot: bot)))
                                                .font(.footnote).foregroundStyle(.secondary).lineLimit(3)
                                        }
                                    }
                                    Spacer()
                                    if chosen?.id == start.id {
                                        Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(tint)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(chosen?.id == start.id ? .isSelected : [])
                            .accessibilityIdentifier("chat.info.start.\(start.id)")
                        }
                    } header: { Text(L10n.text("chat.info.starts")) } footer: {
                        Text(L10n.text(chat.messages(bot.id).isEmpty ? "chat.info.startsFooter" : "chat.info.startsFooterNext"))
                    }
                }
                Section {
                    TextField(bot.userName ?? L10n.text("chat.info.namePlaceholder"), text: $name)
                        .textInputAutocapitalization(.words).autocorrectionDisabled()
                        .submitLabel(.done)
                        .onChange(of: name) { _, value in
                            if value.count > ChatUserName.maximumLength { name = String(value.prefix(ChatUserName.maximumLength)) }
                        }
                        .accessibilityIdentifier("chat.info.name")
                } header: { Text(L10n.text("chat.info.name")) } footer: { Text(L10n.text("chat.info.nameFooter")) }
            }
            .tint(tint)
            .navigationTitle(L10n.text("chat.info.title")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.text("Done")) { chat.setUserName(name, botID: bot.id); dismiss() }.accessibilityIdentifier("chat.info.done")
                }
            }
            .onAppear { name = chat.customUserName(bot.id) ?? "" }
            .onDisappear { chat.setUserName(name, botID: bot.id) }
        }
    }

    /// The start the conversation shows now, or begins with next.
    private var chosen: ChatStart? {
        chat.messages(bot.id).isEmpty ? chat.start(of: bot) : bot.start(chat.state.starts?[bot.id])
    }
}
