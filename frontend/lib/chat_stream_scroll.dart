import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Distance from the end of the thread that still counts as "at the bottom".
const kChatStickToBottomThreshold = 64.0;

/// Extra frames to keep checking after a token. Markdown and font loads can
/// grow the bubble after the frame that painted the new text.
const kChatFollowReflowFrames = 2;

/// What a scroll notification means for sticking to a live reply.
enum ChatFollowSignal {
  dragStart,
  towardStart,
  towardEnd,
  dragEnd,
  contentGrew,
}

/// User drags and wheel ticks count. A jump we made, a ballistic correction,
/// and the list getting taller do not — those used to unpin the reply so the
/// lines being written stayed below the fold.
ChatFollowSignal? chatFollowSignal(Notification notification) {
  if (notification is ScrollMetricsNotification) {
    if (notification.depth != 0) return null;
    final gap =
        notification.metrics.maxScrollExtent - notification.metrics.pixels;
    if (gap > 1) return ChatFollowSignal.contentGrew;
    return null;
  }
  if (notification is! ScrollNotification || notification.depth != 0) {
    return null;
  }
  if (notification is ScrollStartNotification &&
      notification.dragDetails != null) {
    return ChatFollowSignal.dragStart;
  }
  if (notification is ScrollUpdateNotification &&
      notification.dragDetails != null) {
    final delta = notification.scrollDelta ?? 0;
    if (delta < 0) return ChatFollowSignal.towardStart;
    if (delta > 0) return ChatFollowSignal.towardEnd;
    return null;
  }
  if (notification is UserScrollNotification) {
    switch (notification.direction) {
      case ScrollDirection.forward:
        return ChatFollowSignal.towardStart;
      case ScrollDirection.reverse:
        return ChatFollowSignal.towardEnd;
      case ScrollDirection.idle:
        return null;
    }
  }
  if (notification is ScrollEndNotification) {
    return ChatFollowSignal.dragEnd;
  }
  return null;
}

/// Follows a generating reply only while the user is already at the bottom.
///
/// Streaming used to jump the scroll view to the end on every token, which
/// cancelled in-progress drags and locked the viewport to the latest text.
/// Pause follow as soon as the user scrolls away (or starts dragging); resume
/// when they return to the bottom or tap Back to bottom.
class ChatStreamScrollPolicy {
  ChatStreamScrollPolicy({
    this.nearBottomThreshold = kChatStickToBottomThreshold,
  });

  final double nearBottomThreshold;

  bool stickToBottom = true;
  bool userDragging = false;

  bool get shouldFollowStream => stickToBottom && !userDragging;

  void onUserDragStart() {
    userDragging = true;
  }

  /// Mouse wheel / trackpad / drag toward earlier messages.
  void onUserScrollTowardStart() {
    stickToBottom = false;
  }

  /// Mouse wheel / trackpad / drag toward newer messages.
  void onUserScrollTowardEnd(double distanceFromBottom) {
    if (distanceFromBottom <= nearBottomThreshold) {
      stickToBottom = true;
    }
  }

  void onUserDragEnd(double distanceFromBottom) {
    final wasDragging = userDragging;
    userDragging = false;
    if (!wasDragging) return;
    if (distanceFromBottom > nearBottomThreshold) {
      stickToBottom = false;
    }
    // If they dragged back to the live end, [onUserScrollTowardEnd] already
    // restuck. A tiny drag away stays unstuck so the next token cannot yank.
  }

  void pinToBottom() {
    userDragging = false;
    stickToBottom = true;
  }
}

/// Keeps the newest line of a generating reply inside the viewport.
class ChatStreamFollow {
  ChatStreamFollow({
    required this.policy,
    required this.controller,
    this.isGenerating,
    this.onPinned,
  });

  final ChatStreamScrollPolicy policy;
  final ScrollController controller;
  final bool Function()? isGenerating;
  final VoidCallback? onPinned;

  bool programmatic = false;
  bool _queued = false;

  bool handle(Notification notification) {
    if (programmatic) return false;
    switch (chatFollowSignal(notification)) {
      case ChatFollowSignal.dragStart:
        policy.onUserDragStart();
        break;
      case ChatFollowSignal.towardStart:
        policy.onUserScrollTowardStart();
        break;
      case ChatFollowSignal.towardEnd:
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!controller.hasClients) return;
          final position = controller.position;
          policy.onUserScrollTowardEnd(
            position.maxScrollExtent - position.pixels,
          );
        });
        break;
      case ChatFollowSignal.dragEnd:
        if (notification is ScrollNotification) {
          final metrics = notification.metrics;
          policy.onUserDragEnd(metrics.maxScrollExtent - metrics.pixels);
        }
        break;
      case ChatFollowSignal.contentGrew:
        if (isGenerating?.call() == true) followLatest();
        break;
      case null:
        break;
    }
    return false;
  }

  /// Bring the end of the thread on screen, then look again for a few frames
  /// so a bubble that grows after this paint still stays visible.
  void followLatest() {
    if (!policy.shouldFollowStream) return;
    _schedule(0);
  }

  void _schedule(int attempt) {
    if (_queued) return;
    _queued = true;
    // A post-frame callback does not request a frame. Ask for one so a
    // bubble that grows after the token's frame still scrolls into view.
    WidgetsBinding.instance.scheduleFrame();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!policy.shouldFollowStream) return;
      _jumpToBottom();
      if (attempt < kChatFollowReflowFrames) _schedule(attempt + 1);
    });
  }

  void _jumpToBottom() {
    if (!controller.hasClients) return;
    final position = controller.position;
    final distance = position.maxScrollExtent - position.pixels;
    if (distance <= 1) {
      onPinned?.call();
      return;
    }
    programmatic = true;
    try {
      controller.jumpTo(position.maxScrollExtent);
    } finally {
      programmatic = false;
    }
    onPinned?.call();
  }
}
