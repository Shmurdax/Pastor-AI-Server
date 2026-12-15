import 'dart:convert';

class ChatStreamEvent {
  const ChatStreamEvent({
    required this.type,
    this.text = '',
    this.answer = '',
    this.sources = const [],
    this.messageId,
    this.error = '',
  });

  final String type;
  final String text;
  final String answer;
  final List<String> sources;
  final dynamic messageId;
  final String error;

  bool get isDelta => type == 'delta';
  bool get isReplace => type == 'replace';
  bool get isDone => type == 'done';
  bool get isError => type == 'error';

  factory ChatStreamEvent.fromJson(Map<String, dynamic> json) {
    final sources = <String>[];
    final rawSources = json['sources'];
    if (rawSources is List) {
      for (final item in rawSources) {
        final value = item?.toString() ?? '';
        if (value.isNotEmpty) sources.add(value);
      }
    }
    return ChatStreamEvent(
      type: json['type']?.toString() ?? '',
      text: json['text']?.toString() ?? '',
      answer: json['answer']?.toString() ?? '',
      sources: sources,
      messageId: json['message_id'],
      error: json['error']?.toString() ?? '',
    );
  }
}

/// Pull complete SSE `data:` blocks out of [carry] after appending [chunk].
List<ChatStreamEvent> consumeSseChunk(StringBuffer carry, String chunk) {
  carry.write(chunk);
  final events = <ChatStreamEvent>[];
  while (true) {
    final raw = carry.toString().replaceAll('\r\n', '\n');
    final idx = raw.indexOf('\n\n');
    if (idx < 0) {
      carry
        ..clear()
        ..write(raw);
      break;
    }
    final block = raw.substring(0, idx);
    carry
      ..clear()
      ..write(raw.substring(idx + 2));
    for (final line in block.split('\n')) {
      if (!line.startsWith('data:')) continue;
      final data = line.substring(5).trim();
      if (data.isEmpty || data == '[DONE]') continue;
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) {
        events.add(ChatStreamEvent.fromJson(decoded));
      } else if (decoded is Map) {
        events.add(ChatStreamEvent.fromJson(Map<String, dynamic>.from(decoded)));
      }
    }
  }
  return events;
}

/// Words already on screen stay. A saved copy must not delete them.
String replyTextAfterStream({
  required String streamed,
  required String serverAnswer,
}) {
  if (streamed.trim().isEmpty) return serverAnswer;
  return streamed;
}

/// How far to paint a reply that arrived in one piece, so the words come
/// onto the screen instead of appearing all at once.
int nextReplyRevealEnd(int shown, String target) {
  if (shown >= target.length) return target.length;
  if (shown < 0) shown = 0;
  var next = shown + 48;
  if (next >= target.length) return target.length;
  final newline = target.indexOf('\n', shown + 1);
  if (newline != -1 && newline < next) return newline + 1;
  final space = target.lastIndexOf(' ', next);
  if (space > shown) return space + 1;
  return next;
}

bool isStreamingAiMessage(Map<String, dynamic> message) {
  return message['role'] == 'ai' && message['streaming'] == true;
}

int? indexOfStreamingAi(List<Map<String, dynamic>> messages) {
  for (var i = messages.length - 1; i >= 0; i--) {
    if (isStreamingAiMessage(messages[i])) return i;
  }
  return null;
}

/// Paints [display] into the live AI bubble. Late tokens after stop must not
/// open a second bubble — if the last AI reply is already frozen, ignore them.
void applyChatStreamDelta(List<Map<String, dynamic>> messages, String display) {
  final index = indexOfStreamingAi(messages);
  if (index != null) {
    messages[index]['text'] = display;
    return;
  }
  if (messages.isNotEmpty && messages.last['role'] == 'ai') {
    return;
  }
  messages.add({
    'role': 'ai',
    'text': display,
    'streaming': true,
    'reported': false,
  });
}

/// Ends the live reply in place. Adds a cancelled bubble only when nothing
/// has started painting yet (thinking / pre-token).
void finalizeChatStreamOnStop(
  List<Map<String, dynamic>> messages, {
  required String cancelledText,
  required String raw,
}) {
  final index = indexOfStreamingAi(messages);
  if (index != null) {
    final msg = messages[index];
    msg['streaming'] = false;
    final existing = (msg['text'] as String?)?.trim() ?? '';
    if (raw.trim().isEmpty && existing.isEmpty) {
      msg['localKey'] = 'responseCancelled';
      msg['text'] = cancelledText;
    }
    return;
  }
  if (messages.isNotEmpty && messages.last['role'] == 'ai') {
    messages.last['streaming'] = false;
    return;
  }
  messages.add({
    'role': 'ai',
    'localKey': 'responseCancelled',
    'text': cancelledText,
  });
}

/// Writes the finished answer into the live bubble. Returns false when that
/// bubble is already gone (stopped), so the caller must not add another.
bool completeChatStreamAnswer(
  List<Map<String, dynamic>> messages, {
  required String answer,
  List<String> sources = const [],
  dynamic messageId,
}) {
  final index = indexOfStreamingAi(messages);
  if (index == null) return false;
  final msg = messages[index];
  msg['text'] = answer;
  msg['streaming'] = false;
  msg['sources'] = List<String>.from(sources);
  msg['reported'] = false;
  if (messageId != null) msg['message_id'] = messageId;
  return true;
}

/// Paints a visible server error when the stream drops before any tokens.
/// Partial answers stay in place; late failures after stop are ignored.
void applyChatStreamFailure(
  List<Map<String, dynamic>> messages, {
  required String errorText,
}) {
  final index = indexOfStreamingAi(messages);
  if (index != null) {
    final msg = messages[index];
    msg['streaming'] = false;
    final existing = (msg['text'] as String?)?.trim() ?? '';
    if (existing.isEmpty) {
      msg['localKey'] = 'serverError';
      msg['text'] = errorText;
    }
    return;
  }
  if (messages.isNotEmpty && messages.last['role'] == 'ai') {
    messages.last['streaming'] = false;
    return;
  }
  messages.add({
    'role': 'ai',
    'localKey': 'serverError',
    'text': errorText,
  });
}
