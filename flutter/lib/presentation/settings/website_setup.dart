import 'dart:async';
import 'dart:convert';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/booru/booru_account.dart';
import '../../core/booru/booru_browser.dart';
import '../../core/booru/booru_models.dart';
import '../../core/booru/booru_store.dart';
import '../../core/content/content_environment.dart';
import '../../core/content/fixture_content_source.dart';
import '../../core/content/manga_urls.dart';
import '../../core/content/website_detection.dart';
import '../../core/local_folders/local_folders.dart';
import '../local_folders/local_folder_views.dart';
import '../../core/support/l10n.dart';
import '../design/layout_metrics.dart';
import '../design/app_sheet.dart';
import '../design/grouped_form.dart';
import '../library/folder_order_view.dart';
import '../design/symbols.dart';
import '../design/system_colors.dart';
import 'settings_page.dart';
import 'settings_rows.dart';
import '../design/tegnal_theme.dart';
import '../navigation/app_state.dart';
import '../../core/content/content_transport.dart';
import '../../core/content/content_errors.dart';
import '../../core/support/perf_trace.dart';
import '../../core/video/video_models.dart' show VideoEngine;
import '../../core/video/video_store.dart';

/// What an address turned out to be: a comics site or an image board engine.
sealed class ServerType {
  const ServerType();
  static const comics = ComicsServer();

  String get title;
  IconData get icon;

  /// A comics page, an image engine or a video engine, by what the page is made of; null when it is
  /// none the app knows. Nothing is assumed to be comics: the mode is then chosen by hand.
  static ServerType? recognizing(String html) {
    if (WebsiteDetection.comicsKind(html) != null) return comics;
    final engine = BooruEngine.recognizing(html);
    if (engine != null) return BooruServerType(engine);
    final video = VideoEngine.recognizing(html);
    return video == null ? null : VideoServerType(video);
  }

  /// Loads the home page once and recognizes it. The offline run reads the fixture pages.
  /// Throws when the website could not be reached; null when it answered with a page of no known kind.
  static Future<ServerType?> detect(Uri url, {Duration wait = const Duration(seconds: 3)}) async => (await detectKind(url, wait: wait))?.type;

  /// The website's mode and, for a comics website, its kind when the page shows it.
  static Future<({ServerType type, MangaBackend? kind})?> detectKind(Uri url, {Duration wait = const Duration(seconds: 3)}) async =>
      switch (BooruEngine.suggested(url)) {
        // Known beforehand by its address, as on iOS: such a site may answer the app with a browser check.
        final engine? => (type: BooruServerType(engine), kind: null),
        null => await _inspected(url, wait),
      };

  static Future<({ServerType type, MangaBackend? kind})?> _inspected(Uri url, Duration wait) =>
      WebsiteDetection.detect<({ServerType type, MangaBackend? kind})>(
        url,
        load: ContentPreferences.isIsolated ? FixtureWebsites.html : (url) => PerfTrace.span('website inspect', () => inspectWebsite(url), detail: url.host),
        recognizing: (html) => switch (recognizing(html)) {
          final type? => (type: type, kind: WebsiteDetection.comicsKind(html)),
          null => null,
        },
        knownAs: (kind) => kind == 'comics'
            ? (type: comics, kind: WebsiteDetection.knownComicsKind(url.host))
            : (type: VideoServerType(WebsiteDetection.knownVideoEngine(url.host) ?? VideoEngine.tube), kind: null),
        probe: (html) => switch (VideoEngine.recognizing(html)) {
      final engine? => (type: VideoServerType(engine), kind: null),
      null => null,
    },
        // The offline run answers at once.
        wait: ContentPreferences.isIsolated ? Duration.zero : wait,
      );

  /// The mode this type of website opens in.
  AppMode get mode => switch (this) {
    ComicsServer() => AppMode.manga,
    BooruServerType() => AppMode.booru,
    VideoServerType() => AppMode.video,
  };

  /// A plain, bounded GET of a website's home page.
  static Future<String> inspectWebsite(Uri url, {int limit = 2 * 1024 * 1024}) async {
    // The app's own connection, so a site whose name the network filters is reached with ECH.
    final fetcher = ContentTransport.defaultFetcher();
    var current = url;
    for (var redirects = 0; ; redirects++) {
      final reply = await fetcher.send(
        HttpExchange(method: 'GET', url: current, headers: const {'accept': 'text/html,application/xhtml+xml'}, timeout: const Duration(seconds: 20)),
      );
      final location = reply.headers.entries.where((entry) => entry.key.toLowerCase() == 'location').firstOrNull?.value.firstOrNull;
      if (reply.statusCode >= 300 && reply.statusCode < 400 && location != null && redirects < 5) {
        reply.abort?.call();
        final next = current.resolve(location);
        if (next.scheme != 'https') throw const NetworkError(NetworkErrorCode.unsupportedURL);
        current = next;
        continue;
      }
      final bytes = <int>[];
      await for (final chunk in reply.body.timeout(const Duration(seconds: 20))) {
        bytes.addAll(chunk);
        if (bytes.length > limit) break;
      }
      return utf8.decode(bytes, allowMalformed: true);
    }
  }
}

class ComicsServer extends ServerType {
  const ComicsServer();
  @override
  String get title => L10n.text('Comics Mode');
  @override
  IconData get icon => Symbols.book;
  @override
  bool operator ==(Object other) => other is ComicsServer;
  @override
  int get hashCode => 0;
}

class VideoServerType extends ServerType {
  const VideoServerType(this.engine);
  final VideoEngine engine;
  @override
  String get title => L10n.text('Video Mode');
  @override
  IconData get icon => CupertinoIcons.play_rectangle;
  @override
  bool operator ==(Object other) => other is VideoServerType && other.engine == engine;
  @override
  int get hashCode => engine.hashCode + 1;
}

class BooruServerType extends ServerType {
  const BooruServerType(this.engine);
  final BooruEngine engine;
  @override
  String get title => engine.title;
  @override
  IconData get icon => CupertinoIcons.checkmark_circle;
  @override
  bool operator ==(Object other) => other is BooruServerType && other.engine == engine;
  @override
  int get hashCode => engine.hashCode;
}

/// Opens the shared Connect a Website sheet from any library's site menu; set by the app's root.
abstract final class WebsiteConnect {
  static void Function(BuildContext context)? open;

  /// The last item of every site menu.
  static const menuValue = '\u0000connect';
}

/// `WebsiteSetupContent`: the neutral first step when no website is connected.
class WebsiteSetupView extends StatelessWidget {
  const WebsiteSetupView({
    super.key,
    required this.content,
    required this.state,
    this.booru,
    this.importLinks,
    this.topInset = 0,
    this.bottomInset = 0,
    this.folderKind,
  });
  final ContentEnvironment content;
  final AppState state;
  final BooruStore? booru;

  /// Offers a folder on this device in place of a website.
  final LocalFolderKind? folderKind;

  /// `WebsiteImportLinks`, below the mode guide.
  final Widget? importLinks;
  final double topInset;
  final double bottomInset;

  @override
  Widget build(BuildContext context) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    return ColoredBox(
      color: TegnalColors.background.resolveFrom(context),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(24, topInset + 24, 24, bottomInset + 24),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: ReadableWidth.form.value),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(CupertinoIcons.link, size: 58, color: tint),
                const SizedBox(height: 24),
                Text(
                  L10n.text('Connect a Website'),
                  style: TegnalType.style(34, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
                ),
                const SizedBox(height: 24),
                Text(
                  L10n.text('Enter a comics or image website. We’ll detect its type and switch to the right mode.'),
                  style: TegnalType.style(17, color: secondary).copyWith(height: 1.3),
                ),
                const SizedBox(height: 24),
                _ProminentButton(
                  icon: CupertinoIcons.link,
                  label: L10n.text('Enter Website Address'),
                  onPressed: () => showWebsiteConnectionEditor(context, content: content, state: state, booru: booru),
                ),
                if (folderKind case final kind?) ...[
                  const SizedBox(height: 24),
                  UseFolderButton(
                    kind: kind,
                    onPressed: () {
                      final booru = this.booru;
                      if (kind == LocalFolderKind.images && booru != null) {
                        LocalFolderConnect.images(context, booru);
                      } else {
                        LocalFolderConnect.comics(context, content);
                      }
                    },
                  ),
                ],
                const SizedBox(height: 24),
                const WebsiteModeGuide(),
                if (importLinks != null) ...[const SizedBox(height: 24), importLinks!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// `.borderedProminent` with `.controlSize(.large)`: a filled tint capsule.
class _ProminentButton extends StatelessWidget {
  const _ProminentButton({required this.icon, required this.label, required this.onPressed});
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: label,
    excludeSemantics: true,
    child: CupertinoButton(
      padding: EdgeInsets.zero,
      onPressed: onPressed,
      child: Container(
        height: 66,
        alignment: Alignment.center,
        decoration: ShapeDecoration(color: TegnalColors.tint.resolveFrom(context), shape: const StadiumBorder()),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 21, color: const Color(0xFFFFFFFF)),
            const SizedBox(width: 8),
            Text(
              label,
              style: TegnalType.style(17, weight: FontWeight.w500, color: const Color(0xFFFFFFFF)),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The two modes, explained before a website is connected.
class WebsiteModeGuide extends StatelessWidget {
  const WebsiteModeGuide({super.key});

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _mode(context, L10n.text('Comics Mode'), 'Read multi-page works by their work number.', Symbols.book),
      const SizedBox(height: 12),
      _mode(context, L10n.text('Image Mode'), 'Browse individual images using tags.', Symbols.photo),
      const SizedBox(height: 12),
      _mode(context, L10n.text('Video Mode'), 'website.videoModeGuide', CupertinoIcons.play_rectangle),
    ],
  );

  Widget _mode(BuildContext context, String title, String description, IconData icon) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(width: 24, child: Icon(icon, size: 20, color: TegnalColors.tint.resolveFrom(context))),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TegnalType.style(15, weight: FontWeight.w700, color: TegnalColors.label.resolveFrom(context)),
            ),
            const SizedBox(height: 3),
            Text(L10n.text(description), style: TegnalType.style(13, color: TegnalColors.secondaryLabel.resolveFrom(context))),
          ],
        ),
      ),
    ],
  );
}

Future<void> showWebsiteConnectionEditor(
  BuildContext context, {
  required ContentEnvironment content,
  required AppState state,
  BooruStore? booru,
  BooruServer? server,
  String initialAddress = '',
  void Function(BuildContext context, BooruServer server)? validate,
  void Function(BuildContext context, BooruServer server)? cookies,
  Widget Function(BuildContext context, BooruServer server)? account,
  void Function(BuildContext context, BooruServer server)? blacklist,
}) => showAppSheet<void>(
  context,
  builder: (context, controller) => WebsiteConnectionEditor(
    content: content,
    state: state,
    booru: booru,
    server: server,
    initialAddress: initialAddress,
    validate: validate,
    cookies: cookies,
    account: account,
    blacklist: blacklist,
    scrollController: controller,
  ),
);

/// `WebsiteConnectionEditor`: a new website's address and detected mode, or an image
/// server's name and account, with Save.
class WebsiteConnectionEditor extends StatefulWidget {
  const WebsiteConnectionEditor({
    super.key,
    required this.content,
    required this.state,
    this.booru,
    this.server,
    this.initialAddress = '',
    this.validate,
    this.cookies,
    this.account,
    this.blacklist,
    this.scrollController,
  });
  final ContentEnvironment content;
  final AppState state;

  /// Where image servers are saved; without it only comics websites can be connected.
  final BooruStore? booru;

  /// The image server being edited. Its address and mode stay fixed.
  final BooruServer? server;
  final String initialAddress;

  /// Opens the server's validation browser and its cookies while editing.
  final void Function(BuildContext context, BooruServer server)? validate;

  /// The server's account section, where image mode provides one.
  final Widget Function(BuildContext context, BooruServer server)? account;

  /// Opens the server's tag blacklist, which image mode's settings no longer list.
  final void Function(BuildContext context, BooruServer server)? blacklist;
  final void Function(BuildContext context, BooruServer server)? cookies;
  final ScrollController? scrollController;

  @override
  State<WebsiteConnectionEditor> createState() => _WebsiteConnectionEditorState();
}

/// `unknown`: the website answered, with a page of no kind the app knows. `failed`: it could not be reached.
enum _DetectionPhase { idle, checking, recognized, unknown, failed }

class _WebsiteConnectionEditorState extends State<WebsiteConnectionEditor> {
  late final _address = TextEditingController(text: widget.server?.baseURL ?? widget.initialAddress);
  late final _name = TextEditingController(text: widget.server?.displayName ?? '');
  late final _account = TextEditingController();
  late final _apiKey = TextEditingController();

  /// Where the server's images land when no folder is chosen.
  String? _saveFolder;
  /// The mode and type picked by hand; null follows what the address was recognized as.
  late AppMode? _modeChoice = widget.server == null ? null : AppMode.booru;
  late ServerType? _serverTypeChoice = widget.server == null ? null : BooruServerType(widget.server!.engine);

  /// A comics website's kind picked by hand; null leaves it to the app to find out.
  MangaBackend? _kindChoice;
  late bool _showOptions = widget.server != null;
  bool get _allowsComics => widget.server == null;
  _DetectionPhase _phase = _DetectionPhase.idle;
  ServerType? _detected;
  MangaBackend? _detectedKind;
  String? _detectedFor;
  String? _error;
  Timer? _debounce;
  int _generation = 0;

  Uri? get _addressURL {
    try {
      return Uri.parse(BooruServer.validatedURL(_address.text));
    } on Object {
      return null;
    }
  }

  bool get _detectionIsCurrent => _detectedFor != null && _detectedFor == _addressURL?.toString();
  ServerType? get _detectedServerType => _detectionIsCurrent ? _detected : null;
  MangaBackend? get _detectedComicsKind => _detectionIsCurrent ? _detectedKind : null;

  AppMode? get _effectiveMode => _modeChoice ?? _detectedServerType?.mode;

  /// The type within the mode: picked, else recognized, else the mode's only one.
  ServerType? get _effective {
    switch (_effectiveMode) {
      case AppMode.manga:
        return ServerType.comics;
      case AppMode.booru:
        if (_serverTypeChoice case final BooruServerType choice) return choice;
        if (_detectedServerType case final BooruServerType detected) return detected;
        return null;
      case AppMode.video:
        if (_serverTypeChoice case final VideoServerType choice) return choice;
        if (_detectedServerType case final VideoServerType detected) return detected;
        return VideoEngine.values.length == 1 ? VideoServerType(VideoEngine.values.first) : null;
      case null:
        return null;
    }
  }

  static String _modeTitle(AppMode mode) => switch (mode) {
    AppMode.manga => L10n.text('Comics'),
    AppMode.booru => L10n.text('Images'),
    AppMode.video => L10n.text('Videos'),
  };

  String get _automaticKindTitle {
    final kind = _detectedComicsKind;
    return kind == null ? L10n.text('Automatic') : '${L10n.text('Automatic')} · ${kind.title}';
  }

  @override
  void initState() {
    super.initState();
    final server = widget.server;
    if (server != null) {
      try {
        _saveFolder = widget.booru!.database.read((db) => BooruStore.defaultFolder(server.id, db));
      } on Object {
        _saveFolder = null;
      }
      try {
        final credentials = widget.booru!.credentials.read(server.id);
        _account.text = credentials.account;
        _apiKey.text = credentials.apiKey;
      } on Object catch (error) {
        _error = '$error';
      }
    }
    _address.addListener(_addressChanged);
    _addressChanged();
    _account.addListener(_fillPastedAPIAccess);
    _apiKey.addListener(_fillPastedAPIAccess);
  }

  /// Gelbooru's API access line, pasted into either field, fills both.
  void _fillPastedAPIAccess() {
    for (final text in [_account.text, _apiKey.text]) {
      final pasted = BooruCredentials.pastedAPIAccess(text);
      if (pasted == null) continue;
      if (_account.text != pasted.account) _account.text = pasted.account;
      if (_apiKey.text != pasted.apiKey) _apiKey.text = pasted.apiKey;
      return;
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _address.dispose();
    _name.dispose();
    _account.dispose();
    _apiKey.dispose();
    super.dispose();
  }

  void _addressChanged() {
    _debounce?.cancel();
    if (widget.server != null) return setState(() {});
    final url = _addressURL;
    final generation = ++_generation;
    setState(() {
      _phase = _DetectionPhase.idle;
      _detected = null;
      _detectedKind = null;
      _detectedFor = null;
      // A new address is looked at afresh: its mode and type follow what it is recognized as.
      _modeChoice = null;
      _serverTypeChoice = null;
      _kindChoice = null;
    });
    if (url == null) return;
    setState(() => _phase = _DetectionPhase.checking);
    _debounce = Timer(const Duration(milliseconds: 400), () async {
      try {
        final found = await ServerType.detectKind(url);
        if (!mounted || generation != _generation) return;
        setState(() {
          _detected = found?.type;
          _detectedKind = found?.kind;
          _detectedFor = url.toString();
          _phase = found == null ? _DetectionPhase.unknown : _DetectionPhase.recognized;
        });
      } on Object {
        // Not "unknown": the website never answered. Its mode can still be chosen by hand.
        if (mounted && generation == _generation) {
          setState(() {
            _detected = null;
            _detectedKind = null;
            _detectedFor = url.toString();
            _phase = _DetectionPhase.failed;
          });
        }
      }
    });
  }

  void _save() {
    switch (_effective) {
      case ComicsServer():
        // A kind picked by hand is the only one the app looks for on this website.
        ComicSites.setExpectedKind(_kindChoice, site: ContentEnvironment.normalizedComicsAddress(_address.text));
        if (widget.content.verifySite(_address.text)) {
          Navigator.of(context).pop();
          widget.state.mode = AppMode.manga;
        } else {
          setState(() => _error = L10n.text('This address is not supported. Check the website address and try again.'));
        }
      case BooruServerType(:final engine):
        final store = widget.booru;
        if (store == null) return setState(() => _error = L10n.text('This server does not expose this feature.'));
        try {
          final url = BooruServer.validatedURL(_address.text);
          final name = _name.text.trim();
          // Uncategorized is where a server saves unless told otherwise, so it is never stored as a choice.
          final chosenFolder = _saveFolder;
          final value = BooruServer(
            id: widget.server?.id,
            name: name.isEmpty ? (Uri.parse(url).host.isEmpty ? url : Uri.parse(url).host) : name,
            baseURL: url,
            engine: engine,
            saveFolder: widget.server == null || chosenFolder == null || BooruFolder.isUncategorizedID(chosenFolder) ? null : chosenFolder,
          );
          if (store.servers.any((server) => server.id != value.id && server.baseURL == url)) throw const BooruError(BooruErrorKind.duplicateServer);
          final credentials = BooruCredentials(account: _account.text, apiKey: _apiKey.text).normalized;
          if (credentials.account.isEmpty != credentials.apiKey.isEmpty) throw const BooruError(BooruErrorKind.authentication);
          store.credentials.save(credentials, value.id);
          store.saveServer(value);
          if (widget.server == null) store.setSelectedServers([...store.selectedServerIDs, value.id]);
          // Account details saved here sign the account in, as a sign-in on the website does.
          if (!credentials.isEmpty) unawaited(BooruAccountSync.shared?.discover(value, force: true));
          Navigator.of(context).pop();
          widget.state.mode = AppMode.booru;
        } on Object catch (error) {
          setState(() => _error = BooruConnectionMessage.describe(error));
        }
      case VideoServerType(:final engine):
        final url = _addressURL;
        if (url == null || VideoStore.shared.connect(url.toString(), engine: engine) == null) {
          return setState(() => _error = L10n.text('This address is not supported. Check the website address and try again.'));
        }
        Navigator.of(context).pop();
        widget.state.mode = AppMode.video;
      case null:
        break;
    }
  }

  Future<void> _pickSaveFolder(BooruServer server) async {
    final folders = widget.booru?.foldersForServer(server.id) ?? const <BooruFolder>[];
    final picked = await showCupertinoModalPopup<String>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(L10n.text('Default Save Folder')),
        actions: [
          for (final folder in folders) CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, folder.id), child: Text(folder.displayName)),
        ],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
      ),
    );
    if (picked != null) setState(() => _saveFolder = picked);
  }

  /// A list of choices as an action sheet; null when dismissed.
  Future<(T,)?> _pick<T>(String title, List<(T, String)> options) =>
      showCupertinoModalPopup<(T,)>(
      context: context,
      builder: (context) => CupertinoActionSheet(
        title: Text(title),
        actions: [for (final option in options) CupertinoActionSheetAction(onPressed: () => Navigator.pop(context, (option.$1,)), child: Text(option.$2))],
        cancelButton: CupertinoActionSheetAction(onPressed: () => Navigator.pop(context), child: Text(L10n.text('Cancel'))),
      ),
    );

  Future<void> _pickMode() async {
    final modes = _allowsComics ? AppMode.values : const [AppMode.booru];
    final picked = (await _pick<AppMode>(L10n.text('Mode'), [for (final mode in modes) (mode, _modeTitle(mode))]))?.$1;
    if (picked == null || picked == _effectiveMode) return;
    setState(() {
      _modeChoice = picked;
      _serverTypeChoice = null;
      _kindChoice = null;
    });
  }

  Future<void> _pickType() async {
    switch (_effectiveMode) {
      case AppMode.manga:
        // Comics websites are told apart when connecting; Automatic names the kind already seen.
        final picked = await _pick<MangaBackend?>(L10n.text('website.type'), [
          (null, _automaticKindTitle),
          for (final kind in MangaBackend.values) (kind, kind.title),
        ]);
        if (!mounted) return;
        // Dismissing the sheet keeps the current pick; Automatic is a pick of its own.
        if (picked case (final kind,)) setState(() => _kindChoice = kind);
      case AppMode.booru:
        final picked = (await _pick<ServerType>(L10n.text('website.type'), [
          for (final engine in BooruEngine.values) (BooruServerType(engine), engine.shortTitle),
        ]))?.$1;
        if (picked != null && mounted) setState(() => _serverTypeChoice = picked);
      case AppMode.video:
        final picked = (await _pick<ServerType>(L10n.text('website.type'), [
          for (final engine in VideoEngine.values) (VideoServerType(engine), engine.shortTitle),
        ]))?.$1;
        if (picked != null && mounted) setState(() => _serverTypeChoice = picked);
      case null:
        break;
    }
  }

  String get _typeTitle => switch ((_effectiveMode, _effective)) {
    (AppMode.manga, _) => _kindChoice?.title ?? _automaticKindTitle,
    (_, BooruServerType(:final engine)) => engine.shortTitle,
    (_, VideoServerType(:final engine)) => engine.shortTitle,
    _ => L10n.text('Select'),
  };

  Widget _pickerRow({Key? key, required String title, required String value, required VoidCallback onTap}) {
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    return FormRow(
      key: key,
      onTap: onTap,
      child: Row(
        children: [
          Text(title),
          const SizedBox(width: 16),
          Expanded(
            child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, textAlign: TextAlign.end, style: TegnalType.style(17, color: secondary)),
          ),
          const SizedBox(width: 4),
          Icon(CupertinoIcons.chevron_up_chevron_down, size: 15, color: secondary),
        ],
      ),
    );
  }

  Widget _field(TextEditingController controller, String placeholder, {bool secure = false}) => FormRow(
    child: CupertinoTextField.borderless(
      controller: controller,
      padding: EdgeInsets.zero,
      placeholder: placeholder,
      obscureText: secure,
      autocorrect: false,
      enableSuggestions: false,
      style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
      placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final effective = _effective;
    final secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final tint = TegnalColors.tint.resolveFrom(context);
    final canSave = _address.text.trim().isNotEmpty && effective != null;
    return CupertinoPageScaffold(
      backgroundColor: FormColors.background.resolveFrom(context),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            SheetNavigationBar(
              title: L10n.text(widget.server == null ? 'Connect a Website' : 'Edit Server'),
              leading: GlassTextButton(label: L10n.text('Cancel'), onPressed: () => Navigator.of(context).pop()),
              trailing: GlassTextButton(label: L10n.text('Save'), prominent: true, onPressed: canSave ? _save : null),
            ),
            Expanded(
              child: ListView(
                controller: widget.scrollController,
                padding: const EdgeInsets.only(top: 8, bottom: 32),
                children: [
                  FormSection(
                    header: Row(
                      children: [
                        Text(L10n.text('Website Address')),
                        const SizedBox(width: 4),
                        FormHelpButton(
                          title: L10n.text('Website Address'),
                          message: L10n.text('Enter the website’s home address. Automatic identifies the website and opens the matching Comics or Image mode.'),
                        ),
                      ],
                    ),
                    children: [
                      FormRow(
                        child: CupertinoTextField.borderless(
                          controller: _address,
                          enabled: widget.server == null,
                          padding: EdgeInsets.zero,
                          placeholder: 'https://example.com',
                          keyboardType: TextInputType.url,
                          autocorrect: false,
                          enableSuggestions: false,
                          style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                          placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                        ),
                      ),
                      // Every server has a name, used for it throughout the app.
                      if (effective is BooruServerType)
                        FormRow(
                          child: Row(
                            children: [
                              Text(L10n.text('Name')),
                              const SizedBox(width: 12),
                              Expanded(
                                child: CupertinoTextField.borderless(
                                  key: const ValueKey('booru.serverName'),
                                  controller: _name,
                                  padding: EdgeInsets.zero,
                                  placeholder: _addressURL?.host ?? '',
                                  textAlign: TextAlign.end,
                                  autocorrect: false,
                                  style: TegnalType.style(17, color: TegnalColors.label.resolveFrom(context)),
                                  placeholderStyle: TegnalType.style(17, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 26),
                  FormSection(
                    header: Text(L10n.text('Connection')),
                    children: [
                      // The mode and its type follow what the address was recognized as until one is picked.
                      _pickerRow(
                        key: const ValueKey('website.mode'),
                        title: L10n.text('Mode'),
                        value: _effectiveMode == null ? L10n.text('Select') : _modeTitle(_effectiveMode!),
                        onTap: _pickMode,
                      ),
                      if (_effectiveMode != null)
                        _pickerRow(
                          key: ValueKey(_effectiveMode == AppMode.booru ? 'booru.serverEngine' : 'website.type'),
                          title: L10n.text('website.type'),
                          value: _typeTitle,
                          onTap: _pickType,
                        ),
                      if (_modeChoice == null && _phase == _DetectionPhase.checking)
                        FormRow(
                          child: Row(
                            children: [
                              const CupertinoActivityIndicator(),
                              const SizedBox(width: 10),
                              Text(L10n.text('Identifying website…'), style: TegnalType.style(17, color: secondary)),
                            ],
                          ),
                        )
                      else if (_modeChoice == null && _phase == _DetectionPhase.failed && _address.text.trim().isNotEmpty)
                        // Not "unknown": the website never answered.
                        FormRow(
                          key: const ValueKey('website.blocked'),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(CupertinoIcons.wifi_exclamationmark, size: 15, color: SystemColors.orange.resolveFrom(context)),
                              const SizedBox(width: 6),
                              Expanded(child: Text(L10n.text('website.blocked'), style: TegnalType.style(13, color: SystemColors.orange.resolveFrom(context)))),
                            ],
                          ),
                        )
                      else if (_modeChoice == null && _phase == _DetectionPhase.unknown && _address.text.trim().isNotEmpty)
                        FormRow(
                          key: const ValueKey('website.unrecognized'),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(CupertinoIcons.question_circle, size: 15, color: secondary),
                              const SizedBox(width: 6),
                              Expanded(child: Text(L10n.text('website.unrecognized'), style: TegnalType.style(13, color: secondary))),
                            ],
                          ),
                        ),
                    ],
                  ),
                  if (_modeChoice == null && _phase == _DetectionPhase.failed) ...[
                    const SizedBox(height: 26),
                    FormSection(
                      children: [
                        FormRow(
                          onTap: _addressChanged,
                          child: Text(L10n.text('Try Again'), style: TegnalType.style(17, color: tint)),
                        ),
                      ],
                    ),
                  ],
                  if (effective case BooruServerType(:final engine)) ...[
                    const SizedBox(height: 26),
                    FormSection(
                      children: [
                        FormRow(
                          onTap: () => setState(() => _showOptions = !_showOptions),
                          child: Row(
                            children: [
                              Text(L10n.text('Additional Options')),
                              const SizedBox(width: 4),
                              FormHelpButton(
                                title: L10n.text('Additional Options'),
                                message: L10n.text(
                                  'Optional account details can improve access on some websites. Copy them from that website’s account settings; they are stored securely in Keychain.',
                                ),
                              ),
                              const Spacer(),
                              AnimatedRotation(
                                turns: _showOptions ? 0.25 : 0,
                                duration: const Duration(milliseconds: 200),
                                child: Icon(CupertinoIcons.chevron_right, size: 15, color: tint),
                              ),
                            ],
                          ),
                        ),
                        if (_showOptions) ...[
                          if (engine != BooruEngine.oldGelbooru) ...[
                            _field(_account, L10n.text(engine == BooruEngine.gelbooru ? 'User ID' : 'Username')),
                            _field(_apiKey, L10n.text(engine == BooruEngine.moebooru ? 'Password Hash' : 'API Key'), secure: true),
                            if (engine == BooruEngine.gelbooru)
                              FormRow(
                                child: Text(
                                  L10n.text('You can paste the whole “&api_key=…&user_id=…” line from your account options on the website into either field.'),
                                  style: TegnalType.style(13, color: secondary),
                                ),
                              ),
                          ],
                        ],
                      ],
                    ),
                  ],
                  if (widget.server case final server?) ...[
                    if (widget.account case final account?) ...[const SizedBox(height: 26), account(context, server)],
                    const SizedBox(height: 26),
                    FormSection(
                      children: [
                        FormRow(
                          onTap: () => _pickSaveFolder(server),
                          child: Row(
                            children: [
                              Icon(CupertinoIcons.folder, size: 22, color: tint),
                              const SizedBox(width: 12),
                              Expanded(child: Text(L10n.text('Default Save Folder'))),
                              const SizedBox(width: 8),
                              // Capped rather than `Flexible`, so the folder name sits at the trailing edge.
                              ConstrainedBox(
                                constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.45),
                                child: Text(
                                  (_saveFolder == null ? null : widget.booru?.folder(_saveFolder!))?.displayName ?? L10n.text('Uncategorized'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  textAlign: TextAlign.right,
                                  style: TegnalType.style(17, color: secondary),
                                ),
                              ),
                              const SizedBox(width: 4),
                              Icon(CupertinoIcons.chevron_up_chevron_down, size: 15, color: secondary),
                            ],
                          ),
                        ),
                        FormRow(
                          onTap: widget.blacklist == null ? null : () => widget.blacklist!(context, server),
                          child: Row(
                            children: [
                              Icon(CupertinoIcons.eye_slash, size: 22, color: tint),
                              const SizedBox(width: 12),
                              Expanded(child: Text(L10n.text('Tag Blacklist'))),
                              Icon(CupertinoIcons.chevron_right, size: 14, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                            ],
                          ),
                        ),
                        FormRow(
                          onTap: widget.validate == null ? null : () => widget.validate!(context, server),
                          child: Row(
                            children: [
                              Icon(CupertinoIcons.checkmark_shield, size: 22, color: tint),
                              const SizedBox(width: 12),
                              Text(L10n.text('Validate Client'), style: TegnalType.style(17, color: tint)),
                            ],
                          ),
                        ),
                        FormRow(
                          onTap: widget.cookies == null ? null : () => widget.cookies!(context, server),
                          child: Row(
                            children: [
                              Icon(CupertinoIcons.shield_lefthalf_fill, size: 22, color: tint),
                              const SizedBox(width: 12),
                              Expanded(child: Text(L10n.text('Cookies'))),
                              Icon(CupertinoIcons.chevron_right, size: 14, color: TegnalColors.tertiaryLabel.resolveFrom(context)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_error != null) ...[
                    const SizedBox(height: 26),
                    FormSection(
                      children: [
                        FormRow(
                          child: Text(_error!, style: TegnalType.style(17, color: CupertinoColors.systemRed.resolveFrom(context))),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// `ComicSitesView`: the connected comics websites. Tap one to use it, swipe to remove it, or
/// add another.
class ComicSitesPage extends StatefulWidget {
  const ComicSitesPage({super.key, required this.content, required this.state, this.siteAccount});
  final ContentEnvironment content;
  final AppState state;

  /// A website's account section, for its own settings.
  final Widget Function(BuildContext context, String site)? siteAccount;

  @override
  State<ComicSitesPage> createState() => _ComicSitesPageState();
}

class _ComicSitesPageState extends State<ComicSitesPage> {
  static const _priorityFooter =
      'When lists show several websites, a work they share shows from the one higher in this order. Saved works open from the checked website first, then in this order.';
  ContentEnvironment get _content => widget.content;

  @override
  void initState() {
    super.initState();
    _content.addListener(_changed);
  }

  @override
  void dispose() {
    _content.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final tint = TegnalColors.tint.resolveFrom(context);
    final row = FormColors.listRow.resolveFrom(context);
    return SettingsPage(
      title: L10n.text('Website Connection'),
      children: [
        FormSection(
          rowColor: row,
          footer: Text(
            L10n.text(
              'Lists and searches show the checked websites together, as the Explore menu picks them. Saved works remember where they were saved, and a website that numbers its works the same way can open them too.',
            ),
          ),
          children: [
            for (final site in _content.comicSites)
              Dismissible(
                key: ValueKey(site),
                direction: DismissDirection.endToStart,
                background: Container(
                  color: SystemColors.red.resolveFrom(context),
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.only(right: 20),
                  child: Text(L10n.text('Delete'), style: TegnalType.style(17, color: const Color(0xFFFFFFFF))),
                ),
                onDismissed: (_) => _content.removeComicsSite(site),
                // Picks the websites lists show together, as the Explore menu does: several, or none.
                child: FormRow(
                  onTap: () => _content.toggleListedComicSite(site),
                  child: Row(
                    children: [
                      // The check sits before the name, as image servers show theirs.
                      Icon(_content.listedComicSites.contains(site) ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 22, color: tint),
                      const SizedBox(width: 12),
                      if (LocalFolders.isSite(site)) ...[
                        Icon(CupertinoIcons.folder, size: 20, color: TegnalColors.secondaryLabel.resolveFrom(context)),
                        const SizedBox(width: 8),
                      ],
                      Expanded(
                        child: Semantics(
                          selected: _content.listedComicSites.contains(site),
                          child: Text(LocalFolders.displayName(site), maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                      // Each website keeps its own account and check, like an image server.
                      Semantics(
                        button: true,
                        label: '${L10n.text('Website Settings')} ${LocalFolders.displayName(site)}',
                        child: CupertinoButton(
                          key: Key('settings.site.settings.$site'),
                          padding: const EdgeInsets.only(left: 12),
                          minimumSize: const Size(44, 44),
                          onPressed: () {
                            // A connected folder offers its own settings in place of a website's.
                            final folder = LocalFolders.folderForSite(site);
                            if (folder != null) {
                              LocalFolderSettingsPage.push(context, folderID: folder.id, remove: () => _content.removeComicsSite(site));
                              return;
                            }
                            Navigator.of(context).push(
                              CupertinoPageRoute<void>(
                                builder: (_) => ComicSiteSettingsPage(site: site, content: _content, siteAccount: widget.siteAccount),
                              ),
                            );
                          },
                          child: Icon(CupertinoIcons.slider_horizontal_3, size: 22, color: tint),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
        if (_content.comicSites.length > 1) ...[
          settingsSectionGap,
          FormSection(
            rowColor: row,
            footer: Text(L10n.text(_priorityFooter)),
            children: [
              SettingsLinkRow(
                title: L10n.text('Website Priority'),
                icon: CupertinoIcons.arrow_up_arrow_down,
                tinted: true,
                chevron: false,
                onTap: () => showAppSheet<void>(
                  context,
                  builder: (context, controller) => FolderOrderView<String>(
                    title: 'Website Priority',
                    footer: L10n.text(_priorityFooter),
                    folders: [for (final site in _content.comicSites) (id: site, name: LocalFolders.displayName(site))],
                    save: _content.reorderComicSites,
                  ),
                ),
              ),
            ],
          ),
        ],
        settingsSectionGap,
        FormSection(
          rowColor: row,
          footer: Text(L10n.text('A folder on this device shows each folder of images inside it as one work.')),
          children: [
            SettingsLinkRow(
              title: L10n.text('Add Website'),
              icon: CupertinoIcons.plus,
              tinted: true,
              chevron: false,
              onTap: () => showWebsiteConnectionEditor(context, content: _content, state: widget.state),
            ),
            SettingsLinkRow(
              key: const Key('settings.addFolder'),
              title: L10n.text('Connect a Folder'),
              icon: CupertinoIcons.folder_badge_plus,
              tinted: true,
              chevron: false,
              onTap: () => LocalFolderConnect.comics(context, _content),
            ),
          ],
        ),
      ],
    );
  }
}

/// `ComicSiteSettingsView`: a connected website's own settings: which website it is, and its account.
class ComicSiteSettingsPage extends StatefulWidget {
  const ComicSiteSettingsPage({super.key, required this.site, required this.content, this.siteAccount});
  final String site;
  final ContentEnvironment content;
  final Widget Function(BuildContext context, String site)? siteAccount;

  @override
  State<ComicSiteSettingsPage> createState() => _ComicSiteSettingsPageState();
}

class _ComicSiteSettingsPageState extends State<ComicSiteSettingsPage> {
  @override
  void initState() {
    super.initState();
    widget.content.addListener(_changed);
  }

  @override
  void dispose() {
    widget.content.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final row = FormColors.listRow.resolveFrom(context);
    final siteAccount = widget.siteAccount;
    return SettingsPage(
      title: L10n.text('Website Settings'),
      children: [
        FormSection(
          rowColor: row,
          children: [
            SettingsValueRow(title: L10n.text('Website Address'), value: widget.site),
            if (widget.site != widget.content.mangaSiteAddress)
              SettingsLinkRow(
                title: L10n.text('Use This Website'),
                icon: CupertinoIcons.checkmark_circle,
                tinted: true,
                chevron: false,
                onTap: () => widget.content.switchComicsSite(widget.site),
              ),
          ],
        ),
        if (siteAccount != null) siteAccount(context, widget.site),
      ],
    );
  }
}
