import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/support/l10n.dart';
import '../../core/support/network_bypass.dart' show BypassMode, NetworkBypass;
import '../../core/video/video_account.dart';
import '../../core/video/video_downloads.dart';
import '../../core/video/video_models.dart';
import '../../core/video/video_sources.dart';
import '../../core/video/video_store.dart';
import '../../core/video/video_transport.dart';
import '../../core/content/site_account.dart' show SiteClearance;
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../design/tegnal_theme.dart';
import '../content/viewer_quick_menu.dart' show DownloadProgressRing, downloadProgressValue;
import '../content/work_save_feedback.dart' show HapticFeedbackKind, showCapsuleNotice;
import '../design/alert_dialog.dart';
import '../library/folders_view.dart' show ContentUnavailable;
import '../settings/settings_rows.dart';
import '../settings/site_account_section.dart' show WebCookies;
import 'video_kit.dart';
import 'video_library_view.dart';
import 'video_player_view.dart';
import '../design/announce.dart';

/// Puts downloads and the website account into the screens that show them: the button under the
/// player, the Downloads folder's contents in Saved, and the sections of Video Playback.
void installVideoDownloadsAndAccount() {
  final downloads = VideoDownloads.shared;
  VideoPlayerDetails.extraActions = (context, item) => [VideoDownloadButton(item: item)];
  // Downloads is one of Saved's folders (`VideoDownloadsFolder`): its videos, and the downloads still coming.
  VideoFolderContentsView.downloads = (query) {
    final words = query.toLowerCase().split(RegExp(r'\s+')).where((word) => word.isNotEmpty);
    return [
      for (final item in VideoDownloadsFolder.items(VideoStore.shared, downloads))
        if (words.every([item.title, item.uploader?.name ?? '', ...?item.tags, ...?item.categories].join(' ').toLowerCase().contains))
          (item: item, caption: VideoText.downloadState(downloads.download(item), downloads.progress)),
    ];
  };
  // In Downloads a video goes with its file; a download still coming is cancelled.
  VideoFolderContentsView.removeDownloads = (items) {
    final store = VideoStore.shared;
    for (final item in items) {
      store.isKept(item) ? store.unsave(item) : downloads.remove(item);
    }
  };
  VideoSettingsView.bottom = (context, changed) => [const _DownloadsSection()];
  VideoAccount.changes.addListener(() {
    final client = VideoRouter.shared.source;
    if (client is VideoSiteClient) client.accountChanged();
  });
}

/// Keeps a video on the device, as comics' viewer keeps a work: a ring turns around the icon and fills
/// while the file comes ("Downloading"), the icon is filled once it is whole ("Downloaded"). Tapping a
/// finished one asks before deleting it; tapping one still coming asks before cancelling it, and offers
/// to try again when it stopped.
class VideoDownloadButton extends StatelessWidget {
  const VideoDownloadButton({super.key, required this.item});
  final VideoItem item;

  Future<void> _confirmDelete(BuildContext context) async {
    final delete = await showCupertinoDialog<bool>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Delete Download?')),
        content: Text(L10n.text('This removes the downloaded files from this device.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, true), child: Text(L10n.text('Delete'))),
          CupertinoDialogAction(onPressed: () => Navigator.pop(context, false), child: Text(L10n.text('Cancel'))),
        ],
      ),
    );
    if (delete != true || !context.mounted) return;
    VideoDownloads.shared.remove(item);
    _notice(context, CupertinoIcons.trash, L10n.text('Download deleted'));
  }

  /// Tapped while it downloads: cancel it, or (when it stopped) start it again.
  Future<void> _confirmCancel(BuildContext context) async {
    final downloads = VideoDownloads.shared;
    final stalled = downloads.isStalled(item);
    final choice = await showCupertinoDialog<String>(
      context: context,
      builder: (context) => TegnalAlertDialog(
        title: Text(L10n.text('Cancel Download?')),
        content: Text(L10n.text('What was downloaded so far is deleted.')),
        actions: [
          CupertinoDialogAction(isDestructiveAction: true, onPressed: () => Navigator.pop(context, 'cancel'), child: Text(L10n.text('Cancel Download'))),
          if (stalled) CupertinoDialogAction(onPressed: () => Navigator.pop(context, 'resume'), child: Text(L10n.text('Resume'))),
          CupertinoDialogAction(isDefaultAction: true, onPressed: () => Navigator.pop(context), child: Text(L10n.text('Keep Downloading'))),
        ],
      ),
    );
    if (!context.mounted) return;
    if (choice == 'cancel') {
      downloads.remove(item);
      _notice(context, CupertinoIcons.xmark_circle, L10n.text('Download canceled'));
    } else if (choice == 'resume') {
      downloads.add(item);
    }
  }

  void _notice(BuildContext context, IconData icon, String message) => showCapsuleNotice(
    context,
    icon: icon,
    color: TegnalColors.secondaryLabel.resolveFrom(context),
    message: message,
    bottom: VideoBar.noticeBottom(context),
    haptic: HapticFeedbackKind.selection,
  );

  @override
  Widget build(BuildContext context) {
    final downloads = VideoDownloads.shared;
    return ListenableBuilder(
      listenable: downloads,
      builder: (context, _) {
        final downloaded = downloads.isDownloaded(item);
        final progress = downloads.unfinishedProgress(item);
        final tint = TegnalColors.tint.resolveFrom(context);
        // Drawn as tall as Save's bookmark beside it (a circle at the bookmark's size reads smaller).
        const glyph = 19.0;
        final Widget icon = progress != null
            ? SizedBox.square(
                dimension: glyph + 1,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Center(child: Icon(CupertinoIcons.arrow_down, size: 10, color: tint)),
                    DownloadProgressRing(progress: progress, lineWidth: 2.5),
                  ],
                ),
              )
            : Icon(downloaded ? CupertinoIcons.arrow_down_circle_fill : CupertinoIcons.arrow_down_circle, size: glyph, color: tint);
        return Semantics(
          button: true,
          label: L10n.text(downloaded ? 'Downloaded' : (progress != null ? 'Downloading' : 'video.download')),
          value: progress == null ? null : downloadProgressValue(progress),
          excludeSemantics: true,
          child: Builder(
            builder: (buttonContext) => VideoPress(
              onTap: () {
                if (downloaded) {
                  _confirmDelete(buttonContext);
                } else if (progress != null) {
                  _confirmCancel(buttonContext);
                } else {
                  HapticFeedback.selectionClick();
                  downloads.add(item);
                  announce(buttonContext, L10n.text('Downloading'));
                }
              },
              child: Container(
                height: 50,
                padding: const EdgeInsets.symmetric(horizontal: 18),
                decoration: ShapeDecoration(
                  color: tint.withValues(alpha: 0.15),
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
    if (client is! VideoSiteClient) return;
    setState(() {
      _importing = true;
      _message = null;
    });
    String message;
    try {
      final result = await VideoAccountImport.run(store: VideoStore.shared, folderName: L10n.text('video.account.favoritesFolder'), client: client);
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
            Expanded(
              child: Text(L10n.text('video.account.import'), style: TegnalType.style(17, color: TegnalColors.tint.resolveFrom(context))),
            ),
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
  const VideoSignInView({super.key, this.client});

  /// The website's reader: its sign-in page, its hosts, and how its pages name an account. The chosen
  /// website's when none is given.
  final VideoSiteClient? client;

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

  late final VideoSiteClient _client = widget.client ?? VideoSources.current;

  bool _isSite(Uri url) => _client.isOwn(url.host);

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
    final home = Uri.parse(_client.signInURL);
    final domain = VideoSite.domainOf(home.toString());
    final clearance = SiteClearance.entryFor(home);
    final manager = WebViewCookieManager();
    // The person passed the app's own age check long ago; the website's gate is answered as the app's requests answer it.
    if (_client.engine == VideoEngine.tube) {
      for (final name in ['accessAgeDisclaimerPH', 'age_verified', 'cookiesBannerSeen']) {
        await manager.setCookie(WebViewCookie(name: name, value: '1', domain: '.$domain'));
      }
    }
    // A bot check the app passed for this website lets its sign-in page through too.
    for (final MapEntry(:key, :value) in (clearance?.cookies ?? const <String, String>{}).entries) {
      await manager.setCookie(WebViewCookie(name: key, value: value, domain: '.$domain'));
    }
    // Web views share one proxy setting: video mode's switch decides it while this page is open.
    await NetworkBypass.useWebFor(BypassMode.video);
    late final WebViewController controller;
    controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      // The same browser the app's requests name (the one that passed the website's check), so the sign-in holds for them.
      ..setUserAgent(clearance?.userAgent ?? VideoTransport.userAgent)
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
      ..loadRequest(home);
    _watcher?.cancel();
    // Signed in means: the page asked for a password, and now a page of the website no longer does and
    // offers to sign out (or holds the cookie the website marks an account with). Looked for twice a
    // second, since the page signs in without loading anew.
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
        "JSON.stringify([!!document.querySelector('input[type=password]'), !!document.querySelector('a[href*=\"logout\"], a[href*=\"signout\"], a[href*=\"sign-out\"], a[href*=\"/account/logout\"]')])",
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
    if (!_sawForm || _done) return;
    final origin = Uri.parse('${url.scheme}://${url.host}/');
    final header = await WebCookies.header(origin);
    final cookies = VideoAccount.fromHeader(header, domain: VideoSite.domainOf(origin.toString()));
    final marked = cookies.any((cookie) => cookie.name == 'UID' && cookie.value.isNotEmpty && cookie.value != '0');
    if (state[2] != 'true' && !marked || _done) return;
    _done = true;
    _watcher?.cancel();
    // The account's own page, for reading its favorites and subscriptions later.
    String? name;
    try {
      final link = await controller.runJavaScriptReturningResult(
        "(function(){var a=document.querySelector('a[href*=\"/users/\"]');return a?a.getAttribute('href'):''})()",
      );
      name = _client.accountName('$link'.replaceAll('"', ''));
    } on Object {
      name = null;
    }
    VideoAccount.signIn(cookies, name: name);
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
