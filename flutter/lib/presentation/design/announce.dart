import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/semantics.dart' show SemanticsService;

/// Says [message] through TalkBack, as VoiceOver's announcement does on iOS: for a notice that shows briefly and is never
/// focused (a save, a download, a verdict). Without a screen reader nothing happens.
void announce(BuildContext context, String message) {
  if (message.trim().isEmpty) return;
  final view = View.maybeOf(context);
  if (view == null) return;
  SemanticsService.sendAnnouncement(view, message, Directionality.maybeOf(context) ?? TextDirection.ltr);
}

/// Says [message] once, when [child] first appears: a verdict or result that comes in place of what was there.
class AnnounceOnShow extends StatefulWidget {
  const AnnounceOnShow({super.key, required this.message, required this.child});
  final String message;
  final Widget child;

  @override
  State<AnnounceOnShow> createState() => _AnnounceOnShowState();
}

class _AnnounceOnShowState extends State<AnnounceOnShow> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) announce(context, widget.message);
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
