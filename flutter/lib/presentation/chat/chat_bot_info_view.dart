import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/chat/chat_markdown.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import 'chat_kit.dart';
import 'chat_rich_text.dart';

/// A bot's page (§7.7): its picture and name, the introduction, hashtags, the start to begin with (when it has several),
/// and the name it calls the user by.
Future<void> showChatBotInfo(BuildContext context, {required ChatBot bot, required ChatStore chat}) => showAppSheet<void>(
  context,
  builder: (context, controller) => ChatBotInfoView(bot: bot, chat: chat, controller: controller),
);

class ChatBotInfoView extends StatefulWidget {
  const ChatBotInfoView({super.key, required this.bot, required this.chat, this.controller});
  final ChatBot bot;
  final ChatStore chat;
  final ScrollController? controller;

  @override
  State<ChatBotInfoView> createState() => _ChatBotInfoViewState();
}

class _ChatBotInfoViewState extends State<ChatBotInfoView> {
  late final _name = TextEditingController(text: widget.chat.customUserName(widget.bot.id) ?? '');

  ChatBot get bot => widget.bot;
  ChatStore get chat => widget.chat;

  @override
  void dispose() {
    // Kept however the page closes, as `onDisappear` does.
    final name = _name.text, chat = this.chat, id = bot.id;
    Future.microtask(() => chat.setUserName(name, botID: id));
    _name.dispose();
    super.dispose();
  }

  /// The start the conversation shows now, or begins with next.
  ChatStart? get _chosen => chat.messages(bot.id).isEmpty ? chat.startOf(bot) : bot.start(chat.state.starts?[bot.id]);

  @override
  Widget build(BuildContext context) {
    final tint = ChatColors.of(bot);
    final label = TegnalColors.label.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ListenableBuilder(
      listenable: chat,
      builder: (context, _) => ScrollEdgeSheet(
        bar: SheetNavigationBar(
          title: L10n.text('chat.info.title'),
          trailing: GlassTextButton(key: const Key('chat.info.done'), label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
        ),
        child: ListView(
          controller: widget.controller,
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.only(top: 76, bottom: 32 + MediaQuery.paddingOf(context).bottom + MediaQuery.viewInsetsOf(context).bottom),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(32, 48, 32, 40),
              child: Column(
                children: [
                  ChatAvatar(bot: bot, size: 96),
                  const SizedBox(height: 10),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Flexible(
                        child: Text(
                          bot.name.text,
                          textAlign: TextAlign.center,
                          style: TegnalType.style(22, weight: FontWeight.w700, color: label),
                        ),
                      ),
                      if (!bot.safe) ...[const SizedBox(width: 6), const ChatTesterBadge()],
                    ],
                  ),
                  if (bot.summary case final summary? when !summary.isEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      summary.text,
                      textAlign: TextAlign.center,
                      style: TegnalType.style(15, color: secondary),
                    ),
                  ],
                  if (bot.hashtags.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    // Laid out from the leading edge, as the native flow layout places them.
                    SizedBox(
                      width: double.infinity,
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final tag in bot.hashtags)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                              decoration: ShapeDecoration(color: tint.withValues(alpha: 0.12), shape: const StadiumBorder()),
                              child: Text(
                                '#$tag',
                                style: TegnalType.style(12, weight: FontWeight.w600, color: tint),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (bot.description case final description? when !description.isEmpty) ...[
              FormSection(
                header: Text(L10n.text('chat.info.about')),
                children: [
                  Padding(
                    key: const Key('chat.info.description'),
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    child: ChatRichText(text: chat.display(description.text, bot), images: bot.images, tint: tint),
                  ),
                ],
              ),
              const SizedBox(height: 28),
            ],
            if (bot.starts.length > 1) ...[
              FormSection(
                header: Text(L10n.text('chat.info.starts')),
                footer: Text(L10n.text(chat.messages(bot.id).isEmpty ? 'chat.info.startsFooter' : 'chat.info.startsFooterNext')),
                children: [
                  for (final start in bot.starts)
                    Semantics(
                      selected: _chosen?.id == start.id,
                      button: true,
                      child: FormRow(
                        key: Key('chat.info.start.${start.id}'),
                        onTap: () => chat.setStart(start.id, botID: bot.id),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    start.title,
                                    style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                                  ),
                                  if (start.situation.isNotEmpty) ...[
                                    const SizedBox(height: 4),
                                    Text(
                                      L10n.keepingWords(ChatImageTags.plain(chat.display(start.situation, bot))),
                                      maxLines: 3,
                                      overflow: TextOverflow.ellipsis,
                                      style: TegnalType.style(13, color: secondary),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            if (_chosen?.id == start.id) Icon(CupertinoIcons.checkmark, size: 18, color: tint, fontWeight: FontWeight.w600),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 28),
            ],
            FormSection(
              header: Text(L10n.text('chat.info.name')),
              footer: Text(L10n.text('chat.info.nameFooter')),
              children: [
                FormRow(
                  child: CupertinoTextField.borderless(
                    key: const Key('chat.info.name'),
                    controller: _name,
                    padding: EdgeInsets.zero,
                    autocorrect: false,
                    textCapitalization: TextCapitalization.words,
                    textInputAction: TextInputAction.done,
                    inputFormatters: [_LengthLimit(ChatUserName.maximumLength)],
                    cursorColor: tint,
                    placeholder: bot.userName ?? L10n.text('chat.info.namePlaceholder'),
                    placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    style: TegnalType.style(17, color: label),
                    onSubmitted: (value) => chat.setUserName(value, botID: bot.id),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// At most this many characters (grapheme clusters, as Swift counts them).
class _LengthLimit extends TextInputFormatter {
  _LengthLimit(this.maximum);
  final int maximum;
  @override
  TextEditingValue formatEditUpdate(TextEditingValue old, TextEditingValue value) {
    if (value.text.characters.length <= maximum) return value;
    final text = value.text.characters.take(maximum).toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
