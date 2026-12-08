import '../../core/censor/censor_settings.dart';
import '../../core/chat/chat_capabilities.dart';

import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';

import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../booru/booru_common.dart';
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/glass.dart';
import '../design/layout_metrics.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_header.dart' show rootBarHeight;
import '../navigation/root_tab_view.dart' show TopTabBar, topTabBarHeight, topTabBarInset;
import 'chat_bot_info_view.dart';
import 'chat_conversation_view.dart';
import 'chat_kit.dart';
import 'chat_pet_view.dart';
import 'chat_video_views.dart';
import 'chat_views.dart';

// AI 챗봇 (beta) as its own space (§8.1): opened from image-mode settings over the whole screen, with its own dock of three
// tabs — 캐릭터, 채팅, 내 정보 — in the glass of the app's dock, tinted indigo as this area's own. The app's dock never
// shows inside; the area's dock steps aside inside a character's page and a conversation.

/// Opens the chatbot area over everything, as iOS's full-screen cover.
/// `opening`: the conversation to show at once, as a character's bubble asks to talk.
Future<void> openChatArea(BuildContext context, {required BooruContext booru, ChatStore? chat, String? opening}) =>
    Navigator.of(context, rootNavigator: true).push(
      CupertinoPageRoute<void>(
        fullscreenDialog: true,
        builder: (context) => ChatArea(booru: booru, chat: chat, opening: opening),
      ),
    );

enum ChatAreaTab { characters, chats, me }

class ChatArea extends StatefulWidget {
  const ChatArea({super.key, required this.booru, this.chat, this.opening});
  final BooruContext booru;

  /// Opens this conversation in the chats tab instead of the character list. A character's bubble uses it to talk.
  final String? opening;

  /// The store to show; the app's own when null.
  final ChatStore? chat;

  @override
  State<ChatArea> createState() => _ChatAreaState();
}

class _ChatAreaState extends State<ChatArea> {
  // §11.2: every chat request says whether video mode can be used now.
  late final ChatStore chat = (widget.chat ?? ChatStore.shared)
    ..supports = (() => ChatVideoSupport.supports(widget.booru))
    ..censor = ((tool, input) => ChatCensorTool.apply(tool, input))
    ..censorState = (() => ChatCensorTool.state())
    ..censorPartTags = (() => CensorPreset.named(CensorState.shared?.settings.selection ?? '')?.tags ?? const []);
  late ChatAreaTab _tab = widget.opening == null ? ChatAreaTab.characters : ChatAreaTab.chats;
  late final _opened = <ChatAreaTab>{_tab};
  final _navigators = {for (final tab in ChatAreaTab.values) tab: GlobalKey<NavigatorState>()};
  late final _depth = {for (final tab in ChatAreaTab.values) tab: _Depth()};

  @override
  void initState() {
    super.initState();
    if (widget.opening case final thread?) WidgetsBinding.instance.addPostFrameCallback((_) => _openThread(thread));
  }

  @override
  void dispose() {
    _selectedThread.dispose();
    for (final depth in _depth.values) {
      depth.dispose();
    }
    super.dispose();
  }

  void _select(ChatAreaTab tab) => setState(() {
    _tab = tab;
    _opened.add(tab);
  });

  NavigatorState? get _current => _navigators[_tab]!.currentState;

  void _openBot(String id) => _current?.push(
    CupertinoPageRoute<void>(
      builder: (context) => ChatBotPage(botID: id, chat: chat, booru: widget.booru, open: _openThread),
    ),
  );

  /// The conversation open beside the list on a wide window; the newest when none was chosen.
  final _selectedThread = ValueNotifier<String?>(null);

  /// 채팅 lays out as the list beside the open conversation: the window splits and that tab shows nothing pushed.
  bool get _chatsSplit => LayoutClass.of(context).splits && _tab == ChatAreaTab.chats && _depth[ChatAreaTab.chats]!.value <= 1;

  void _openThread(String id) {
    if (_chatsSplit) {
      _selectedThread.value = id;
      return;
    }
    _current?.push(
      CupertinoPageRoute<void>(
        builder: (context) => ChatConversationView(chat: chat, thread: id, booru: widget.booru),
      ),
    );
  }

  Widget _root(ChatAreaTab tab) => switch (tab) {
    ChatAreaTab.characters => _CharactersRoot(chat: chat, open: _openBot, showMe: () => _select(ChatAreaTab.me)),
    ChatAreaTab.chats => ChatThreadsSplit(
      chat: chat,
      booru: widget.booru,
      selected: _selectedThread,
      open: _openThread,
      browse: () => _select(ChatAreaTab.characters),
    ),
    ChatAreaTab.me => ChatMeView(chat: chat),
  };

  @override
  Widget build(BuildContext context) {
    final indigo = SystemColors.indigo.resolveFrom(context);
    // A tablet or a computer: the tabs in a capsule at the top, as iPadOS draws the area's TabView (iOS ChatArea).
    final atTop = usesTabletChrome(context);
    final media = MediaQuery.of(context);
    return CupertinoTheme(
      data: CupertinoTheme.of(context).copyWith(primaryColor: indigo),
      child: KeyedSubtree(
        key: const Key('chat.area'),
        // A character's task sends the person to Image Mode: the area closes.
        child: ChatHandoffCloser(
          child: ColoredBox(
            color: ChatColors.background.resolveFrom(context),
            child: Stack(
              children: [
                for (final tab in ChatAreaTab.values)
                  if (_opened.contains(tab))
                    Positioned.fill(
                      key: ValueKey(tab),
                      child: Offstage(
                        offstage: tab != _tab,
                        child: TickerMode(
                          enabled: tab == _tab,
                          child: NavigatorPopHandler<Object?>(
                            enabled: tab == _tab && _depth[tab]!.value > 1,
                            onPopWithResult: (_) => _navigators[tab]!.currentState?.maybePop(),
                            // Under the tabs at the top, each tab's header sits a row lower, as the library's do.
                            child: MediaQuery(
                              data: atTop
                                  ? media.copyWith(
                                      padding: media.padding.copyWith(top: media.padding.top + topTabBarInset),
                                      viewPadding: media.viewPadding.copyWith(top: media.viewPadding.top + topTabBarInset),
                                    )
                                  : media,
                              child: Navigator(
                                key: _navigators[tab],
                                observers: [_depth[tab]!.observer],
                                onGenerateRoute: (settings) => CupertinoPageRoute<void>(settings: settings, builder: (context) => _root(tab)),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                if (atTop)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: media.padding.top + 8,
                    child: ListenableBuilder(
                      listenable: _depth[_tab]!,
                      builder: (context, _) {
                        // A pushed page or conversation covers the area's top, so the tabs step aside there.
                        final shown = _depth[_tab]!.value <= 1;
                        return IgnorePointer(
                          ignoring: !shown,
                          child: AnimatedOpacity(
                            opacity: shown ? 1 : 0,
                            duration: Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 200),
                            child: Center(child: ChatTopTabs(current: _tab, select: _select, tint: indigo)),
                          ),
                        );
                      },
                    ),
                  ),
                // The dock steps aside once a tab has pushed something (a page or a conversation). Beside an open
                // conversation it keeps to the list's column, clear of the conversation's input.
                if (!atTop)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: math.max(21, MediaQuery.paddingOf(context).bottom - 13),
                  child: ListenableBuilder(
                    listenable: Listenable.merge([_depth[_tab]!, chat]),
                    builder: (context, _) {
                      final shown = _depth[_tab]!.value <= 1;
                      final layoutClass = LayoutClass.of(context);
                      final beside = _tab == ChatAreaTab.chats && shown && layoutClass.splits && chat.recentThreads.isNotEmpty;
                      final duration = Duration(milliseconds: MediaQuery.disableAnimationsOf(context) ? 0 : 280);
                      return AnimatedPadding(
                        padding: EdgeInsets.only(right: beside ? math.max(0, MediaQuery.sizeOf(context).width - ChatThreadsSplit.listWidth(layoutClass)) : 0),
                        duration: duration,
                        curve: Curves.easeOutCubic,
                        child: IgnorePointer(
                          ignoring: !shown,
                          child: AnimatedSlide(
                            offset: shown ? Offset.zero : const Offset(0, 1.6),
                            duration: duration,
                            curve: Curves.easeOutCubic,
                            child: ChatDock(current: _tab, select: _select, tint: indigo),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                // The character playing in Image Mode sits here too; her bubble goes back to the pictures.
                const Positioned.fill(child: ChatPet(place: ChatPetPlace.chat)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How many routes a tab's navigator holds.
class _Depth extends ValueNotifier<int> {
  _Depth() : super(0);
  late final observer = _DepthObserver(this);
}

class _DepthObserver extends NavigatorObserver {
  _DepthObserver(this.depth);
  final _Depth depth;
  void _later(int change) => WidgetsBinding.instance.addPostFrameCallback((_) => depth.value = math.max(0, depth.value + change));
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => route is PageRoute ? _later(1) : null;
  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) => route is PageRoute ? _later(-1) : null;
  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) => route is PageRoute ? _later(-1) : null;
}

/// The area's dock: 캐릭터 and 채팅 in a glass capsule, 내 정보 standing apart in its own circle at the right end, as the
/// personal tab does in viewing mode and the lab.
class ChatDock extends StatelessWidget {
  const ChatDock({super.key, required this.current, required this.select, required this.tint});
  final ChatAreaTab current;
  final ValueChanged<ChatAreaTab> select;
  final Color tint;

  static const height = 62.0;
  static const _slot = 88.0;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final selection = TegnalColors.glassSelection.resolveFrom(context);
    final items = [
      (ChatAreaTab.characters, L10n.text('chat.tab.characters'), CupertinoIcons.person_2_fill),
      (ChatAreaTab.chats, L10n.text('chat.tab.chats'), CupertinoIcons.bubble_left_bubble_right_fill),
    ];
    final active = items.indexWhere((item) => item.$1 == current);
    void tap(ChatAreaTab tab) {
      HapticFeedback.selectionClick();
      select(tab);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 21),
      child: BackdropGroup(
        child: Row(
          children: [
            Glass.capsule(
              child: SizedBox(
                height: height,
                width: _slot * items.length + 8,
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: Stack(
                    children: [
                      if (active >= 0)
                        AnimatedPositioned(
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                          left: _slot * active,
                          top: 0,
                          bottom: 0,
                          width: _slot,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(color: selection, shape: const StadiumBorder()),
                          ),
                        ),
                      Row(
                        children: [
                          for (final (index, item) in items.indexed)
                            SizedBox(
                              width: _slot,
                              child: Semantics(
                                key: Key('chat.tab.${item.$1.name}'),
                                button: true,
                                selected: index == active,
                                label: item.$2,
                                excludeSemantics: true,
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: () => tap(item.$1),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Icon(item.$3, size: 25, color: index == active ? tint : label),
                                      const SizedBox(height: 2),
                                      Text(
                                        item.$2,
                                        maxLines: 1,
                                        style: TegnalType.style(10, weight: FontWeight.w600, color: index == active ? tint : label),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const Spacer(),
            Semantics(
              key: const Key('chat.tab.me'),
              button: true,
              selected: current == ChatAreaTab.me,
              label: L10n.text('chat.tab.me'),
              excludeSemantics: true,
              child: GestureDetector(
                onTap: () => tap(ChatAreaTab.me),
                child: Glass.circle(
                  child: SizedBox.square(
                    dimension: height,
                    child: Icon(CupertinoIcons.person_crop_circle_fill, size: 27, color: current == ChatAreaTab.me ? tint : label),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Room left under a tab's content for the dock.
double chatDockClearance(BuildContext context) => usesTabletChrome(context)
    ? MediaQuery.paddingOf(context).bottom + 16
    : ChatDock.height + math.max(21, MediaQuery.paddingOf(context).bottom - 13) + 16;

/// The area's tabs on a tablet or a computer: one capsule at the top with each tab's title, the chosen one on a
/// lighter capsule, drawn as the library's top tabs are ([TopTabBar]).
class ChatTopTabs extends StatelessWidget {
  const ChatTopTabs({super.key, required this.current, required this.select, required this.tint});
  final ChatAreaTab current;
  final ValueChanged<ChatAreaTab> select;
  final Color tint;

  @override
  Widget build(BuildContext context) {
    final label = TegnalColors.label.resolveFrom(context);
    final selection = TegnalColors.glassSelection.resolveFrom(context);
    final items = [
      (ChatAreaTab.characters, L10n.text('chat.tab.characters')),
      (ChatAreaTab.chats, L10n.text('chat.tab.chats')),
      (ChatAreaTab.me, L10n.text('chat.tab.me')),
    ];
    return Glass.capsule(
      key: const ValueKey('chat.topTabs'),
      child: SizedBox(
        height: topTabBarHeight,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (tab, title) in items)
                Semantics(
                  button: true,
                  selected: tab == current,
                  label: title,
                  excludeSemantics: true,
                  child: GestureDetector(
                    key: ValueKey('chat.tab.${tab.name}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      select(tab);
                    },
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      curve: Curves.easeOut,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      alignment: Alignment.center,
                      decoration: ShapeDecoration(color: tab == current ? selection : const Color(0x00000000), shape: const StadiumBorder()),
                      child: Text(title, maxLines: 1, style: TopTabBar.titleStyle(tab == current ? tint : label)),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The 캐릭터 tab: the grid under a bar with the close button and the area's title.
class _CharactersRoot extends StatelessWidget {
  const _CharactersRoot({required this.chat, required this.open, required this.showMe});
  final ChatStore chat;
  final ValueChanged<String> open;
  final VoidCallback showMe;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final indigo = SystemColors.indigo.resolveFrom(context);
    return Stack(
      children: [
        Positioned.fill(
          child: ChatBotListView(chat: chat, open: open, showMe: showMe, top: media.padding.top + rootBarHeight, bottom: chatDockClearance(context)),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: ChatTopEdge(
            child: Padding(
              padding: EdgeInsets.only(top: media.padding.top),
              child: SizedBox(
                height: rootBarHeight,
                child: Stack(
                  children: [
                    Positioned(
                      left: 16,
                      top: 0,
                      child: Semantics(
                        button: true,
                        label: L10n.text('Close'),
                        excludeSemantics: true,
                        child: GestureDetector(
                          key: const Key('chat.close'),
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.of(context, rootNavigator: true).maybePop(),
                          child: Glass.circle(
                            child: SizedBox.square(
                              dimension: 44,
                              child: Icon(CupertinoIcons.xmark, size: 20, color: indigo, fontWeight: FontWeight.w600),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 72,
                      right: 72,
                      top: 0,
                      height: 44,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(
                              L10n.text('chat.title'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const ChatBetaBadge(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A tab's page with a large title that scrolls with it, as `navigationTitle` in a stack shows.
class ChatLargeTitlePage extends StatelessWidget {
  const ChatLargeTitlePage({super.key, required this.title, required this.children, this.background, this.onRefresh});
  final String title;
  final List<Widget> children;
  final Color? background;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    return ColoredBox(
      color: background ?? ChatColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            bottom: media.viewInsets.bottom,
            child: CustomScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
              slivers: [
                SliverPadding(padding: EdgeInsets.only(top: media.padding.top + rootBarHeight - 8)),
                if (onRefresh != null) CupertinoSliverRefreshControl(onRefresh: onRefresh),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: TegnalType.style(34, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                      ),
                    ),
                  ),
                ),
                SliverList.list(children: children),
                SliverPadding(padding: EdgeInsets.only(bottom: media.viewInsets.bottom > 0 ? 16 : chatDockClearance(context))),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: media.padding.top,
            child: ColoredBox(color: (background ?? ChatColors.background.resolveFrom(context)).withValues(alpha: 0.92)),
          ),
        ],
      ),
    );
  }
}

// MARK: - 채팅

/// 채팅 as Messages lays out on a wide window: the conversations on the left, the one open on the right (the newest
/// when none was chosen). The list alone on a compact or medium window, and while there is no conversation.
class ChatThreadsSplit extends StatefulWidget {
  const ChatThreadsSplit({super.key, required this.chat, required this.booru, required this.selected, required this.open, required this.browse});
  final ChatStore chat;
  final BooruContext booru;

  /// The conversation chosen beside the list; kept by the area, so a conversation it opens shows here.
  final ValueNotifier<String?> selected;

  /// Opens a conversation from the list alone.
  final ValueChanged<String> open;
  final VoidCallback browse;

  /// The list column: as wide as Settings' list, a little more on a wide window.
  static double listWidth(LayoutClass layoutClass) => layoutClass == LayoutClass.wide ? 400 : 360;

  @override
  State<ChatThreadsSplit> createState() => _ChatThreadsSplitState();
}

class _ChatThreadsSplitState extends State<ChatThreadsSplit> {
  /// The conversation showing beside the list, or null while there is none. Rebuilt only when it changes: the
  /// conversation follows the store on its own, answer by answer.
  String? _open;

  @override
  void initState() {
    super.initState();
    _open = _current();
    widget.chat.addListener(_changed);
    widget.selected.addListener(_changed);
  }

  @override
  void dispose() {
    widget.chat.removeListener(_changed);
    widget.selected.removeListener(_changed);
    super.dispose();
  }

  String? _current() {
    final threads = widget.chat.recentThreads;
    final chosen = widget.selected.value;
    return threads.any((thread) => thread.id == chosen) ? chosen : threads.firstOrNull?.id;
  }

  void _changed() {
    final open = _current();
    if (open != _open && mounted) setState(() => _open = open);
  }

  @override
  Widget build(BuildContext context) {
    final layoutClass = LayoutClass.of(context);
    final open = _open;
    if (!layoutClass.splits || open == null) return ChatThreadsView(chat: widget.chat, open: widget.open, browse: widget.browse);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          width: ChatThreadsSplit.listWidth(layoutClass),
          child: MeasuresLayoutClass(
            child: ChatThreadsView(chat: widget.chat, open: (id) => widget.selected.value = id, browse: widget.browse, selected: open),
          ),
        ),
        Container(width: 0.5, color: TegnalColors.separator.resolveFrom(context)),
        Expanded(
          child: MeasuresLayoutClass(
            // A new conversation starts its column over.
            child: ChatConversationView(key: ValueKey('chat.beside.$open'), chat: widget.chat, thread: open, booru: widget.booru, beside: true),
          ),
        ),
      ],
    );
  }
}

/// The 채팅 tab: every conversation, newest first (§8.1). Swipe to delete.
class ChatThreadsView extends StatefulWidget {
  const ChatThreadsView({super.key, required this.chat, required this.open, required this.browse, this.selected});
  final ChatStore chat;
  final ValueChanged<String> open;
  final VoidCallback browse;

  /// Beside the open conversation (a wide window): which one shows there, its row lightly tinted.
  final String? selected;

  @override
  State<ChatThreadsView> createState() => _ChatThreadsViewState();
}

class _ChatThreadsViewState extends State<ChatThreadsView> {
  @override
  void initState() {
    super.initState();
    if (widget.chat.list == null) WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(widget.chat.refreshBots()));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.chat,
    builder: (context, _) {
      final chat = widget.chat;
      final threads = chat.recentThreads;
      final background = TegnalColors.background.resolveFrom(context);
      if (threads.isEmpty) {
        return ColoredBox(
          color: background,
          child: Stack(
            children: [
              Positioned(
                left: 16,
                top: MediaQuery.paddingOf(context).top + rootBarHeight - 8,
                child: Text(
                  L10n.text('chat.tab.chats'),
                  style: TegnalType.style(34, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(CupertinoIcons.bubble_left_bubble_right, size: 44, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                      const SizedBox(height: 12),
                      Text(
                        L10n.text('chat.threads.empty'),
                        textAlign: TextAlign.center,
                        style: TegnalType.style(22, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        L10n.text('chat.threads.emptyBody'),
                        textAlign: TextAlign.center,
                        style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                      ),
                      const SizedBox(height: 16),
                      ChatButton(
                        key: const Key('chat.threads.browse'),
                        title: L10n.text('chat.threads.browse'),
                        tint: SystemColors.indigo.resolveFrom(context),
                        prominent: true,
                        onPressed: widget.browse,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      }
      final separator = TegnalColors.separator.resolveFrom(context);
      return ChatLargeTitlePage(
        title: L10n.text('chat.tab.chats'),
        background: background,
        children: [
          Container(height: 0.5, margin: const EdgeInsets.only(left: 32, right: 16), color: separator),
          for (final thread in threads)
            ChatSwipeToDelete(
              key: Key('chat.thread.${thread.bot}.${thread.id}'),
              background: background,
              // A full swipe deletes at once, as a list row's destructive swipe action does.
              fullSwipe: true,
              delete: () => chat.deleteThread(thread.id),
              child: Column(
                children: [
                  Semantics(
                    selected: widget.selected == null ? null : widget.selected == thread.id,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.open(thread.id),
                      child: ColoredBox(
                        color: widget.selected == thread.id ? CupertinoTheme.of(context).primaryColor.withValues(alpha: 0.18) : const Color(0x00000000),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                          child: Row(
                            children: [
                              Expanded(
                                child: ChatThreadRow(chat: chat, thread: thread),
                              ),
                              // Beside the conversation a row shows it there rather than pushing it.
                              if (widget.selected == null) ...[
                                const SizedBox(width: 8),
                                Icon(CupertinoIcons.chevron_right, size: 15, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // The separator starts under the text, as in Messages.
                  Container(height: 0.5, margin: const EdgeInsets.only(left: 32, right: 16), color: separator),
                ],
              ),
            ),
        ],
      );
    },
  );
}

/// A conversation in a list: avatar, bot name, when, and its last line. In one bot's own list ([compact]): no avatar,
/// the start date as the title, and whether it is open now.
class ChatThreadRow extends StatelessWidget {
  const ChatThreadRow({super.key, required this.chat, required this.thread, this.compact = false, this.current = false});
  final ChatStore chat;
  final ChatThread thread;
  final bool compact;
  final bool current;

  String _preview(ChatBot? bot) {
    final line = bot == null ? thread.preview : chat.display(thread.preview, bot);
    return thread.previewMine ? L10n.text('chat.threads.mine', [line]) : line;
  }

  @override
  Widget build(BuildContext context) {
    final bot = chat.bot(thread.bot);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    final tint = CupertinoTheme.of(context).primaryColor;
    final Widget leading;
    if (compact) {
      leading = SizedBox(
        width: 28,
        child: Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Icon(current ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.bubble_left, size: 22, color: current ? tint : secondary),
        ),
      );
    } else if (bot != null) {
      leading = ChatAvatar(bot: bot, size: 52);
    } else {
      leading = Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(color: secondary.withValues(alpha: 0.2), shape: BoxShape.circle),
        child: Icon(CupertinoIcons.bubble_left, color: secondary),
      );
    }
    final title = compact ? L10n.text('chat.threads.started', [ChatFormat.started(thread.created)]) : bot?.name.text ?? thread.botName ?? thread.bot;
    return Semantics(
      container: true,
      child: Row(
        crossAxisAlignment: compact ? CrossAxisAlignment.start : CrossAxisAlignment.center,
        children: [
          leading,
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(compact ? 15 : 17, weight: FontWeight.w600, color: label),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      ChatFormat.when(thread.updated),
                      style: TegnalType.style(13, color: secondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  L10n.keepingWords(_preview(bot)),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, color: secondary),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A row that slides left to show Delete, as list rows do.
class ChatSwipeToDelete extends StatefulWidget {
  const ChatSwipeToDelete({super.key, required this.child, required this.delete, this.background, this.fullSwipe = false});
  final Widget child;
  final VoidCallback delete;

  /// What the row stands on while it slides.
  final Color? background;

  /// Swiping all the way deletes at once.
  final bool fullSwipe;

  @override
  State<ChatSwipeToDelete> createState() => _ChatSwipeToDeleteState();
}

class _ChatSwipeToDeleteState extends State<ChatSwipeToDelete> {
  static const _reveal = 88.0;
  double _offset = 0;
  bool _dragging = false;

  void _end(double width) {
    setState(() {
      _dragging = false;
      if (widget.fullSwipe && -_offset > width * 0.6) {
        _offset = 0;
        widget.delete();
      } else {
        _offset = _offset < -_reveal / 2 ? -_reveal : 0;
      }
    });
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final shown = _offset.clamp(widget.fullSwipe ? -width : -_reveal * 1.4, 0.0);
      return Semantics(
        customSemanticsActions: {CustomSemanticsAction(label: L10n.text('chat.delete')): widget.delete},
        child: GestureDetector(
          onHorizontalDragStart: (_) => setState(() => _dragging = true),
          onHorizontalDragUpdate: (details) => setState(() => _offset = math.min(0, _offset + details.delta.dx)),
          onHorizontalDragEnd: (_) => _end(width),
          onHorizontalDragCancel: () => _end(width),
          child: ClipRect(
            child: Stack(
              children: [
                if (shown < 0)
                  Positioned.fill(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: GestureDetector(
                        key: const Key('chat.swipe.delete'),
                        onTap: () {
                          setState(() => _offset = 0);
                          widget.delete();
                        },
                        child: Container(
                          width: -shown,
                          color: SystemColors.red.resolveFrom(context),
                          alignment: Alignment.center,
                          child: const Icon(CupertinoIcons.trash_fill, size: 20, color: Color(0xFFFFFFFF)),
                        ),
                      ),
                    ),
                  ),
                AnimatedContainer(
                  duration: Duration(milliseconds: _dragging ? 0 : 220),
                  curve: Curves.easeOutCubic,
                  transform: Matrix4.translationValues(shown, 0, 0),
                  color: widget.background,
                  child: widget.child,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// More → 대화 목록: this bot's conversations, to switch to one or start another.
Future<void> showChatThreadPicker(
  BuildContext context, {
  required ChatStore chat,
  required String botID,
  required String current,
  required ValueChanged<String> choose,
  Color? tint,
}) => showAppSheet<void>(
  context,
  grabber: true,
  builder: (context, controller) => CupertinoTheme(
    data: CupertinoTheme.of(context).copyWith(primaryColor: tint ?? CupertinoTheme.of(context).primaryColor),
    child: ListenableBuilder(
      listenable: chat,
      builder: (context, _) {
        final row = FormColors.row.resolveFrom(context);
        void pick(String id) {
          choose(id);
          Navigator.of(context).pop();
        }

        return ScrollEdgeSheet(
          bar: SheetNavigationBar(
            title: L10n.text('chat.more.threads'),
            trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
          ),
          child: ListView(
            controller: controller,
            padding: const EdgeInsets.only(top: 86, bottom: 32),
            children: [
              FormSection(
                children: [
                  FormRow(
                    key: const Key('chat.threads.new'),
                    onTap: () => pick(chat.newThread(botID)),
                    child: Row(
                      children: [
                        Icon(CupertinoIcons.square_pencil, size: 21, color: CupertinoTheme.of(context).primaryColor),
                        const SizedBox(width: 14),
                        Text(L10n.text('chat.new'), style: TegnalType.style(17, color: CupertinoTheme.of(context).primaryColor)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 28),
              FormSection(
                children: [
                  for (final thread in chat.threadsOf(botID))
                    KeyedSubtree(
                      key: ValueKey(thread.id),
                      child: _maybeSwipe(
                        enabled: thread.id != current,
                        background: row,
                        delete: () => chat.deleteThread(thread.id),
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => pick(thread.id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                            child: ChatThreadRow(chat: chat, thread: thread, compact: true, current: thread.id == current),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
    ),
  ),
);

Widget _maybeSwipe({required bool enabled, required Color background, required VoidCallback delete, required Widget child}) =>
    enabled ? ChatSwipeToDelete(background: background, fullSwipe: true, delete: delete, child: child) : child;

// MARK: - 내 정보

/// The 내 정보 tab (§8.1, §9.3): tier and credits, the one code field, the default name, the notice, and the server's notice.
class ChatMeView extends StatefulWidget {
  const ChatMeView({super.key, required this.chat});
  final ChatStore chat;

  @override
  State<ChatMeView> createState() => _ChatMeViewState();
}

class _ChatMeViewState extends State<ChatMeView> {
  late final _name = TextEditingController(text: widget.chat.state.defaultUserName ?? '');
  ChatStore get chat => widget.chat;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(chat.refreshBots()));
  }

  @override
  void dispose() {
    final name = _name.text, chat = this.chat;
    Future.microtask(() => chat.setDefaultUserName(name));
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final row = FormColors.listRow.resolveFrom(context);
      final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
      final label = TegnalColors.label.resolveFrom(context);
      final indigo = SystemColors.indigo.resolveFrom(context);
      final credits = chat.credits;
      final tier = chat.tier;
      return ChatLargeTitlePage(
        title: L10n.text('chat.tab.me'),
        background: FormColors.listBackground.resolveFrom(context),
        onRefresh: chat.refreshBots,
        children: [
          FormSection(
            rowColor: row,
            footer: Text(L10n.text('chat.me.creditsFooter')),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          decoration: ShapeDecoration(
                            color: tier.isEmpty ? SystemColors.gray.resolveFrom(context) : indigo,
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(11)),
                          ),
                          child: Icon(tier.isEmpty ? CupertinoIcons.person_fill : CupertinoIcons.checkmark_seal_fill, size: 21, color: const Color(0xFFFFFFFF)),
                        ),
                        const SizedBox(width: 10),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(L10n.text('chat.me.tier'), style: TegnalType.style(12, color: secondary)),
                            const SizedBox(height: 1),
                            Text(
                              tier.isEmpty ? L10n.text('chat.me.tierPlain') : tier,
                              key: const Key('chat.me.tier'),
                              style: TegnalType.style(17, weight: FontWeight.w600, color: label),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (credits != null)
                      ChatCreditsMeter(credits: credits)
                    else
                      Text(L10n.text('chat.me.creditsUnknown'), style: TegnalType.style(15, color: secondary)),
                  ],
                ),
              ),
              if (credits != null && credits.bonus > 0)
                FormRow(
                  key: const Key('chat.me.bonus'),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(L10n.text('chat.me.bonus'), style: TegnalType.style(17, color: label)),
                            if (credits.bonusExpiresAt case final expiry?)
                              Text(L10n.text('chat.me.bonusExpires', [ChatFormat.longDate(expiry)]), style: TegnalType.style(15, color: secondary)),
                          ],
                        ),
                      ),
                      Text(
                        L10n.text('chat.credits.count', [ChatFormat.count(credits.bonus)]),
                        style: TegnalType.style(17, color: secondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SizedBox(height: 28),
          ChatCodeField(chat: chat, rowColor: row),
          const SizedBox(height: 28),
          FormSection(
            rowColor: row,
            prominentHeader: true,
            header: Text(L10n.text('chat.info.name')),
            footer: Text(L10n.text('chat.me.nameFooter')),
            children: [
              FormRow(
                child: CupertinoTextField.borderless(
                  key: const Key('chat.me.name'),
                  controller: _name,
                  padding: EdgeInsets.zero,
                  autocorrect: false,
                  textCapitalization: TextCapitalization.words,
                  textInputAction: TextInputAction.done,
                  inputFormatters: [ChatLengthLimit(ChatUserName.maximumLength)],
                  placeholder: L10n.text('chat.info.namePlaceholder'),
                  placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                  style: TegnalType.style(17, color: label),
                  onSubmitted: chat.setDefaultUserName,
                ),
              ),
            ],
          ),
          const SizedBox(height: 28),
          FormSection(
            rowColor: row,
            children: [
              FormRow(
                key: const Key('chat.me.notice'),
                onTap: () => showChatNotice(context, chat),
                separatorInset: 56,
                child: Row(
                  children: [
                    SizedBox(width: 24, child: Icon(CupertinoIcons.hand_raised, size: 22, color: indigo)),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Text(L10n.text('chat.me.notice'), style: TegnalType.style(17, color: indigo)),
                    ),
                  ],
                ),
              ),
              if (chat.list?.notice case final notice? when !notice.isEmpty)
                FormRow(
                  key: const Key('chat.notice'),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 24, child: Icon(CupertinoIcons.speaker_3_fill, size: 20, color: indigo)),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Text(notice.text, style: TegnalType.style(15, color: label)),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ],
      );
    },
  );
}

/// This week's credits as a meter: left of the week's allowance, and when it starts again.
class ChatCreditsMeter extends StatelessWidget {
  const ChatCreditsMeter({super.key, required this.credits});
  final ChatCredits credits;

  @override
  Widget build(BuildContext context) {
    final indigo = SystemColors.indigo.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final fraction = credits.weekly > 0 ? (credits.weeklyLeft / credits.weekly).clamp(0.0, 1.0) : 0.0;
    const figures = [FontFeature.tabularFigures()];
    return Semantics(
      key: const Key('chat.me.credits'),
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Expanded(
                child: Text(
                  L10n.text('chat.me.week'),
                  style: TegnalType.style(15, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)),
                ),
              ),
              Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: ChatFormat.count(credits.weeklyLeft),
                      style: TegnalType.style(20, weight: FontWeight.w600, color: TegnalColors.label.resolveFrom(context)).copyWith(fontFeatures: figures),
                    ),
                    TextSpan(
                      text: ' / ${ChatFormat.count(credits.weekly)}',
                      style: TegnalType.style(15, color: secondary).copyWith(fontFeatures: figures),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 8,
            child: LayoutBuilder(
              builder: (context, constraints) => Stack(
                children: [
                  Container(
                    decoration: ShapeDecoration(color: indigo.withValues(alpha: 0.15), shape: const StadiumBorder()),
                  ),
                  Container(
                    width: math.max(fraction > 0 ? 6 : 0, constraints.maxWidth * fraction),
                    decoration: ShapeDecoration(color: fraction < 0.15 ? SystemColors.orange.resolveFrom(context) : indigo, shape: const StadiumBorder()),
                  ),
                ],
              ),
            ),
          ),
          if (credits.resetsAt case final reset?) ...[
            const SizedBox(height: 6),
            Text(
              L10n.text('chat.me.resets', [ChatFormat.reset(reset)]),
              key: const Key('chat.me.resets'),
              style: TegnalType.style(13, color: secondary),
            ),
          ],
        ],
      ),
    );
  }
}

// MARK: - 모델·추론

/// More → 모델·추론 (§8.4, §10.3): the models and reasoning levels a bot offers, each with its average credits for one
/// message given the other half of the pick, the current pair's average on top, and the credits left.
Future<void> showChatModelSheet(BuildContext context, {required ChatStore chat, required ChatBot bot}) => showAppSheet<void>(
  context,
  grabber: true,
  builder: (context, controller) => ChatModelSheet(chat: chat, bot: bot, controller: controller),
);

class ChatModelSheet extends StatelessWidget {
  const ChatModelSheet({super.key, required this.chat, required this.bot, this.controller});
  final ChatStore chat;
  final ChatBot bot;
  final ScrollController? controller;

  static String? _effortDetail(String id) => const ['low', 'medium', 'high'].contains(id) ? L10n.text('chat.effort.$id.detail') : null;

  Widget _row(BuildContext context, {required Key key, required String title, String? detail, required bool selected, int? cost, required VoidCallback onTap}) {
    final tint = ChatColors.of(bot);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Semantics(
      selected: selected,
      button: true,
      child: FormRow(
        key: key,
        onTap: onTap,
        minHeight: 60,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TegnalType.style(17, weight: selected ? FontWeight.w600 : FontWeight.w400, color: TegnalColors.label.resolveFrom(context)),
                  ),
                  if (detail != null) ...[const SizedBox(height: 2), Text(detail, style: TegnalType.style(13, color: secondary))],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              cost == null ? '–' : L10n.text('chat.credits.average', [ChatFormat.count(cost)]),
              style: TegnalType.style(15, color: secondary).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
            const SizedBox(width: 12),
            Opacity(
              opacity: selected ? 1 : 0,
              child: Icon(CupertinoIcons.checkmark, size: 19, color: tint, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: chat,
    builder: (context, _) {
      final pick = chat.choiceOf(bot);
      final cost = chat.costOf(bot);
      final credits = chat.credits;
      return ScrollEdgeSheet(
        bar: SheetNavigationBar(
          title: L10n.text('chat.more.model'),
          trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, tint: ChatColors.of(bot), onPressed: () => Navigator.of(context).pop()),
        ),
        child: ListView(
          controller: controller,
          padding: const EdgeInsets.only(top: 86, bottom: 32),
          children: [
            FormSection(
              children: [
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(L10n.text('chat.model.perMessage'), style: TegnalType.style(15, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                      const SizedBox(height: 6),
                      Text(
                        cost == null ? L10n.text('chat.credits.unknown') : L10n.text('chat.credits.count', [ChatFormat.count(cost)]),
                        key: const Key('chat.model.cost'),
                        style: TegnalType.style(
                          34,
                          weight: FontWeight.w700,
                          color: TegnalColors.label.resolveFrom(context),
                        ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (bot.modelChoices.length > 1) ...[
              const SizedBox(height: 28),
              FormSection(
                header: Text(L10n.text('chat.model.models')),
                children: [
                  for (final model in bot.modelChoices)
                    _row(
                      context,
                      key: Key('chat.model.$model'),
                      title: ChatModelName.name(model),
                      detail: ChatModelName.trait(model),
                      selected: model == pick.model,
                      cost: pick.effort == null ? null : bot.options?.cost(model: model, effort: pick.effort!),
                      onTap: () => chat.setChoice(model: model, botID: bot.id),
                    ),
                ],
              ),
            ],
            if (bot.effortChoices.length > 1) ...[
              const SizedBox(height: 28),
              FormSection(
                header: Text(L10n.text('chat.model.efforts')),
                children: [
                  for (final effort in bot.effortChoices)
                    _row(
                      context,
                      key: Key('chat.effort.$effort'),
                      title: ChatModelName.effort(effort),
                      detail: _effortDetail(effort),
                      selected: effort == pick.effort,
                      cost: pick.model == null ? null : bot.options?.cost(model: pick.model!, effort: effort),
                      onTap: () => chat.setChoice(effort: effort, botID: bot.id),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 28),
            FormSection(
              footer: Text(L10n.text('chat.model.footer')),
              children: [
                if (credits != null)
                  FormRow(
                    key: const Key('chat.model.left'),
                    child: Row(
                      children: [
                        Expanded(child: Text(L10n.text('chat.model.left'))),
                        Text(
                          L10n.text('chat.credits.count', [ChatFormat.count(credits.left)]),
                          style: TegnalType.style(
                            17,
                            color: TegnalColors.secondaryLabel.resolveFrom(context),
                          ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
      );
    },
  );
}

/// Asks before a conversation is deleted for good.
Future<bool> confirmChatDelete(BuildContext context) async =>
    await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('chat.delete.confirm')),
        content: Text(L10n.text('chat.delete.message')),
        actions: [
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
          CupertinoDialogAction(
            key: const Key('chat.delete.confirm'),
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.text('chat.delete')),
          ),
        ],
      ),
    ) ??
    false;
