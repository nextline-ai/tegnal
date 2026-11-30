import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../../core/support/l10n.dart';
import '../../core/support/swift_json.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_playback.dart' show VideoPhaseKind;
import '../../core/video/video_store.dart';
import '../design/alert_dialog.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/pull_down_menu.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show anchorOf;
import '../library/collections_view.dart' show CollectionsEditButton;
import '../navigation/app_header.dart';
import '../settings/settings_page.dart';
import 'video_feed.dart';
import 'video_kit.dart';

/// The Tags tab in video mode, laid out as the other libraries lay theirs out: who is followed, the
/// tags, categories and searches kept, and past searches, each a tap from its list.
class VideoTagsView extends StatefulWidget {
  const VideoTagsView({super.key});

  @override
  State<VideoTagsView> createState() => _VideoTagsViewState();
}

class _VideoTagsViewState extends State<VideoTagsView> {
  final _name = TextEditingController();
  VideoTopicKind _kind = VideoTopicKind.tag;
  bool _editing = false;
  List<String> _trending = [];
  VideoStore get _store => VideoStore.shared;

  @override
  void initState() {
    super.initState();
    _store.addListener(_changed);
    _name.addListener(_changed);
    () async {
      try {
        final found = await VideoRouter.shared.source.trending();
        if (mounted) setState(() => _trending = found);
      } on Object {
        // Trending searches are a help, not a need.
      }
    }();
  }

  @override
  void dispose() {
    _store.removeListener(_changed);
    _name.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _open(String title, VideoFeedRequest request) {
    final builder = VideoRouter.shared.feedBuilder;
    if (builder != null) Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => builder(title, request)));
  }

  static VideoFeedRequest route(VideoTopic topic) => switch (topic.kind) {
    VideoTopicKind.category => VideoRouter.categoryRequest(VideoCategory(id: topic.ref, name: topic.name)),
    VideoTopicKind.tag || VideoTopicKind.search => VideoRouter.searchRequest(topic.name),
  };

  void _add() {
    final text = _name.text.trim();
    if (text.isEmpty) return;
    final topic = VideoTopic(kind: _kind, name: text);
    if (!_store.isTopicSaved(topic)) _store.toggleTopic(topic);
    _name.clear();
  }

  Future<void> _confirmClear() async {
    final clear = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Clear History?')),
        content: Text(L10n.text('Search history will be deleted. Saved searches will be kept.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Clear History'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (clear == true) _store.clearSearches();
  }

  Widget _header(String title, int count, {Widget? trailing}) => Row(
    children: [
      Text(L10n.text(title)),
      const SizedBox(width: 8),
      Text(
        '$count',
        style: TegnalType.style(17, weight: FontWeight.w600, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
      ),
      const Spacer(),
      ?trailing,
    ],
  );

  Widget _empty() => FormRow(
    child: Text(L10n.text('Nothing Saved Yet'), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
  );

  /// A row that opens its list; in Edit it can be taken out instead.
  Widget _row(String title, IconData icon, VoidCallback open, {VoidCallback? remove, Widget? trailing, List<ContextMenuAction>? menu}) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Builder(
      builder: (rowContext) => FormRow(
        onTap: _editing ? null : open,
        separatorInset: 52,
        minHeight: 44,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onLongPress: menu == null ? null : () => showActionMenu(rowContext, anchor: anchorOf(rowContext), actions: menu),
          child: Row(
            children: [
              if (_editing && remove != null) ...[
                GestureDetector(
                  onTap: remove,
                  child: Icon(CupertinoIcons.minus_circle_fill, size: 22, color: SystemColors.red.resolveFrom(context)),
                ),
                const SizedBox(width: 12),
              ],
              SizedBox(width: 24, child: Icon(icon, size: 20, color: TegnalColors.tint.resolveFrom(context))),
              const SizedBox(width: 12),
              Expanded(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis)),
              ?trailing,
              if (!_editing) Icon(CupertinoIcons.chevron_right, size: 13, color: secondary.withValues(alpha: 0.6)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _topics(VideoTopicKind kind, String title, IconData icon) {
    final listed = _store.topicsOf(kind);
    final row = FormColors.listRow.resolveFrom(context);
    return FormSection(
      prominentHeader: true,
      rowColor: row,
      header: _header(title, listed.length),
      children: [
        if (listed.isEmpty) _empty(),
        for (final (index, topic) in listed.indexed)
          _row(
            topic.name,
            icon,
            () => _open(topic.name, route(topic)),
            remove: () => _store.removeTopic(topic),
            trailing: _editing && listed.length > 1
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (index > 0)
                        GestureDetector(onTap: () => _store.moveTopics(kind, index, index - 1), child: const Icon(CupertinoIcons.chevron_up, size: 18)),
                      const SizedBox(width: 12),
                      if (index < listed.length - 1)
                        GestureDetector(onTap: () => _store.moveTopics(kind, index, index + 2), child: const Icon(CupertinoIcons.chevron_down, size: 18)),
                    ],
                  )
                : null,
            menu: [ContextMenuAction(title: L10n.text('Remove'), icon: CupertinoIcons.trash, destructive: true, onSelected: () => _store.removeTopic(topic))],
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final top = rootContentTop(context);
    final row = FormColors.listRow.resolveFrom(context);
    final tertiary = TegnalColors.tertiaryLabel.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    const gap = SizedBox(height: 28);
    return ColoredBox(
      color: FormColors.listBackground.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
            child: ListView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.only(top: top + 10, bottom: VideoClearance.bottom(context)),
              children: [
                FormSection(
                  rowColor: row,
                  children: [_row(L10n.text('All Categories'), CupertinoIcons.square_grid_2x2, () => VideoCategoriesRoute.push(context))],
                ),
                gap,
                FormSection(
                  prominentHeader: true,
                  rowColor: row,
                  header: _header('Following', _store.follows.length),
                  children: [
                    if (_store.follows.isEmpty) _empty(),
                    for (final person in _store.follows.take(6)) VideoFollowRow(person: person, editing: _editing),
                    if (_store.follows.length > 6)
                      FormRow(
                        onTap: () => Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => const VideoFollowingView())),
                        child: Text(L10n.text('Show More'), style: TegnalType.style(17, color: TegnalColors.tint.resolveFrom(context))),
                      ),
                  ],
                ),
                gap,
                _topics(VideoTopicKind.tag, 'Tags', CupertinoIcons.number),
                gap,
                _topics(VideoTopicKind.category, 'Categories', CupertinoIcons.square_grid_2x2),
                gap,
                _topics(VideoTopicKind.search, 'Saved Searches', Symbols.magnifyingglass),
                gap,
                FormSection(
                  prominentHeader: true,
                  rowColor: row,
                  header: _header(
                    'Search History',
                    _store.searches.length,
                    trailing: Semantics(
                      button: true,
                      label: L10n.text('Clear History'),
                      child: GestureDetector(
                        onTap: _store.searches.isEmpty ? null : _confirmClear,
                        child: Icon(CupertinoIcons.trash, size: 20, color: _store.searches.isEmpty ? tertiary : TegnalColors.tint.resolveFrom(context)),
                      ),
                    ),
                  ),
                  children: [
                    if (_store.searches.isEmpty) _empty(),
                    for (final query in _store.searches.take(8))
                      _row(
                        query,
                        Symbols.clock,
                        () => _open(query, VideoRouter.searchRequest(query)),
                        remove: () => _store.removeSearch(query),
                        trailing: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => _store.toggleTopic(VideoTopic(kind: VideoTopicKind.search, name: query)),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            child: Icon(
                              _store.isTopicSaved(VideoTopic(kind: VideoTopicKind.search, name: query)) ? Symbols.starFill : Symbols.star,
                              size: 18,
                              color: SystemColors.yellow.resolveFrom(context),
                            ),
                          ),
                        ),
                        menu: [
                          ContextMenuAction(
                            title: L10n.text('Delete'),
                            icon: CupertinoIcons.trash,
                            destructive: true,
                            onSelected: () => _store.removeSearch(query),
                          ),
                        ],
                      ),
                  ],
                ),
                if (_trending.isNotEmpty) ...[
                  gap,
                  FormSection(
                    prominentHeader: true,
                    rowColor: row,
                    header: Text(L10n.text('Trending Searches')),
                    children: [
                      for (final query in _trending.take(8))
                        _row(query, CupertinoIcons.chart_bar_alt_fill, () => _open(query, VideoRouter.searchRequest(query))),
                    ],
                  ),
                ],
                gap,
                FormSection(
                  prominentHeader: true,
                  rowColor: row,
                  header: Text(L10n.text('video.saveTagHeader')),
                  footer: Text(L10n.text('video.saveTagFooter')),
                  children: [
                    Builder(
                      builder: (context) => FormRow(
                        onTap: () async {
                          final value = await showPullDownMenu<VideoTopicKind>(
                            context,
                            anchor: anchorRectOf(context),
                            items: [
                              PullDownMenuItem(value: VideoTopicKind.tag, title: L10n.text('Tags'), checked: _kind == VideoTopicKind.tag),
                              PullDownMenuItem(value: VideoTopicKind.search, title: L10n.text('Saved Searches'), checked: _kind == VideoTopicKind.search),
                            ],
                          );
                          if (value != null) setState(() => _kind = value);
                        },
                        child: Row(
                          children: [
                            Expanded(child: Text(L10n.text('Type'))),
                            Text(L10n.text(_kind == VideoTopicKind.tag ? 'Tags' : 'Saved Searches'), style: TegnalType.style(17, color: secondary)),
                            const SizedBox(width: 4),
                            Icon(CupertinoIcons.chevron_up_chevron_down, size: 15, color: secondary),
                          ],
                        ),
                      ),
                    ),
                    FormRow(
                      child: Row(
                        children: [
                          Expanded(
                            child: CupertinoTextField.borderless(
                              controller: _name,
                              padding: EdgeInsets.zero,
                              autocorrect: false,
                              enableSuggestions: false,
                              placeholder: L10n.text('Tag name'),
                              placeholderStyle: TegnalType.style(17, color: tertiary),
                              style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                              onSubmitted: (_) => _add(),
                            ),
                          ),
                          GestureDetector(
                            onTap: _name.text.trim().isEmpty ? null : _add,
                            child: Text(
                              L10n.text('Add'),
                              style: TegnalType.style(17, color: _name.text.trim().isEmpty ? tertiary : TegnalColors.tint.resolveFrom(context)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text('Tags'),
              state: VideoRouter.shared.state!,
              trailing: ToolbarGroup(
                children: [
                  CollectionsEditButton(editing: _editing, onPressed: () => setState(() => _editing = !_editing)),
                  const VideoSiteMenuButton(grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A followed performer or channel as a list row.
class VideoFollowRow extends StatelessWidget {
  const VideoFollowRow({super.key, required this.person, this.editing = false});
  final VideoPerson person;
  final bool editing;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return FormRow(
      separatorInset: 58,
      minHeight: 44,
      onTap: editing
          ? null
          : () {
              final builder = VideoRouter.shared.feedBuilder;
              if (builder != null) {
                Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => builder(person.name, VideoRouter.personRequest(person))));
              }
            },
      child: Row(
        children: [
          if (editing) ...[
            GestureDetector(
              onTap: () => VideoStore.shared.toggleFollow(person),
              child: Icon(CupertinoIcons.minus_circle_fill, size: 22, color: SystemColors.red.resolveFrom(context)),
            ),
            const SizedBox(width: 12),
          ],
          VideoAvatar(person: person, size: 30),
          const SizedBox(width: 12),
          Flexible(child: Text(person.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (person.verified) ...[const SizedBox(width: 4), Icon(CupertinoIcons.checkmark_seal_fill, size: 13, color: SystemColors.blue.resolveFrom(context))],
          const Spacer(),
          Text(VideoText.kind(person.kind), style: TegnalType.style(15, color: secondary)),
          if (!editing) ...[const SizedBox(width: 6), Icon(CupertinoIcons.chevron_right, size: 13, color: secondary.withValues(alpha: 0.6))],
        ],
      ),
    );
  }
}

/// Everyone followed.
class VideoFollowingView extends StatefulWidget {
  const VideoFollowingView({super.key});

  @override
  State<VideoFollowingView> createState() => _VideoFollowingViewState();
}

class _VideoFollowingViewState extends State<VideoFollowingView> {
  bool _editing = false;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: VideoStore.shared,
    builder: (context, _) => SettingsPage(
      title: L10n.text('Following'),
      trailing: GlassTextButton(
        label: L10n.text(_editing ? 'Done' : 'Edit'),
        prominent: _editing,
        elevated: false,
        onPressed: () => setState(() => _editing = !_editing),
      ),
      children: [
        FormSection(
          rowColor: FormColors.listRow.resolveFrom(context),
          children: [for (final person in VideoStore.shared.follows) VideoFollowRow(person: person, editing: _editing)],
        ),
      ],
    ),
  );
}

/// Every category as a picture tile.
class VideoCategoriesView extends StatefulWidget {
  const VideoCategoriesView({super.key});

  @override
  State<VideoCategoriesView> createState() => _VideoCategoriesViewState();
}

class _VideoCategoriesViewState extends State<VideoCategoriesView> {
  List<VideoCategory> _categories = [];
  VideoError? _failure;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _failure = null);
    try {
      final found = await VideoRouter.shared.source.categories();
      if (mounted) setState(() => _categories = found);
    } on Object catch (error) {
      if (mounted) setState(() => _failure = error is VideoError ? error : VideoError.blocked);
    }
  }

  Widget _tile(VideoCategory category) {
    final store = VideoStore.shared;
    final topic = VideoTopic(kind: VideoTopicKind.category, name: category.name, ref: category.id);
    return Builder(
      builder: (tileContext) => GestureDetector(
        onTap: () {
          final builder = VideoRouter.shared.feedBuilder;
          if (builder != null) {
            Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => builder(category.name, VideoRouter.categoryRequest(category))));
          }
        },
        onLongPress: () => showContextMenu(
          tileContext,
          anchor: anchorOf(tileContext),
          child: SizedBox.fromSize(size: anchorOf(tileContext).size, child: _picture(category)),
          actions: [
            ContextMenuAction(
              title: L10n.text(store.isTopicSaved(topic) ? 'Remove Saved Tag' : 'Save Tag'),
              icon: store.isTopicSaved(topic) ? CupertinoIcons.star_slash : CupertinoIcons.star,
              onSelected: () => store.toggleTopic(topic),
            ),
          ],
        ),
        child: _picture(category),
      ),
    );
  }

  Widget _picture(VideoCategory category) => ClipRSuperellipse(
    borderRadius: BorderRadius.circular(12),
    child: AspectRatio(
      aspectRatio: 16 / 10,
      child: Stack(
        fit: StackFit.expand,
        children: [
          VideoRemoteImage(url: category.imageURL, icon: CupertinoIcons.square_grid_2x2),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [Color(0x00000000), Color(0xBF000000)], begin: Alignment.center, end: Alignment.bottomCenter),
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: 10,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  category.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TegnalType.style(15, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
                ),
                if (category.count case final count?)
                  Text(L10n.text('%@ videos', [VideoText.compact(count)]), style: TegnalType.style(11, color: const Color(0xBFFFFFFF))),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final top = rootContentTop(context, pushed: true);
    final failure = _failure;
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: failure != null && _categories.isEmpty
                ? Padding(
                    padding: EdgeInsets.only(top: top + 40),
                    child: VideoFailureView(error: failure, retry: _load),
                  )
                : GridView.builder(
                    padding: EdgeInsets.fromLTRB(16, top + 8, 16, VideoClearance.bottom(context)),
                    gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                      maxCrossAxisExtent: 220,
                      mainAxisSpacing: 14,
                      crossAxisSpacing: 14,
                      childAspectRatio: 16 / 10,
                    ),
                    itemCount: _categories.isEmpty ? 12 : _categories.length,
                    itemBuilder: (context, index) => _categories.isEmpty
                        ? DecoratedBox(
                            decoration: ShapeDecoration(
                              color: TegnalColors.coverPlaceholder.resolveFrom(context),
                              shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                          )
                        : _tile(_categories[index]),
                  ),
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(title: L10n.text('Categories'), state: VideoRouter.shared.state!, onBack: () => Navigator.of(context).pop()),
          ),
        ],
      ),
    );
  }
}

/// Smart in video mode: more of who and what the person keeps watching, picked on this device from
/// what they watched, and what is popular until there is something to go by.
class VideoSmartView extends StatefulWidget {
  const VideoSmartView({super.key, required this.explore, this.recap});
  final VoidCallback explore;

  /// The Recap entry at the top, as the other modes' Smart tabs show it.
  final Widget? recap;

  static VideoFeedRequest? request(VideoInterest interest) {
    switch (interest.kind) {
      case VideoInterestKind.person:
        final payload = interest.payload;
        if (payload == null) return null;
        try {
          return VideoFeedRequest(scope: VideoPersonScope(VideoPerson.fromJson(decodeJsonObject(payload))), sort: VideoSort.mostViewed);
        } on Object {
          return null;
        }
      case VideoInterestKind.category:
        final payload = interest.payload;
        if (payload == null) return null;
        try {
          return VideoFeedRequest(scope: VideoCategoryScope(VideoCategory.fromJson(decodeJsonObject(payload))), sort: VideoSort.hot);
        } on Object {
          return null;
        }
      case VideoInterestKind.tag:
        return VideoFeedRequest(scope: VideoSearchScope(interest.name));
    }
  }

  static IconData symbol(VideoInterestKind kind) => switch (kind) {
    VideoInterestKind.person => CupertinoIcons.person,
    VideoInterestKind.category => CupertinoIcons.square_grid_2x2,
    VideoInterestKind.tag => CupertinoIcons.number,
  };

  static String reason(VideoInterestKind kind) => L10n.text(switch (kind) {
    VideoInterestKind.person => 'video.smart.reason.person',
    VideoInterestKind.category => 'video.smart.reason.category',
    VideoInterestKind.tag => 'video.smart.reason.tag',
  });

  @override
  State<VideoSmartView> createState() => _VideoSmartViewState();
}

class _VideoSmartViewState extends State<VideoSmartView> {
  final _loader = VideoFeedLoader();
  String? _chosen;
  VideoStore get _store => VideoStore.shared;

  /// The strongest few of each kind, so one habit never crowds out the rest.
  List<VideoInterest> get _picks {
    final chosen = [for (final kind in VideoInterestKind.values) ..._store.interests.where((interest) => interest.kind == kind).take(4)];
    return chosen..sort((a, b) => a.weight == b.weight ? a.id.compareTo(b.id) : b.weight.compareTo(a.weight));
  }

  VideoInterest? get _current {
    final picks = _picks;
    return picks.where((interest) => interest.id == _chosen).firstOrNull ?? picks.firstOrNull;
  }

  VideoFeedRequest get _request => (_current == null ? null : VideoSmartView.request(_current!)) ?? const VideoFeedRequest(sort: VideoSort.hot);

  /// Videos already seen to the end are left out.
  Set<String> get _seen => {
    for (final watch in _store.history)
      if (watch.finished) watch.id,
  };

  @override
  void initState() {
    super.initState();
    _loader.addListener(_changed);
    _store.addListener(_storeChanged);
    _load();
  }

  @override
  void dispose() {
    _loader.removeListener(_changed);
    _store.removeListener(_storeChanged);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _storeChanged() {
    _load();
    _changed();
  }

  void _load({bool keeps = false}) {
    final request = _request;
    if (!keeps && _loader.request == request && (_loader.loaded || _loader.phase == VideoPhaseKind.loading)) return;
    unawaited(_loader.load(request, VideoRouter.shared.source, keeps: keeps));
  }

  void _manage() => showAppSheet<void>(context, medium: true, builder: (context, controller) => VideoInterestsView(scrollController: controller));

  @override
  Widget build(BuildContext context) {
    final top = rootContentTop(context);
    final picks = _picks;
    final current = _current;
    final accent = SystemColors.purple.resolveFrom(context);
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return ColoredBox(
      color: FormColors.listBackground.resolveFrom(context),
      child: Stack(
        children: [
          CustomScrollView(
            physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
            slivers: [
              CupertinoSliverRefreshControl(onRefresh: () => _loader.load(_request, VideoRouter.shared.source, keeps: true)),
              SliverToBoxAdapter(child: SizedBox(height: top + 16)),
              if (widget.recap case final recap?)
                SliverToBoxAdapter(
                  child: Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), child: recap),
                ),
              SliverToBoxAdapter(
                child: picks.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
                        child: Container(
                          padding: const EdgeInsets.all(20),
                          decoration: ShapeDecoration(
                            color: FormColors.listRow.resolveFrom(context),
                            shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(26)),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(L10n.text('video.smart.start'), style: TegnalType.style(20, weight: FontWeight.w700)),
                              const SizedBox(height: 14),
                              Text(L10n.text('video.smart.learns'), style: TegnalType.style(15, color: secondary)),
                              const SizedBox(height: 14),
                              SizedBox(
                                width: double.infinity,
                                child: CupertinoButton.filled(color: accent, onPressed: widget.explore, child: Text(L10n.text('Explore Videos'))),
                              ),
                            ],
                          ),
                        ),
                      )
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 24),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          padding: const EdgeInsets.symmetric(horizontal: 20),
                          child: Row(
                            children: [
                              for (final (index, interest) in picks.indexed) ...[
                                if (index > 0) const SizedBox(width: 8),
                                Semantics(
                                  button: true,
                                  selected: interest.id == current?.id,
                                  child: GestureDetector(
                                    onTap: () {
                                      HapticFeedback.selectionClick();
                                      setState(() => _chosen = interest.id);
                                      _load();
                                    },
                                    child: Container(
                                      constraints: const BoxConstraints(minHeight: 40),
                                      padding: const EdgeInsets.symmetric(horizontal: 12),
                                      decoration: ShapeDecoration(
                                        color: interest.id == current?.id ? accent : TegnalColors.label.resolveFrom(context).withValues(alpha: 0.08),
                                        shape: const StadiumBorder(),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            VideoSmartView.symbol(interest.kind),
                                            size: 16,
                                            color: interest.id == current?.id ? const Color(0xFFFFFFFF) : null,
                                          ),
                                          const SizedBox(width: 6),
                                          Text(
                                            interest.name,
                                            maxLines: 1,
                                            style: TegnalType.style(
                                              15,
                                              weight: FontWeight.w500,
                                              color: interest.id == current?.id ? const Color(0xFFFFFFFF) : null,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                sliver: SliverToBoxAdapter(
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              current?.name ?? L10n.text('Popular now'),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(20, weight: FontWeight.w700),
                            ),
                            Text(
                              current == null ? L10n.text('video.smart.popular') : VideoSmartView.reason(current.kind),
                              maxLines: 2,
                              style: TegnalType.style(13, color: secondary),
                            ),
                          ],
                        ),
                      ),
                      if (current != null)
                        VideoPress(
                          label: L10n.text('See All'),
                          onTap: () {
                            final builder = VideoRouter.shared.feedBuilder;
                            if (builder != null) Navigator.of(context).push(CupertinoPageRoute<void>(builder: (_) => builder(current.name, _request)));
                          },
                          child: Container(
                            width: 40,
                            height: 40,
                            decoration: ShapeDecoration(color: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.08), shape: const CircleBorder()),
                            child: const Icon(CupertinoIcons.chevron_right, size: 16),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              ...videoFeedSlivers(context, loader: _loader, hidden: _seen, retry: () => _load(keeps: true)),
              SliverToBoxAdapter(child: SizedBox(height: VideoClearance.bottom(context))),
            ],
          ),
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            child: RootHeader(
              title: L10n.text('Smart'),
              state: VideoRouter.shared.state!,
              showsBanner: false,
              trailing: ToolbarGroup(
                children: [
                  ToolbarIconButton(label: L10n.text('Settings'), icon: CupertinoIcons.slider_horizontal_3, onPressed: _manage),
                  const VideoSiteMenuButton(grouped: true),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// What Smart has learned, to look over and remove.
class VideoInterestsView extends StatelessWidget {
  const VideoInterestsView({super.key, this.scrollController});
  final ScrollController? scrollController;

  @override
  Widget build(BuildContext context) {
    final store = VideoStore.shared;
    return ListenableBuilder(
      listenable: store,
      builder: (context, _) => ScrollEdgeSheet(
        background: mediumSheetGlass,
        bar: SheetNavigationBar(
          title: L10n.text('Smart'),
          trailing: GlassTextButton(label: L10n.text('Done'), prominent: true, onPressed: () => Navigator.of(context).pop()),
        ),
        child: ListView(
          controller: scrollController,
          padding: EdgeInsets.only(top: 76 + 28, bottom: 32 + MediaQuery.paddingOf(context).bottom),
          children: [
            FormSection(
              header: Text(L10n.text('video.smart.learned')),
              footer: Text(L10n.text('video.smart.learnedFooter')),
              children: [
                if (store.interests.isEmpty)
                  FormRow(
                    child: Text(L10n.text('Nothing Saved Yet'), style: TegnalType.style(17, color: TegnalColors.secondaryLabel.resolveFrom(context))),
                  ),
                for (final interest in store.interests.take(60))
                  Dismissible(
                    key: ValueKey(interest.id),
                    direction: DismissDirection.endToStart,
                    onDismissed: (_) => store.removeInterest(interest),
                    background: Container(
                      alignment: Alignment.centerRight,
                      padding: const EdgeInsets.only(right: 20),
                      color: SystemColors.red.resolveFrom(context),
                      child: const Icon(CupertinoIcons.trash, color: Color(0xFFFFFFFF)),
                    ),
                    child: FormRow(
                      child: Row(
                        children: [
                          Icon(VideoSmartView.symbol(interest.kind), size: 20, color: TegnalColors.tint.resolveFrom(context)),
                          const SizedBox(width: 12),
                          Expanded(child: Text(interest.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 28),
            FormSection(
              children: [
                FormRow(
                  onTap: store.interests.isEmpty
                      ? null
                      : () async {
                          final clear = await showCupertinoModalPopup<bool>(
                            context: context,
                            builder: (context) => CupertinoActionSheet(
                              title: Text(L10n.text('video.smart.clear')),
                              actions: [
                                CupertinoActionSheetAction(
                                  isDestructiveAction: true,
                                  onPressed: () => Navigator.pop(context, true),
                                  child: Text(L10n.text('video.smart.clear')),
                                ),
                              ],
                              cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
                            ),
                          );
                          if (clear == true) store.clearInterests();
                        },
                  child: Text(
                    L10n.text('video.smart.clear'),
                    style: TegnalType.style(17, color: SystemColors.red.resolveFrom(context).withValues(alpha: store.interests.isEmpty ? 0.4 : 1)),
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
