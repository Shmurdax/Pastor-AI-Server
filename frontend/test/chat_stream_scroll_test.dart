import 'package:flutter/material.dart';
import 'package:flutter_application_1/chat_stream_scroll.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('follows the stream until the user scrolls away', () {
    final policy = ChatStreamScrollPolicy();
    expect(policy.shouldFollowStream, isTrue);

    policy.onUserScrollTowardStart();
    expect(policy.stickToBottom, isFalse);
    expect(policy.shouldFollowStream, isFalse);
  });

  test('pauses follow for the whole drag so jumpTo cannot cancel it', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserDragStart();
    expect(policy.shouldFollowStream, isFalse);

    // Still near the bottom mid-drag — must not resume until the gesture ends.
    policy.onUserScrollTowardStart();
    expect(policy.shouldFollowStream, isFalse);

    policy.onUserDragEnd(400);
    expect(policy.userDragging, isFalse);
    expect(policy.stickToBottom, isFalse);
    expect(policy.shouldFollowStream, isFalse);
  });

  test('a short drag away stays unstuck after release', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserDragStart();
    policy.onUserScrollTowardStart();
    policy.onUserDragEnd(20);
    expect(policy.shouldFollowStream, isFalse);
  });

  test('resumes follow when the user returns to the bottom', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserScrollTowardStart();
    expect(policy.shouldFollowStream, isFalse);

    policy.onUserScrollTowardEnd(120);
    expect(policy.shouldFollowStream, isFalse);

    policy.onUserScrollTowardEnd(20);
    expect(policy.shouldFollowStream, isTrue);
  });

  test('resumes follow after dragging back to the bottom', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserScrollTowardStart();
    policy.onUserDragStart();
    policy.onUserScrollTowardEnd(10);
    policy.onUserDragEnd(10);
    expect(policy.shouldFollowStream, isTrue);
  });

  test('ScrollEnd without a drag does not restick a wheel scroll away', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserScrollTowardStart();
    policy.onUserDragEnd(10);
    expect(policy.shouldFollowStream, isFalse);
  });

  test('pinToBottom restores follow after the user scrolled away', () {
    final policy = ChatStreamScrollPolicy();
    policy.onUserDragStart();
    policy.onUserScrollTowardStart();
    policy.onUserDragEnd(800);

    policy.pinToBottom();
    expect(policy.userDragging, isFalse);
    expect(policy.shouldFollowStream, isTrue);
  });

  testWidgets('dragging up unsticks so later jumps cannot pin the list',
      (tester) async {
    final policy = ChatStreamScrollPolicy();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final follow = ChatStreamFollow(
      policy: policy,
      controller: controller,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: NotificationListener<Notification>(
          onNotification: follow.handle,
          child: ListView.builder(
            controller: controller,
            itemCount: 40,
            itemBuilder: (_, i) => SizedBox(height: 80, child: Text('item $i')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(policy.shouldFollowStream, isTrue);

    await tester.drag(find.byType(ListView), const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(policy.shouldFollowStream, isFalse);

    final offsetAfterUserScroll = controller.offset;
    if (policy.shouldFollowStream) {
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pump();
    }
    expect(controller.offset, offsetAfterUserScroll);
  });

  testWidgets('a physics correction does not unpin a live reply',
      (tester) async {
    final policy = ChatStreamScrollPolicy();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final follow = ChatStreamFollow(
      policy: policy,
      controller: controller,
      isGenerating: () => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: NotificationListener<Notification>(
          onNotification: follow.handle,
          child: ListView.builder(
            controller: controller,
            itemCount: 40,
            itemBuilder: (_, i) => SizedBox(height: 80, child: Text('item $i')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(policy.shouldFollowStream, isTrue);

    // Content corrections and our own jumps move the offset without a finger.
    controller.jumpTo(controller.offset - 120);
    await tester.pump();
    expect(policy.shouldFollowStream, isTrue);

    follow.followLatest();
    await tester.pump();
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
    );
  });

  testWidgets('a reply that grows a frame late stays on screen',
      (tester) async {
    final policy = ChatStreamScrollPolicy();
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final follow = ChatStreamFollow(
      policy: policy,
      controller: controller,
      isGenerating: () => true,
    );
    final key = GlobalKey<_StageState>();

    await tester
        .pumpWidget(_Stage(key: key, follow: follow, controller: controller));
    await tester.pump();

    const tail = 'END-OF-REPLY';
    key.currentState!.grow(
      '${List.filled(30, 'A sentence of the live reply.').join(' ')} $tail',
    );
    await tester.pump();
    await tester.pump();
    await tester.pump();
    await tester.pump();

    expect(find.textContaining(tail), findsOneWidget);
    expect(policy.shouldFollowStream, isTrue);
    expect(
      controller.offset,
      closeTo(controller.position.maxScrollExtent, 1),
    );
    final viewport = tester.getRect(find.byType(ListView));
    final reply = tester.getRect(find.textContaining(tail));
    // The end of the bubble is inside the viewport. If follow missed the
    // late growth, this rect continues past the bottom edge.
    expect(reply.bottom, lessThanOrEqualTo(viewport.bottom + 1));
    expect(reply.top, lessThan(viewport.bottom));
  });
}

class _Stage extends StatefulWidget {
  const _Stage({super.key, required this.follow, required this.controller});

  final ChatStreamFollow follow;
  final ScrollController controller;

  @override
  State<_Stage> createState() => _StageState();
}

class _StageState extends State<_Stage> {
  String text = 'Hi';

  void grow(String value) => setState(() => text = value);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            height: 420,
            width: 320,
            child: NotificationListener<Notification>(
              onNotification: widget.follow.handle,
              child: ListView(
                controller: widget.controller,
                children: [
                  const SizedBox(height: 360, child: Text('older')),
                  _LateReply(text: text),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LateReply extends StatefulWidget {
  const _LateReply({required this.text});

  final String text;

  @override
  State<_LateReply> createState() => _LateReplyState();
}

class _LateReplyState extends State<_LateReply> {
  String _shown = '';

  @override
  void initState() {
    super.initState();
    _shown = widget.text;
  }

  @override
  void didUpdateWidget(_LateReply oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text == oldWidget.text) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() => _shown = widget.text);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Text(_shown, style: const TextStyle(fontSize: 18, height: 1.4));
  }
}
