import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox, ScrollDirection;

import '../../core/content/gallery_content.dart' show PageJump;
import '../../core/support/l10n.dart';
import '../design/context_menu.dart';
import '../design/glass.dart';
import '../navigation/app_header.dart' show ToolbarIconButton;
import '../design/pull_down_menu.dart';
import '../design/symbols.dart';
import '../design/tegnal_theme.dart';
import '../design/alert_dialog.dart';
import 'works_models.dart' show ScrollSearchVisibility;
import 'saved_fast_scroll.dart';

/// `ScrollSearchBar`: a 44 pt glass capsule shared by the library and Explore.
class ScrollSearchBar extends StatelessWidget {
  const ScrollSearchBar({super.key, required this.controller, required this.focusNode, required this.prompt, this.onSubmitted});
  final TextEditingController controller;
  final FocusNode focusNode;
  final String prompt;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Glass.capsule(
        child: SizedBox(
          height: 44,
          child: Padding(
            padding: const EdgeInsets.only(left: 14, right: 14),
            child: Row(
              children: [
                Icon(Symbols.magnifyingglass, size: 20, color: secondary),
                const SizedBox(width: 8),
                Expanded(
                  child: CupertinoTextField.borderless(
                    controller: controller,
                    focusNode: focusNode,
                    placeholder: prompt,
                    padding: EdgeInsets.zero,
                    style: TegnalType.style(16, color: TegnalColors.label.resolveFrom(context)),
                    placeholderStyle: TegnalType.style(16, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                    cursorColor: TegnalColors.tint.resolveFrom(context),
                    autocorrect: false,
                    enableSuggestions: false,
                    textInputAction: TextInputAction.search,
                    onSubmitted: onSubmitted,
                  ),
                ),
                ListenableBuilder(
                  listenable: Listenable.merge([controller, focusNode]),
                  builder: (context, _) {
                    final visible = focusNode.hasFocus || controller.text.isNotEmpty;
                    // Hidden, it is not offered to TalkBack either.
                    return Semantics(
                      button: visible,
                      label: visible ? L10n.text('Clear Search') : null,
                      excludeSemantics: !visible,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: visible ? () => controller.text.isEmpty ? focusNode.unfocus() : controller.clear() : null,
                        child: Opacity(
                          opacity: visible ? 1 : 0,
                          child: SizedBox(width: 32, height: 40, child: Icon(Symbols.xmarkCircleFill, size: 19, color: secondary)),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Where the shared search field sits in a list, and when it tucks itself away.
abstract final class SearchFieldPlacement {
  /// The field's full height in the list: the capsule and its margins.
  static const double height = 56;

  /// Where a list resting near its top settles: shown when pulled down past half the field, tucked
  /// away otherwise. Null once the list rests below the field, or with the field fully in view or out.
  /// [revealed] is how much of the field shows above the content.
  static bool? settle(double revealed) {
    if (revealed <= 0.5 || revealed >= height - 0.5) return null;
    return revealed >= height / 2;
  }

  /// The empty space under a list too short to scroll the field away: enough for the list to
  /// scroll by the field's height. `before` is everything above the filler, the field included.
  static double filler({required double viewport, required double before}) => (viewport + height - before).clamp(0.0, double.infinity);

  /// Whether a list that has just appeared or grown should tuck the field away: only while nobody
  /// has used the list or the field yet, nothing is typed, and the field still shows.
  static bool tucksAway({required bool settled, required bool focused, required String text, required double revealed}) =>
      !settled && !focused && text.isEmpty && revealed > 0.5;

  /// How visible the field is as it slides under the glass bar: gone before its last third leaves
  /// the bar, whole once it is out, so a tucked-away field never shows through the glass.
  static double opacity(double revealed) => ((3 * revealed - height) / (2 * height)).clamp(0.0, 1.0);
}

/// `SearchScrollView`: every viewing-mode list's search field and the choices under it ([controls]:
/// category, sort, language…), in all three modes. They float above the content, slide away as the
/// list is scrolled down and come back as soon as it is scrolled up. What the field offers under
/// itself while it has focus ([panel]) differs by screen; the header and how it shows does not.
///
/// The list's slivers follow [top] (the bar's bottom edge) and the header; a list that cannot be
/// searched sets [showsField] off and shows its controls and content alone.
class SearchScrollView extends StatefulWidget {
  const SearchScrollView({
    super.key,
    required this.controller,
    required this.top,
    required this.text,
    required this.focusNode,
    required this.prompt,
    required this.slivers,
    this.showsField = true,
    this.controls,
    this.onSubmitted,
    this.panel,
    this.onRefresh,
    this.physics,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.onDrag,
    this.fastScroll,
  });

  final ScrollController controller;

  /// Where the list starts under the bar.
  final double top;
  final TextEditingController text;
  final FocusNode focusNode;
  final String prompt;
  final List<Widget> slivers;
  final bool showsField;

  /// A Saved folder's lines, for the handle a long list can be dragged through; null has none.
  final FastScrollSource? fastScroll;

  /// The choices under the field, which hide and show with it.
  final Widget? controls;
  final ValueChanged<String>? onSubmitted;

  /// Shown right under the field while the screen wants it, such as search history or suggestions.
  final Widget? panel;

  /// A pull past the top refreshes the list.
  final Future<void> Function()? onRefresh;
  final ScrollPhysics? physics;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;

  /// Where the content starts: the top of the list, under the header.
  static double contentOffset({required bool showsField}) => 0;

  /// "Jump to Top": the top of the content, the header shown above it.
  static Future<void> scrollToContent(ScrollController controller, {bool showsField = true}) async {
    if (!controller.hasClients) return;
    await controller.animateTo(0, duration: const Duration(milliseconds: 350), curve: Curves.easeInOut);
  }

  @override
  State<SearchScrollView> createState() => _SearchScrollViewState();
}

class _SearchScrollViewState extends State<SearchScrollView> {
  /// Followed on every frame of a scroll without rebuilding: only the header listens to [_shown],
  /// and only the space above the list to [_height].
  final _shown = ValueNotifier(true);
  final _height = ValueNotifier(0.0);
  final _visibility = ScrollSearchVisibility();
  double? _lastY;

  /// While the fast scroller's handle is dragged the list moves by jumps, not by a finger on it.
  bool _jumping = false;

  /// Dragging the handle moves the list as scrolling it down does: the header goes out of the
  /// way, unless the list is at its top.
  void _fastScrolling(bool active) {
    _jumping = active;
    if (active) {
      widget.focusNode.unfocus();
      final y = _scroll.hasClients ? _scroll.offset : 0.0;
      if (y > (_height.value < 15 ? 15.0 : _height.value)) _shown.value = false;
    }
  }

  ScrollController get _scroll => widget.controller;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(SearchScrollView old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_focusChanged);
      widget.focusNode.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_focusChanged);
    _shown.dispose();
    _height.dispose();
    super.dispose();
  }

  void _focusChanged() {
    if (widget.focusNode.hasFocus) _shown.value = true;
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || notification is! ScrollUpdateNotification) return false;
    final metrics = notification.metrics;
    final y = metrics.pixels;
    final last = _lastY;
    _lastY = y;
    // A bounce past the end springs back up on its own; that is not the person scrolling up.
    if (last == null || y > metrics.maxScrollExtent + 1 || last > metrics.maxScrollExtent + 1) return false;
    final top = _height.value < 15 ? 15.0 : _height.value;
    if (_jumping) {
      // Back at the very top the header shows again; elsewhere it stays out of the way.
      if (y <= top) _shown.value = true;
      return false;
    }
    final show = _visibility.update(oldY: last, newY: y, focused: widget.focusNode.hasFocus, top: top);
    if (show != null) _shown.value = show;
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final list = NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: CustomScrollView(
        controller: _scroll,
        keyboardDismissBehavior: widget.keyboardDismissBehavior,
        physics: widget.physics,
        slivers: [
          SliverToBoxAdapter(child: SizedBox(height: widget.top)),
          // Room for the header, so a list at rest starts where it did when the field scrolled with it.
          SliverToBoxAdapter(
            child: ValueListenableBuilder<double>(
              valueListenable: _height,
              builder: (context, height, _) => SizedBox(height: height),
            ),
          ),
          if (widget.onRefresh case final refresh?) CupertinoSliverRefreshControl(onRefresh: refresh),
          ...widget.slivers,
        ],
      ),
    );
    final controls = widget.controls;
    final header = _HeaderSize(
      onSize: (size) {
        if (_height.value != size.height) _height.value = size.height;
      },
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showsField) ScrollSearchBar(controller: widget.text, focusNode: widget.focusNode, prompt: widget.prompt, onSubmitted: widget.onSubmitted),
          ?controls,
        ],
      ),
    );
    final panel = widget.panel;
    return Stack(
      children: [
        Positioned.fill(child: list),
        Positioned(
          left: 0,
          right: 0,
          top: widget.top,
          // Slides up under the bar and fades, so a hidden header never shows through it.
          child: ValueListenableBuilder<bool>(
            valueListenable: _shown,
            builder: (context, shown, child) => AnimatedSlide(
              offset: shown ? Offset.zero : const Offset(0, -1.3),
              duration: Duration(milliseconds: shown ? 350 : 280),
              curve: shown ? Curves.easeOutBack : Curves.easeInOut,
              child: AnimatedOpacity(
                opacity: shown ? 1 : 0,
                duration: Duration(milliseconds: shown ? 200 : 280),
                child: IgnorePointer(
                  ignoring: !shown,
                  child: ExcludeSemantics(excluding: !shown, child: child),
                ),
              ),
            ),
            child: header,
          ),
        ),
        if (widget.fastScroll case final fastScroll?)
          // Under the header, so the handle never covers the field or the choices under it.
          ValueListenableBuilder<double>(
            valueListenable: _height,
            builder: (context, height, scroller) => Positioned(left: 0, right: 0, top: widget.top + height + 4, bottom: fastScroll.bottom + 8, child: scroller!),
            child: FastScroller(controller: _scroll, source: fastScroll, began: () => _fastScrolling(true), ended: () => _fastScrolling(false)),
          ),
        if (widget.showsField && panel != null) Positioned(left: 0, right: 0, top: widget.top + SearchFieldPlacement.height, child: panel),
      ],
    );
  }
}

/// Reports its child's size after each layout that changes it.
class _HeaderSize extends SingleChildRenderObjectWidget {
  const _HeaderSize({required this.onSize, required super.child});
  final ValueChanged<Size> onSize;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderHeaderSize(onSize);

  @override
  void updateRenderObject(BuildContext context, _RenderHeaderSize renderObject) => renderObject.onSize = onSize;
}

class _RenderHeaderSize extends RenderProxyBox {
  _RenderHeaderSize(this.onSize);
  ValueChanged<Size> onSize;
  Size? _reported;

  @override
  void performLayout() {
    super.performLayout();
    if (_reported == size) return;
    _reported = size;
    final reported = size;
    WidgetsBinding.instance.addPostFrameCallback((_) => onSize(reported));
  }
}

/// `TuckedSearchScrollView`: Saved's folder lists, in all three modes. The search field sits above the
/// folders, out of sight until the list is pulled down at its top, and scrolls away with them, as the
/// system's search field does. Every other list floats its field over the content ([SearchScrollView]).
///
/// The list's slivers follow [top] (the bar's bottom edge) and the field.
class TuckedSearchScrollView extends StatefulWidget {
  const TuckedSearchScrollView({
    super.key,
    required this.controller,
    required this.top,
    required this.text,
    required this.focusNode,
    required this.prompt,
    required this.slivers,
    this.showsField = true,
    this.onSubmitted,
    this.panel,
    this.onRefresh,
    this.physics,
    this.keyboardDismissBehavior = ScrollViewKeyboardDismissBehavior.onDrag,
  });

  final ScrollController controller;

  /// Where the list starts under the bar.
  final double top;
  final TextEditingController text;
  final FocusNode focusNode;
  final String prompt;
  final List<Widget> slivers;
  final bool showsField;

  final ValueChanged<String>? onSubmitted;

  /// Shown right under the field while the screen wants it, such as search history or suggestions.
  final Widget? panel;

  /// A pull past the field refreshes the list.
  final Future<void> Function()? onRefresh;
  final ScrollPhysics? physics;
  final ScrollViewKeyboardDismissBehavior keyboardDismissBehavior;

  @override
  State<TuckedSearchScrollView> createState() => _TuckedSearchScrollViewState();
}

class _TuckedSearchScrollViewState extends State<TuckedSearchScrollView> {
  /// Set once the list has been used, so the field never tucks itself away under the person's finger.
  bool _settled = false;
  bool _tuckScheduled = false;

  ScrollController get _scroll => widget.controller;

  /// How much of the field shows above the content.
  double get _revealed => _scroll.hasClients ? SearchFieldPlacement.height - _scroll.offset : SearchFieldPlacement.height;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_focusChanged);
    _scheduleTuck();
  }

  @override
  void didUpdateWidget(TuckedSearchScrollView old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_focusChanged);
      widget.focusNode.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_focusChanged);
    super.dispose();
  }

  /// Focusing the field scrolls it fully into view.
  void _focusChanged() {
    if (!widget.focusNode.hasFocus || !widget.showsField) return;
    _settled = true;
    if (_scroll.hasClients && _scroll.offset > 0.5) _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  void _scheduleTuck() {
    if (_settled || _tuckScheduled || !widget.showsField) return;
    _tuckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _tuckScheduled = false;
      _tuckAway();
    });
  }

  /// While the list first appears and grows, the field starts out of sight above the content.
  void _tuckAway() {
    if (!mounted || !widget.showsField || !_scroll.hasClients) return;
    if (!SearchFieldPlacement.tucksAway(settled: _settled, focused: widget.focusNode.hasFocus, text: widget.text.text, revealed: _revealed)) return;
    final position = _scroll.position;
    final target = SearchFieldPlacement.height.clamp(0.0, position.maxScrollExtent);
    if (target <= position.pixels + 0.5) return;
    _scroll.jumpTo(target);
    // Once tucked away, it stays where the person leaves it.
    if (_revealed <= 0.5) _settled = true;
  }

  void _settle(bool show) {
    _settled = true;
    if (!_scroll.hasClients) return;
    final target = show ? 0.0 : SearchFieldPlacement.height.clamp(0.0, _scroll.position.maxScrollExtent);
    if ((target - _scroll.offset).abs() <= 0.5) return;
    _scroll.animateTo(target, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification && notification.dragDetails != null) _settled = true;
    if (notification is UserScrollNotification && notification.direction != ScrollDirection.idle) _settled = true;
    // After a scroll comes to rest near the top, the field shows fully or tucks away, never half.
    if (notification is ScrollEndNotification && widget.showsField) {
      final show = SearchFieldPlacement.settle(_revealed);
      if (show != null) WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _settle(show) : null);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final list = NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _scheduleTuck();
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: CustomScrollView(
          controller: _scroll,
          keyboardDismissBehavior: widget.keyboardDismissBehavior,
          physics: widget.physics,
          slivers: [
            if (widget.onRefresh case final refresh?) CupertinoSliverRefreshControl(onRefresh: refresh),
            SliverToBoxAdapter(child: SizedBox(height: widget.top)),
            if (widget.showsField)
              SliverToBoxAdapter(
                // Only the field follows the scroll frame by frame; the list is not rebuilt. It fades
                // under the bar, stays whole while focused, and screen readers still reach it.
                child: ListenableBuilder(
                  listenable: Listenable.merge([_scroll, widget.focusNode]),
                  builder: (context, field) =>
                      Opacity(opacity: widget.focusNode.hasFocus ? 1 : SearchFieldPlacement.opacity(_revealed), alwaysIncludeSemantics: true, child: field),
                  child: ScrollSearchBar(controller: widget.text, focusNode: widget.focusNode, prompt: widget.prompt, onSubmitted: widget.onSubmitted),
                ),
              ),
            ...widget.slivers,
            // A list shorter than the screen is padded out, so it can still scroll the field away.
            if (widget.showsField)
              SliverLayoutBuilder(
                builder: (context, constraints) => SliverToBoxAdapter(
                  child: SizedBox(
                    height: SearchFieldPlacement.filler(viewport: constraints.viewportMainAxisExtent, before: constraints.precedingScrollExtent),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final panel = widget.panel;
    if (!widget.showsField || panel == null) return list;
    return Stack(
      children: [
        Positioned.fill(child: list),
        Positioned(left: 0, right: 0, top: widget.top + SearchFieldPlacement.height, child: panel),
      ],
    );
  }
}

/// `ExploreJumpMenu`: Explore's Quick Jump in every mode, before the site menu: back to the top, or
/// straight to a page the way the website's own pager goes there. A website that pages its list by
/// a cursor says so.
class ExploreJumpMenu extends StatelessWidget {
  const ExploreJumpMenu({super.key, required this.jump, required this.firstPage, required this.top, required this.choosePage, required this.first});
  final PageJump jump;

  /// The page the list starts on.
  final int firstPage;
  final VoidCallback top;
  final VoidCallback choosePage;
  final VoidCallback first;

  @override
  Widget build(BuildContext context) => Builder(
    builder: (buttonContext) => ToolbarIconButton(
      label: L10n.text('Quick Jump'),
      icon: CupertinoIcons.arrow_up_arrow_down,
      onPressed: () => showActionMenu(
        buttonContext,
        anchor: anchorRectOf(buttonContext),
        actions: [
          ContextMenuAction(title: L10n.text('Jump to Top'), icon: CupertinoIcons.arrow_up_to_line, onSelected: top),
          if (jump.isAvailable) ...[
            ContextMenuAction(title: L10n.text('Go to Page…'), icon: CupertinoIcons.number, onSelected: choosePage),
            if (firstPage > 1) ContextMenuAction(title: L10n.text('First Page'), icon: CupertinoIcons.arrow_uturn_left, onSelected: first),
          ] else
            ContextMenuAction(title: L10n.text('Go to Page…'), subtitle: L10n.text("This website doesn't number the pages of this list.")),
        ],
      ),
    ),
  );
}

/// `ExplorePageHeader`: above a list opened past its first page, the page it starts on and the way back.
class ExplorePageHeader extends StatelessWidget {
  const ExplorePageHeader({super.key, required this.page, required this.previous, required this.first});
  final int page;
  final VoidCallback previous;
  final VoidCallback first;

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final fill = CupertinoColors.quaternaryLabel.resolveFrom(context);
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: fill.withValues(alpha: fill.a * 0.5),
        shape: const StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Row(
          children: [
            Semantics(
              button: true,
              label: L10n.text('Previous Page'),
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: previous,
                child: SizedBox(width: 40, height: 40, child: Icon(CupertinoIcons.chevron_back, size: 20, color: tint)),
              ),
            ),
            const Spacer(),
            Text(
              L10n.text('Page %@', [groupedNumber(page)]),
              style: TegnalType.style(
                15,
                weight: FontWeight.w600,
                color: TegnalColors.label.resolveFrom(context),
              ).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
            ),
            const Spacer(),
            Semantics(
              button: true,
              label: L10n.text('First Page'),
              excludeSemantics: true,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: first,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 40),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Center(
                      widthFactor: 1,
                      child: Text(L10n.text('First Page'), style: TegnalType.style(15, color: tint)),
                    ),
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

/// `Int.formatted()`: digits grouped by thousands.
String groupedNumber(int value) => '$value'.replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

/// `pageJumpPrompt`: asks which page to go to, as the reader asks, prefilled with [suggested]. The
/// answer is within the list's pages; null when cancelled or not a number.
Future<int?> showPageJumpPrompt(BuildContext context, {required PageJump jump, required int suggested}) async {
  final controller = TextEditingController(text: '${jump.page(suggested) ?? 1}');
  final last = jump.lastPage;
  final typed = await showCupertinoDialog<int>(
    context: context,
    builder: (context) => TegnalAlertDialog(
      title: Text(L10n.text('Go to Page')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(last == null ? L10n.text('Enter a page number.') : L10n.text('Enter a page from 1 to %@.', [groupedNumber(last)])),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: CupertinoTextField(controller: controller, keyboardType: TextInputType.number, placeholder: L10n.text('Page Number'), autofocus: true),
          ),
        ],
      ),
      actions: [
        CupertinoDialogAction(onPressed: () => Navigator.pop(context, int.tryParse(controller.text.trim())), child: Text(L10n.text('Go'))),
        CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
      ],
    ),
  );
  controller.dispose();
  return typed == null ? null : jump.page(typed);
}

/// One bounded, scrollable surface under the search field (`searchResultsPanel`).
class SearchResultsPanel extends StatelessWidget {
  const SearchResultsPanel({super.key, required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    const shape = RoundedSuperellipseBorder(borderRadius: BorderRadius.all(Radius.circular(16)));
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        height: height,
        decoration: ShapeDecoration(
          color: TegnalColors.secondaryBackground.resolveFrom(context),
          shape: shape.copyWith(side: BorderSide(color: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.06))),
          shadows: const [BoxShadow(color: Color(0x1F000000), blurRadius: 16, offset: Offset(0, 4))],
        ),
        clipBehavior: Clip.antiAlias,
        child: child,
      ),
    );
  }
}

/// Recent and saved searches shown while the empty search field has focus.
class SearchHistoryPanel extends StatelessWidget {
  const SearchHistoryPanel({
    super.key,
    required this.history,
    required this.saved,
    required this.open,
    required this.star,
    required this.remove,
    required this.clear,
  });

  final List<String> history;
  final List<String> saved;
  final ValueChanged<String> open;
  final ValueChanged<String> star;
  final ValueChanged<String> remove;
  final VoidCallback clear;

  /// The search field occupies 56 points; leave a small gap above the keyboard.
  static double height(double availableHeight) => (availableHeight - 56 - 12).clamp(0, double.infinity);

  @override
  Widget build(BuildContext context) {
    final recent = history.take(5).toList();
    final savedQueries = saved.toSet().toList();
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final label = TegnalColors.label.resolveFrom(context);
    final divider = Container(height: 0.5, margin: const EdgeInsets.only(left: 12), color: TegnalColors.separator.resolveFrom(context));
    return ListView(
      padding: EdgeInsets.zero,
      children: [
        _Header(title: L10n.text('Search History'), clear: history.isEmpty ? null : () => _confirmClear(context)),
        if (history.isEmpty)
          _Row(
            child: Text(L10n.text('Nothing Saved Yet'), style: TegnalType.style(15, color: secondary)),
          ),
        for (final (index, query) in recent.indexed) ...[
          _Row(
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => open(query),
                    onLongPress: () => _confirmRemove(context, query),
                    child: SizedBox(
                      height: 46,
                      child: Row(
                        children: [
                          Icon(Symbols.clock, size: 17, color: secondary),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              query,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TegnalType.style(15, color: label),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => star(query),
                  child: SizedBox(
                    width: 36,
                    height: 46,
                    child: Icon(saved.contains(query) ? Symbols.starFill : Symbols.star, size: 17, color: CupertinoColors.systemYellow.resolveFrom(context)),
                  ),
                ),
              ],
            ),
          ),
          if (index != recent.length - 1) divider,
        ],
        if (savedQueries.isNotEmpty) ...[
          const SizedBox(height: 20),
          _Header(title: L10n.text('Saved Searches')),
          for (final (index, query) in savedQueries.indexed) ...[
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => open(query),
              onLongPress: () => star(query),
              child: _Row(
                child: Row(
                  children: [
                    Icon(Symbols.starFill, size: 17, color: CupertinoColors.systemYellow.resolveFrom(context)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        query,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TegnalType.style(15, color: label),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (index != savedQueries.length - 1) divider,
          ],
        ],
      ],
    );
  }

  void _confirmClear(BuildContext context) => showCupertinoDialog<void>(
    context: context,
    builder: (context) => TegnalAlertDialog(
      title: Text(L10n.text('Clear History?')),
      content: Text(L10n.text('Search history will be deleted. Saved searches will be kept.')),
      actions: [
        CupertinoDialogAction(
          isDestructiveAction: true,
          onPressed: () {
            Navigator.pop(context);
            clear();
          },
          child: Text(L10n.text('Clear History')),
        ),
        CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
      ],
    ),
  );

  void _confirmRemove(BuildContext context, String query) => showCupertinoModalPopup<void>(
    context: context,
    builder: (context) => CupertinoActionSheet(
      title: Text(query),
      actions: [
        CupertinoActionSheetAction(
          isDestructiveAction: true,
          onPressed: () {
            Navigator.pop(context);
            remove(query);
          },
          child: Text(L10n.text('Remove')),
        ),
      ],
      cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.title, this.clear});
  final String title;
  final VoidCallback? clear;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 12, right: 12),
      child: SizedBox(
        height: 28,
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TegnalType.style(17, weight: FontWeight.w600, color: secondary),
              ),
            ),
            Semantics(
              button: true,
              enabled: clear != null,
              label: L10n.text('Clear History'),
              child: GestureDetector(
                onTap: clear,
                child: SizedBox(
                  width: 36,
                  height: 28,
                  child: Icon(Symbols.trash, size: 19, color: clear == null ? secondary.withValues(alpha: secondary.a * 0.5) : secondary),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: 46),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Align(alignment: Alignment.centerLeft, child: child),
    ),
  );
}

/// A selector's fill: the light tint it always had, over a mostly opaque layer of the page's own
/// background, so it reads the same at the top of a list and stays legible floating over pictures in
/// the search header. A plain colour, no blur, so scrolling under it costs nothing.
Color selectorFill(BuildContext context) =>
    Color.alphaBlend(TegnalColors.tint.resolveFrom(context).withValues(alpha: 0.09), TegnalColors.background.resolveFrom(context).withValues(alpha: 0.75));

/// `BrowseFilterMenu`: a tinted capsule that opens a picker as a pull-down menu.
class BrowseFilterMenu<T> extends StatelessWidget {
  const BrowseFilterMenu({
    super.key,
    required this.title,
    required this.icon,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.semanticLabel,
  });
  final String title;

  /// What a screen reader says instead of [title], such as "Sort: Title".
  final String? semanticLabel;
  final IconData icon;
  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;

  Future<void> _open(BuildContext context) async {
    final value = await showPullDownMenu<T>(
      context,
      anchor: anchorRectOf(context),
      items: [for (final (value, label) in options) PullDownMenuItem(value: value, title: label, checked: value == selected)],
    );
    if (value != null) onSelected(value);
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    return Semantics(
      button: true,
      label: semanticLabel ?? title,
      child: Builder(
        builder: (context) => GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _open(context),
          child: Container(
            constraints: const BoxConstraints(minHeight: 40),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: ShapeDecoration(color: selectorFill(context), shape: const StadiumBorder()),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 19, color: tint),
                const SizedBox(width: 6),
                ExcludeSemantics(
                  excluding: semanticLabel != null,
                  child: Text(
                    title,
                    style: TegnalType.style(15, weight: FontWeight.w500, color: tint),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
