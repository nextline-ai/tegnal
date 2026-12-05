import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cupertino_ui/cupertino_ui.dart';

import '../../core/censor/censor_models.dart';
import '../../core/censor/censor_settings.dart';
import '../../core/chat/chat_capabilities.dart';
import '../../core/chat/chat_exercise_run.dart';
import '../../core/chat/chat_models.dart';
import '../../core/chat/chat_store.dart';
import '../../core/support/l10n.dart';
import '../../core/support/preferences.dart';
import '../design/glass.dart';
import '../design/system_colors.dart';
import '../design/tegnal_theme.dart';
import 'chat_kit.dart';

// The character who holds the censor, sitting on the screen while her task plays in Image Mode (iOS `ChatPet`): a picture,
// the task's timer, and a bubble to talk, to mark the task, and to pick an answer after Done or Skip.

/// Where she sits. Each surface keeps where she was dragged to.
enum ChatPetPlace {
  library,
  viewer,
  chat;

  /// The bubble grows away from the edge she is anchored to.
  bool get opensDown => this != library;
}

/// Whether her bubble is open, and where she has been dragged on each surface.
class ChatPetSession extends ChangeNotifier {
  ChatPetSession._();
  static final shared = ChatPetSession._();

  /// Where the shifts are kept; set once the app's preferences are open. Without it they last for this launch.
  Preferences? defaults;
  final _shifts = <ChatPetPlace, Offset>{};

  bool _open = false;
  bool get open => _open;
  set open(bool value) {
    if (value == _open) return;
    _open = value;
    notifyListeners();
  }

  Offset shift(ChatPetPlace place) {
    if (_shifts[place] case final shift?) return shift;
    final x = defaults?.object('chat.pet.dx.${place.name}'), y = defaults?.object('chat.pet.dy.${place.name}');
    return x is num && y is num ? Offset(x.toDouble(), y.toDouble()) : Offset.zero;
  }

  void move(ChatPetPlace place, Offset to) {
    _shifts[place] = to;
    defaults?.set('chat.pet.dx.${place.name}', to.dx);
    defaults?.set('chat.pet.dy.${place.name}', to.dy);
    notifyListeners();
  }
}

/// She sits here while a conversation's character is playing (`ChatStore.playThread`); nothing otherwise. The parent places
/// her against an edge; she moves from there by her own drag.
class ChatPet extends StatefulWidget {
  const ChatPet({super.key, required this.place});
  final ChatPetPlace place;

  @override
  State<ChatPet> createState() => _ChatPetState();
}

class _ChatPetState extends State<ChatPet> {
  final _draft = TextEditingController();
  Offset _dragging = Offset.zero;

  ChatPetSession get _session => ChatPetSession.shared;
  ChatPetPlace get _place => widget.place;

  @override
  void initState() {
    super.initState();
    _draft.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ChatStore?>(
    valueListenable: ChatStore.live,
    builder: (context, chat, _) {
      if (chat == null) return const SizedBox.shrink();
      return ListenableBuilder(
        listenable: Listenable.merge([chat, _session, ?CensorState.shared, ?CensorModelStore.shared]),
        builder: (context, _) {
          final thread = chat.playThread;
          if (thread == null) return const SizedBox.shrink();
          final run = chat.run;
          final playing = run != null && run.resident && run.threadID == thread ? run : null;
          // The clock ticks on the run itself, so only she redraws every second.
          if (playing == null) return _body(chat, thread, null);
          return ListenableBuilder(listenable: playing, builder: (context, _) => _body(chat, thread, playing));
        },
      );
    },
  );

  Widget _body(ChatStore chat, String thread, ChatExerciseRun? run) {
    final bot = chat.botOf(thread);
    final tint = bot == null ? const Color(0xFFE01C47) : ChatColors.of(bot);
    final base = _session.shift(_place);
    final lift = _session.open && _place == ChatPetPlace.library ? -MediaQuery.viewInsetsOf(context).bottom.clamp(0.0, 320.0) : 0.0;
    final sprite = _sprite(bot, chat, thread, run, tint);
    final open = _session.open;
    return Transform.translate(
      offset: Offset(base.dx + _dragging.dx, base.dy + _dragging.dy + lift),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (open && _place.opensDown) sprite,
          if (open) ...[if (_place.opensDown) const SizedBox(height: 8), _bubble(chat, thread, run, tint), if (!_place.opensDown) const SizedBox(height: 8)],
          if (!open || !_place.opensDown) sprite,
        ],
      ),
    );
  }

  /// Moments the app can see. She decides which picture each one uses, and which one wins.
  Set<String> _moments(ChatStore chat, String thread, ChatExerciseRun? run) => {
    if (CensorState.shared?.broken == true) 'unlocked',
    if (_session.open || chat.isSending(thread)) 'speaking',
    if (run?.goalReached == true) 'finished',
    if (run?.paused == true) 'paused',
    run == null ? 'staying' : 'playing',
  };

  Widget _sprite(ChatBot? bot, ChatStore chat, String thread, ChatExerciseRun? run, Color tint) => Semantics(
    button: true,
    label: L10n.text('chat.pet.character'),
    child: GestureDetector(
      key: const Key('chat.pet'),
      behavior: HitTestBehavior.opaque,
      onTap: () => _session.open = !_session.open,
      onPanUpdate: (details) => setState(() => _dragging += details.delta),
      onPanEnd: (_) {
        final base = _session.shift(_place);
        _session.move(_place, _clamped(base + _dragging));
        setState(() => _dragging = Offset.zero);
      },
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          ChatPetPicture(url: bot?.poseImage(_moments(chat, thread, run))),
          if (run != null) Padding(padding: const EdgeInsets.only(bottom: 4), child: _timer(run, tint)),
        ],
      ),
    ),
  );

  Widget _timer(ChatExerciseRun run, Color tint) => Container(
    key: const Key('chat.pet.timer'),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: ShapeDecoration(color: tint.withValues(alpha: 0.92), shape: const StadiumBorder()),
    child: Text(
      run.isTime ? ChatExerciseText.clock(run.remaining()) : L10n.text('chat.count.of', ['${run.count}', '${run.exercise.goalValue}']),
      style: TegnalType.style(12, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)).copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
    ),
  );

  Widget _bubble(ChatStore chat, String thread, ChatExerciseRun? run, Color tint) {
    final label = TegnalColors.label.resolveFrom(context), secondary = TegnalColors.secondaryLabel.resolveFrom(context);
    final orange = SystemColors.orange.resolveFrom(context);
    final models = CensorModelStore.shared;
    final finishing = chat.finishReplies(thread);
    final failure = chat.failure(thread);
    final canSend = !chat.closed && !chat.isSending(thread) && _draft.text.trim().isNotEmpty;
    return SizedBox(
      width: 280,
      child: Glass.surface(
        cornerRadius: 18,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            shape: RoundedSuperellipseBorder(
              borderRadius: const BorderRadius.all(Radius.circular(18)),
              side: BorderSide(color: tint.withValues(alpha: 0.45)),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 96,
                  child: SingleChildScrollView(
                    reverse: chat.isSending(thread),
                    child: SizedBox(
                      width: double.infinity,
                      child: Text(
                        _line(chat, thread),
                        key: const Key('chat.pet.line'),
                        style: TegnalType.style(15, color: label),
                      ),
                    ),
                  ),
                ),
                if (failure != null) ...[const SizedBox(height: 8), Text(failure.message, style: TegnalType.style(12, color: orange))],
                if (models != null && models.installed.isEmpty) ...[const SizedBox(height: 8), _modelRow(models, tint, secondary, orange)],
                if (finishing != null) ...[
                  const SizedBox(height: 8),
                  // Done or Skip was pressed: one of these goes with the result. Typing below works too.
                  Wrap(
                    key: const Key('chat.pet.replies'),
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (index, reply) in finishing.replies.indexed)
                        ChatChip(
                          key: Key('chat.pet.reply.$index'),
                          text: reply,
                          tint: tint,
                          enabled: !chat.closed,
                          onPressed: () => chat.answerFinish(reply, thread: thread),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: CupertinoTextField.borderless(
                        key: const Key('chat.pet.field'),
                        controller: _draft,
                        placeholder: L10n.text('chat.pet.say'),
                        minLines: 1,
                        maxLines: 3,
                        padding: EdgeInsets.zero,
                        style: TegnalType.style(15, color: label),
                        onSubmitted: (_) => _send(chat, thread),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Semantics(
                      button: true,
                      label: L10n.text('chat.pet.send'),
                      child: GestureDetector(
                        key: const Key('chat.pet.send'),
                        onTap: canSend ? () => _send(chat, thread) : null,
                        child: Icon(CupertinoIcons.arrow_up_circle_fill, size: 28, color: canSend ? tint : secondary),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _controls(chat, thread, run, finishing, tint, secondary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Without a detection model the window covers nothing: the download, then the censor turns on.
  Widget _modelRow(CensorModelStore models, Color tint, Color secondary, Color orange) {
    final progress = models.progressText((id) => models.models.where((listing) => listing.id == id).firstOrNull?.title ?? id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(L10n.text('chat.censor.needsModels'), style: TegnalType.style(12, color: orange)),
        const SizedBox(height: 6),
        if (progress != null)
          Text(progress, style: TegnalType.style(12, color: secondary))
        else
          ChatButton(
            key: const Key('chat.pet.download'),
            title: L10n.text('chat.censor.download'),
            icon: CupertinoIcons.arrow_down_circle_fill,
            tint: tint,
            small: true,
            onPressed: models.isBusy ? null : () => models.download(const [], thenEnable: true),
          ),
        if (models.failure case final failure?)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(failure, style: TegnalType.style(11, color: secondary)),
          ),
      ],
    );
  }

  Widget _controls(ChatStore chat, String thread, ChatExerciseRun? run, ChatFinishReplies? finishing, Color tint, Color secondary) => Row(
    children: [
      if (run != null) ...[
        if (run.isTime)
          _petButton(
            run.paused ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill,
            L10n.text(run.paused ? 'chat.exercise.resume' : 'chat.exercise.pause'),
            run.goalReached ? null : run.togglePause,
          )
        else
          _petButton(CupertinoIcons.plus, L10n.text('Increase Count'), () => run.adjust(1)),
        const SizedBox(width: 8),
        GestureDetector(
          key: const Key('chat.pet.done'),
          onTap: () => _finish(chat, completed: true),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: ShapeDecoration(color: tint, shape: const StadiumBorder()),
            child: Text(
              L10n.text('chat.exercise.done'),
              style: TegnalType.style(15, weight: FontWeight.w700, color: const Color(0xFFFFFFFF)),
            ),
          ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          key: const Key('chat.pet.skip'),
          onTap: () => _finish(chat, completed: false),
          child: Text(
            L10n.text('chat.exercise.skip'),
            style: TegnalType.style(12, weight: FontWeight.w600, color: secondary),
          ),
        ),
      ] else if (finishing == null)
        GestureDetector(
          key: const Key('chat.pet.away'),
          onTap: chat.putPetAway,
          child: Text(
            L10n.text('chat.pet.away'),
            style: TegnalType.style(12, weight: FontWeight.w600, color: secondary),
          ),
        ),
      const Spacer(),
      switch (_place) {
        ChatPetPlace.chat => _petButton(CupertinoIcons.photo, L10n.text('chat.play.pictures'), chat.returnToPictures),
        ChatPetPlace.library => _petButton(CupertinoIcons.chat_bubble_fill, L10n.text('chat.play.talk'), () => chat.present(thread)),
        ChatPetPlace.viewer => _petButton(CupertinoIcons.chat_bubble_fill, L10n.text('chat.play.talk'), () => _talkFromViewer(chat, thread)),
      },
    ],
  );

  Widget _petButton(IconData icon, String label, VoidCallback? action) => Semantics(
    button: true,
    label: label,
    child: GestureDetector(
      onTap: action,
      child: Container(
        width: 28,
        height: 28,
        decoration: BoxDecoration(color: TegnalColors.label.resolveFrom(context).withValues(alpha: 0.1), shape: BoxShape.circle),
        child: Icon(icon, size: 15, color: TegnalColors.label.resolveFrom(context).withValues(alpha: action == null ? 0.3 : 1)),
      ),
    ),
  );

  String _line(ChatStore chat, String thread) {
    if (chat.isSending(thread)) {
      final text = chat.streaming?.text ?? '';
      if (text.trim().isNotEmpty) return text;
    }
    return chat
        .messages(thread)
        .lastWhere(
          (message) => message.role == ChatRole.assistant,
          orElse: () => ChatMessage(role: ChatRole.assistant, text: ''),
        )
        .text;
  }

  void _send(ChatStore chat, String thread) {
    final text = _draft.text;
    if (chat.closed || chat.isSending(thread) || text.trim().isEmpty) return;
    _draft.clear();
    chat.send(text, thread: thread);
  }

  /// Done or Skip stays here: the bubble offers the answers, the one picked goes with the result, and her answer arrives in
  /// the bubble. A new task moves the pictures on its own.
  void _finish(ChatStore chat, {required bool completed}) {
    _session.open = true;
    chat.finishRun(completed: completed);
  }

  /// The conversation opens over the app once the picture viewer has closed.
  void _talkFromViewer(ChatStore chat, String thread) {
    Navigator.of(context).maybePop();
    Future<void>.delayed(const Duration(milliseconds: 450), () => chat.present(thread));
  }

  Offset _clamped(Offset offset) {
    final x = offset.dx.clamp(-300.0, 36.0);
    final y = _place == ChatPetPlace.library ? offset.dy.clamp(-560.0, 36.0) : offset.dy.clamp(-24.0, 640.0);
    return Offset(x, y);
  }
}

/// One pose, downloaded from the character's picture address. Nothing is stored in the app.
class ChatPetPicture extends StatefulWidget {
  const ChatPetPicture({super.key, required this.url});
  final Uri? url;

  @override
  State<ChatPetPicture> createState() => _ChatPetPictureState();
}

class _ChatPetPictureState extends State<ChatPetPicture> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(ChatPetPicture old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) _load();
  }

  Future<void> _load() async {
    final url = widget.url;
    final image = await ChatPetArt.fetch(url);
    if (!mounted || url != widget.url) return;
    // A pose that does not load keeps the one shown.
    if (image != null || url == null) setState(() => _image = image);
  }

  @override
  Widget build(BuildContext context) {
    final url = widget.url;
    if (url != null && url.host == ChatFixtureHost.name) {
      return SizedBox(width: 132, height: 176, child: ChatFixturePicture(name: url.pathSegments.lastOrNull ?? ''));
    }
    final image = _image;
    if (image == null) return const SizedBox(width: 112, height: 148, child: CustomPaint(painter: _PetPlaceholder()));
    return RawImage(image: image, width: 132, fit: BoxFit.contain);
  }
}

/// A downloaded pose. A near-white backdrop becomes transparent so she can sit on the screen.
abstract final class ChatPetArt {
  static final _cache = <Uri, ui.Image>{};

  static Future<ui.Image?> fetch(Uri? url) async {
    if (url == null || url.host == ChatFixtureHost.name) return null;
    if (_cache[url] case final cached?) return cached;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
    try {
      final request = await client.getUrl(url);
      final response = await request.close().timeout(const Duration(seconds: 30));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final builder = BytesBuilder(copy: false);
      await response.forEach(builder.add);
      final codec = await ui.instantiateImageCodec(builder.takeBytes());
      final frame = await codec.getNextFrame();
      final cut = await _cutout(frame.image);
      _cache[url] = cut;
      return cut;
    } on Object {
      return null;
    } finally {
      client.close();
    }
  }

  /// White, and only white, drops out. Skin is warm, so a pixel has to be both bright and colorless.
  static Future<ui.Image> _cutout(ui.Image image) async {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
    if (data == null) return image;
    final bytes = data.buffer.asUint8List();
    for (var index = 0; index < bytes.length; index += 4) {
      final red = bytes[index], green = bytes[index + 1], blue = bytes[index + 2];
      final high = red > green ? (red > blue ? red : blue) : (green > blue ? green : blue);
      final low = red < green ? (red < blue ? red : blue) : (green < blue ? green : blue);
      if (high - low >= 16) continue;
      if (low > 242) {
        bytes[index] = bytes[index + 1] = bytes[index + 2] = bytes[index + 3] = 0;
      } else if (low > 220) {
        // Premultiplied, as the engine reads raw pixels.
        final alpha = (242 - low) * 255 ~/ 22;
        bytes[index] = red * alpha ~/ 255;
        bytes[index + 1] = green * alpha ~/ 255;
        bytes[index + 2] = blue * alpha ~/ 255;
        bytes[index + 3] = alpha;
      }
    }
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(bytes, image.width, image.height, ui.PixelFormat.rgba8888, done.complete);
    return done.future;
  }
}

/// Until her picture arrives, a small stand-in so the bubble can be tried.
class _PetPlaceholder extends CustomPainter {
  const _PetPlaceholder();

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final pink = Paint()..color = const Color(0xFFF58CB3);
    final red = Paint()..color = const Color(0xFFE01C47);
    canvas.drawCircle(center + const Offset(-26, -18), 39, pink);
    canvas.drawCircle(center + const Offset(26, -18), 39, pink);
    for (final side in [-1.0, 1.0]) {
      canvas.save();
      canvas.translate(center.dx + 16 * side, center.dy - 58);
      canvas.rotate(0.49 * side);
      canvas.drawRRect(RRect.fromRectAndRadius(const Rect.fromLTWH(-5, -18, 10, 36), const Radius.circular(5)), red);
      canvas.restore();
    }
    canvas.drawCircle(center + const Offset(0, -8), 32, Paint()..color = const Color(0xFFFFDBC7));
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: center + const Offset(0, 6), width: 34, height: 6), const Radius.circular(3)),
      Paint()..color = const Color(0xFF2E141F),
    );
    canvas.drawCircle(center + const Offset(46, 36), 7, red);
  }

  @override
  bool shouldRepaint(_PetPlaceholder old) => false;
}

/// Closes the screen it is in when a character's task sends the person to Image Mode, as iOS dismisses the conversation and
/// the picture viewer. A handoff made before the screen opened does not count.
class ChatHandoffCloser extends StatefulWidget {
  const ChatHandoffCloser({super.key, required this.child});
  final Widget child;

  @override
  State<ChatHandoffCloser> createState() => _ChatHandoffCloserState();
}

class _ChatHandoffCloserState extends State<ChatHandoffCloser> {
  ChatStore? _store;
  int? _token;

  @override
  void initState() {
    super.initState();
    ChatStore.live.addListener(_attach);
    _attach();
  }

  @override
  void dispose() {
    ChatStore.live.removeListener(_attach);
    _store?.removeListener(_check);
    super.dispose();
  }

  void _attach() {
    final store = ChatStore.live.value;
    if (store == _store) return;
    _store?.removeListener(_check);
    _store = store?..addListener(_check);
    _token = store?.handoff?.token;
  }

  void _check() {
    final token = _store?.handoff?.token;
    if (token == null || token == _token) return;
    _token = token;
    final route = ModalRoute.of(context);
    final navigator = route?.navigator;
    if (route == null || navigator == null) return;
    if (route.isCurrent) {
      navigator.pop();
    } else if (route.isActive) {
      navigator.removeRoute(route);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
