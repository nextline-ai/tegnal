import 'dart:async';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/support/l10n.dart';
import '../../core/video/tube_client.dart';
import '../../core/video/tube_parser.dart';
import '../../core/video/video_account.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_store.dart';
import '../design/app_sheet.dart';
import '../design/context_menu.dart';
import '../design/grouped_form.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import '../library/folders_view.dart' show ContentUnavailable, PressableCard, anchorOf, recentFolderColor;
import '../settings/settings_rows.dart';
import '../settings/site_account_section.dart' show WebCookies;
import 'video_kit.dart';
import 'video_library_view.dart';
import 'video_player_view.dart';
import '../design/announce.dart';

/// Puts downloads and the website account into the screens that show them: the button under the
/// player, the Downloads folder in Saved and its contents, and the sections of Video Playback.
void installVideoDownloadsAndAccount() {
  final downloads = VideoDownloads.shared;
  VideoPlayerDetails.extraActions = (context, item) => [VideoDownloadButton(item: item)];
  videoLibraryExtraFolders = (context, push) => [
    if (downloads.shown.isNotEmpty)
      (style) => PressableCard(
        onTap: () => push(() => const VideoFolderContentsView(kind: VideoContentsKind.downloads)),
        onLongPress: () {},
        child: ListenableBuilder(
          listenable: downloads,
          builder: (context, _) => VideoFolderCard(
            title: L10n.text('video.downloads'),
            color: recentFolderColor,
            items: [for (final entry in downloads.shown.take(4)) entry.item],
            count: downloads.shown.length,
            style: style,
          ),
        ),
      ),
  ];
  VideoFolderContentsView.downloads = (query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
    return [
      for (final entry in downloads.shown)
        if (words.every(entry.item.title.toLowerCase().contains)) (item: entry.item, caption: VideoText.downloadState(entry, downloads.progress)),
    ];
  };
  VideoFolderContentsView.removeDownloads = (items) => items.forEach(downloads.remove);
  VideoSettingsView.bottom = (context, changed) => [const _DownloadsSection()];
  VideoAccount.changes.addListener(() {
    final client = VideoRouter.shared.source;
    if (client is TubeClient) client.accountChanged();
  });
}

/// Keeps a video on the device, and shows how that is going: a ring while it comes, a tick once it is whole.
class VideoDownloadButton extends StatelessWidget {
  const VideoDownloadButton({super.key, required this.item});
  final VideoItem item;

  @override
  Widget build(BuildContext context) {
    final downloads = VideoDownloads.shared;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final entry = downloads.download(item);
        final tint = TegnalColors.tint.resolveFrom(context);
        // Drawn as tall as Save's bookmark beside it (a circle at the bookmark's size reads smaller).
        const glyph = 19.0;
        final Widget icon;
        Color color = tint;
        switch (entry?.state) {
          case null:
            icon = Icon(CupertinoIcons.arrow_down_circle, size: glyph, color: tint);
          case VideoDownloadState.failed:
            color = SystemColors.orange.resolveFrom(context);
            icon = Icon(CupertinoIcons.exclamationmark_circle, size: glyph, color: color);
          case VideoDownloadState.done:
            color = SystemColors.green.resolveFrom(context);
            icon = Icon(CupertinoIcons.checkmark_circle_fill, size: glyph, color: color);
          case VideoDownloadState.waiting || VideoDownloadState.loading:
            final progress = entry!.state == VideoDownloadState.loading ? math.max(0.03, downloads.progress) : 0.0;
            icon = SizedBox.square(
              dimension: glyph + 1,
              child: CustomPaint(painter: _DownloadRing(progress, tint, TegnalColors.tertiaryLabel.resolveFrom(context))),
            );
        }
        return Semantics(
          button: true,
          label: L10n.text(entry == null ? 'video.download' : 'video.removeDownload'),
          value: VideoText.downloadState(entry, downloads.progress) ?? '',
          excludeSemantics: true,
          child: Builder(
            builder: (buttonContext) => VideoPress(
              onTap: () {
                switch (entry?.state) {
                  case null || VideoDownloadState.failed:
                    HapticFeedback.selectionClick();
                    downloads.add(item);
                    announce(buttonContext, L10n.text('video.download.waiting'));
                  case _:
                    showActionMenu(
                      buttonContext,
                      anchor: anchorOf(buttonContext),
                      actions: [
                        ContextMenuAction(
                          title: L10n.text(entry!.state == VideoDownloadState.done ? 'video.removeDownload' : 'Cancel'),
                          icon: entry.state == VideoDownloadState.done ? CupertinoIcons.trash : CupertinoIcons.xmark,
                          destructive: true,
                          onSelected: () => downloads.remove(item),
                        ),
                      ],
                    );
                }
              },
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                decoration: ShapeDecoration(
                  color: color.withValues(alpha: 0.15),
                  shape: RoundedSuperellipseBorder(borderRadius: BorderRadius.circular(14)),
                ),
                alignment: Alignment.center,
                child: icon,
              ),
            ),
          ),
        );
      },
    );
  }
}

class _DownloadRing extends CustomPainter {
  _DownloadRing(this.progress, this.color, this.track);
  final double progress;
  final Color color;
  final Color track;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = (Offset.zero & size).deflate(1.25);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, 0, 2 * math.pi, false, paint..color = track);
    if (progress > 0) canvas.drawArc(rect, -math.pi / 2, 2 * math.pi * progress, false, paint..color = color);
  }

  @override
  bool shouldRepaint(_DownloadRing old) => old.progress != progress || old.color != color;
}

/// A connected website's account, on that website's own settings page.
class VideoAccountSection extends StatelessWidget {
  const VideoAccountSection({super.key, required this.site});
  final VideoSite site;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: VideoAccount.changes,
    builder: (context, _, _) => FormSection(
      prominentHeader: true,
      rowColor: FormColors.listRow.resolveFrom(context),
      header: Text(L10n.text('video.account')),
      footer: Text(L10n.text('video.account.footer')),
      children: VideoAccount.isSignedIn
          ? [
              SettingsValueRow(title: L10n.text('video.account'), value: VideoAccount.name ?? L10n.text('video.account.signedIn')),
              const _ImportRow(),
              SettingsLinkRow(title: L10n.text('Sign Out'), destructive: true, chevron: false, onTap: VideoAccount.signOut),
            ]
          : [
              SettingsLinkRow(
                title: L10n.text('Sign In to Website'),
                tinted: true,
                chevron: false,
                onTap: () {
                  // Signing in from a website's page signs in to that website.
                  VideoStore.shared.select(site);
                  showAppSheet<void>(context, builder: (context, controller) => const VideoSignInView());
                },
              ),
            ],
    ),
  );
}

/// Brings the account's favorites and subscriptions into the library, and says what it brought.
class _ImportRow extends StatefulWidget {
  const _ImportRow();

  @override
  State<_ImportRow> createState() => _ImportRowState();
}

class _ImportRowState extends State<_ImportRow> {
  bool _importing = false;
  String? _message;

  Future<void> _import() async {
    final client = VideoRouter.shared.source;
    if (client is! TubeClient) return;
    setState(() {
      _importing = true;
      _message = null;
    });
    String message;
    try {
      final result = await VideoAccountImport.run(
        store: VideoStore.shared,
        folderName: L10n.text('video.account.favoritesFolder'),
        favorites: client.accountFavorites,
        subscriptions: client.accountSubscriptions,
      );
      message = L10n.text('video.account.imported', ['${result.videos}', '${result.people}']);
    } on Object catch (error) {
      message = VideoText.message(error is VideoError ? error : VideoError.blocked).detail;
    }
    if (mounted) {
      setState(() {
        _importing = false;
        _message = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) => FormRow(
    onTap: _importing ? null : _import,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(L10n.text('video.account.import'), style: TegnalType.style(17, color: TegnalColors.tint.resolveFrom(context)))),
            if (_importing) const CupertinoActivityIndicator(),
          ],
        ),
        if (_message case final message?) ...[
          const SizedBox(height: 4),
          Text(message, style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
        ],
      ],
    ),
  );
}

/// Downloads, in Video Playback: quality, Wi-Fi only, what they take and deleting them.
class _DownloadsSection extends StatefulWidget {
  const _DownloadsSection();

  @override
  State<_DownloadsSection> createState() => _DownloadsSectionState();
}

class _DownloadsSectionState extends State<_DownloadsSection> {
  Future<void> _confirmDeleteAll() async {
    final delete = await showCupertinoModalPopup<bool>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('video.download.deleteAll')),
        actions: [
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () => Navigator.pop(context, true),
            child: Text(L10n.text('video.download.deleteAll')),
          ),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (delete == true) VideoDownloads.shared.removeAll();
  }

  @override
  Widget build(BuildContext context) {
    final downloads = VideoDownloads.shared;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) => FormSection(
        prominentHeader: true,
        rowColor: FormColors.listRow.resolveFrom(context),
        header: Text(L10n.text('video.downloads')),
        footer: Text(L10n.text('video.download.footer')),
        children: [
          SettingsPickerRow<int>(
            title: L10n.text('video.download.quality'),
            options: [
              for (final height in [1080, 720, 480, 240]) (height, '${height}p'),
            ],
            selected: VideoDownloadPreferences.quality,
            onSelected: (value) => setState(() => VideoDownloadPreferences.quality = value),
          ),
          SettingsToggleRow(
            title: L10n.text('video.download.wifi'),
            value: VideoDownloadPreferences.onWiFiOnly,
            onChanged: (value) {
              setState(() => VideoDownloadPreferences.onWiFiOnly = value);
              downloads.run();
            },
          ),
          SettingsValueRow(title: L10n.text('video.download.storage'), value: VideoText.bytes(downloads.totalBytes)),
          SettingsLinkRow(
            title: L10n.text('video.download.deleteAll'),
            destructive: true,
            chevron: false,
            onTap: downloads.entries.isEmpty ? null : _confirmDeleteAll,
          ),
        ],
      ),
    );
  }
}

/// The website's own sign-in page (`VideoSignInView`). The password goes to the website and nowhere else;
/// once the page has signed in, the cookies it set are kept and sent with the app's requests.
///
/// The page opens in the app's web view, which takes the app's network route past name filtering, with the
/// app's own request user agent and the website's age-gate cookies already answered. The web view's cookies
/// are cleared before and after, so nothing of it stays behind but the cookies kept.
class VideoSignInView extends StatefulWidget {
  const VideoSignInView({super.key});

  @override
  State<VideoSignInView> createState() => _VideoSignInViewState();
}

class _VideoSignInViewState extends State<VideoSignInView> {
  WebViewController? _controller;
  bool _loading = true;
  double _progress = 0;
  String? _failure;
  Timer? _watcher;
  bool _sawForm = false;
  bool _done = false;

  static bool _isSite(Uri url) => TubeParser.isOwn(url.host);

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _watcher?.cancel();
    unawaited(WebCookies.clear().catchError((Object _) {}));
    super.dispose();
  }

  Future<void> _start() async {
    try {
      await WebCookies.clear();
    } on Object {
      // A web view without a cookie store of its own starts as it is.
    }
    // The person passed the app's own age check long ago; the website's gate is answered as the app's requests answer it.
    final manager = WebViewCookieManager();
    for (final name in ['accessAgeDisclaimerPH', 'age_verified', 'cookiesBannerSeen']) {
      await manager.setCookie(WebViewCookie(name: name, value: '1', domain: '.${TubeParser.domain}'));
    }
    late final WebViewController controller;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // The same browser the app's requests name, so the sign-in holds for them.
      ..setUserAgent(TubeClient.userAgent)
      ..setNavigationDelegate(
        NavigationDelegate(
          // Only secure pages, and nothing opened in a window of its own.
          onNavigationRequest: (request) {
            final url = Uri.tryParse(request.url);
            return url != null && (url.scheme == 'https' || request.url == 'about:blank') ? NavigationDecision.navigate : NavigationDecision.prevent;
          },
          onPageStarted: (_) {
            if (mounted) setState(() => _loading = true);
          },
          onProgress: (value) {
            if (mounted) setState(() => _progress = value / 100);
          },
          onPageFinished: (_) {
            if (mounted) setState(() => _loading = false);
          },
          onWebResourceError: (error) {
            if (error.isForMainFrame == false || error.errorType == WebResourceErrorType.unknown && error.errorCode == -3) return;
            if (mounted) {
              setState(() {
                _loading = false;
                _failure = error.description;
              });
            }
          },
        ),
      )
      ..loadRequest(Uri.parse('${TubeParser.base}/login'));
    _watcher?.cancel();
    // Signed in means: the page asked for a password, and now a page of the website no longer does and
    // offers to sign out. Looked for twice a second, since the page signs in without loading anew.
    _watcher = Timer.periodic(const Duration(milliseconds: 500), (_) => _check(controller));
    if (mounted) setState(() => _controller = controller);
  }

  Future<void> _check(WebViewController controller) async {
    if (_done || !mounted || _loading) return;
    final page = await controller.currentUrl();
    final url = page == null ? null : Uri.tryParse(page);
    if (url == null || !_isSite(url)) return;
    final Object? result;
    try {
      result = await controller.runJavaScriptReturningResult(
        "JSON.stringify([!!document.querySelector('input[type=password]'), !!document.querySelector('a[href*=\"/user/logout\"], a[href*=\"logout\"]')])",
      );
    } on Object {
      return;
    }
    final text = '$result'.replaceAll(r'\"', '"').replaceAll('"', '');
    final state = RegExp(r'\[(true|false),(true|false)\]').firstMatch(text);
    if (state == null) return;
    if (state[1] == 'true') {
      _sawForm = true;
      return;
    }
    if (!_sawForm || state[2] != 'true' || _done) return;
    _done = true;
    _watcher?.cancel();
    // The account's own page, for reading its favorites and subscriptions later.
    String? name;
    try {
      final link = await controller.runJavaScriptReturningResult(
        "(function(){var a=document.querySelector('a[href*=\"/users/\"]');return a?a.getAttribute('href'):''})()",
      );
      name = TubeParser.accountNameFromLink('$link');
    } on Object {
      name = null;
    }
    final header = await WebCookies.header(Uri.parse('${TubeParser.base}/'));
    VideoAccount.signIn(VideoAccount.fromHeader(header), name: name);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    final Widget body;
    if (failure != null) {
      body = Center(
        child: ContentUnavailable(
          icon: CupertinoIcons.wifi_exclamationmark,
          title: L10n.text('Unable to Load'),
          description: failure,
          action: CupertinoButton.filled(
            onPressed: () {
              setState(() {
                _failure = null;
                _loading = true;
                _sawForm = false;
              });
              _start();
            },
            child: Text(L10n.text('Try Again')),
          ),
        ),
      );
    } else {
      body = Column(
        children: [
          if (_loading) CupertinoLinearActivityIndicator(progress: _progress.clamp(0.05, 1)),
          Expanded(child: _controller == null ? const SizedBox.shrink() : WebViewWidget(controller: _controller!)),
        ],
      );
    }
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: Column(
        children: [
          SheetNavigationBar(
            title: L10n.text('Sign In to Website'),
            leading: GlassTextButton(label: L10n.text('Cancel'), onPressed: () => Navigator.of(context).pop()),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }
}
