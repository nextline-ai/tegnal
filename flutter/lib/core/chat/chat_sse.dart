import 'dart:convert';

import 'chat_models.dart';

/// Reads a `text/event-stream` body in pieces of any size (the WHATWG rules the app needs): lines end in LF, CRLF or CR,
/// a blank line ends an event, `:` starts a comment, `data:` lines join with newlines, one space after the colon is
/// dropped, and an event with no data is not dispatched. Bytes are kept until a whole line is in, so a character split
/// across pieces is never broken. It reads raw bytes: a line reader that drops blank lines would lose the event ends.
class ChatSSEParser {
  final _buffer = <int>[];
  var _eventName = '';
  final _dataLines = <String>[];
  var _hasData = false;

  /// The last piece ended in CR: a LF at the start of the next one belongs to it.
  var _pendingCR = false;

  List<ChatSSEEvent> feed(List<int> chunk) {
    final events = <ChatSSEEvent>[];
    for (final byte in chunk) {
      if (_pendingCR) {
        _pendingCR = false;
        if (byte == 0x0A) continue;
      }
      if (byte == 0x0A || byte == 0x0D) {
        if (byte == 0x0D) _pendingCR = true;
        final event = _line(utf8.decode(_buffer, allowMalformed: true));
        if (event != null) events.add(event);
        _buffer.clear();
      } else {
        _buffer.add(byte);
      }
    }
    return events;
  }

  List<ChatSSEEvent> feedText(String text) => feed(utf8.encode(text));

  /// The stream ended. An event without its closing blank line is dropped, as the standard says.
  List<ChatSSEEvent> finish() {
    _buffer.clear();
    _eventName = '';
    _dataLines.clear();
    _hasData = false;
    _pendingCR = false;
    return const [];
  }

  ChatSSEEvent? _line(String text) {
    if (text.isEmpty) {
      final event = _hasData ? ChatSSEEvent(_eventName.isEmpty ? 'message' : _eventName, _dataLines.join('\n')) : null;
      _eventName = '';
      _dataLines.clear();
      _hasData = false;
      return event;
    }
    if (text.startsWith(':')) return null;
    final colon = text.indexOf(':');
    final field = colon < 0 ? text : text.substring(0, colon);
    var value = colon < 0 ? '' : text.substring(colon + 1);
    if (value.startsWith(' ')) value = value.substring(1);
    switch (field) {
      case 'event':
        _eventName = value;
      case 'data':
        _dataLines.add(value);
        _hasData = true;
      default:
        // `id`, `retry` and unknown fields mean nothing here.
        break;
    }
    return null;
  }
}
