import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_application_1/controllers/auth_controller.dart';
import 'package:flutter_application_1/l10n/app_locale.dart';
import 'package:flutter_application_1/screens/media_library_screen.dart';
import 'package:flutter_application_1/services/api_client.dart';
import 'package:flutter_application_1/services/api_service.dart';
import 'package:flutter_application_1/services/auth_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

ApiService _mediaApi({
  required String token,
  required List<Map<String, dynamic>> results,
  List<String>? capturedAuthHeaders,
}) {
  return ApiService(
    apiClient: ApiClient(
      client: MockClient((request) async {
        if (capturedAuthHeaders != null) {
          capturedAuthHeaders.add(request.headers['Authorization'] ?? '');
        }
        if (request.url.path.contains('media')) {
          return http.Response(
            jsonEncode({'results': results}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{"detail":"not mocked"}', 404);
      }),
    ),
  );
}

Map<String, dynamic> _videoJson({
  required int id,
  required String vimeoId,
  required String title,
  String accessTier = 'premium',
  String publishedAt = '2026-08-12T22:34:00Z',
}) {
  return {
    'id': id,
    'vimeo_id': vimeoId,
    'privacy_hash': 'abc123',
    'title': title,
    'description': 'Walk through the Word',
    'published_at': publishedAt,
    'duration_seconds': 600,
    'duration_label': '10:00',
    'thumbnail_url': '',
    'access_tier': accessTier,
    'is_published': true,
  };
}

void main() {
  test('media grid tiles keep most of their height for the 16:9 video', () {
    const viewportWidth = 1100.0;
    const crossAxisCount = 3;
    const horizontalPadding = 64.0;
    const spacing = 20.0;
    final ratio = mediaGridChildAspectRatio(
      viewportWidth: viewportWidth,
      crossAxisCount: crossAxisCount,
      horizontalPadding: horizontalPadding,
    );
    expect(ratio, greaterThan(1.15));
    expect(ratio, lessThan(1.55));

    final tileWidth =
        (viewportWidth - horizontalPadding - spacing * (crossAxisCount - 1)) /
        crossAxisCount;
    final tileHeight = tileWidth / ratio;
    final videoHeight = tileWidth * 9 / 16;
    expect(videoHeight / tileHeight, greaterThan(0.68));
  });

  test('narrow two-column tiles still leave only a thin caption strip', () {
    final ratio = mediaGridChildAspectRatio(
      viewportWidth: 800,
      crossAxisCount: 2,
      horizontalPadding: 64,
    );
    expect(ratio, greaterThan(1.1));
    expect(ratio, greaterThan(0.82));
  });

  testWidgets('premium media grid paints compact tiles without overflow', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final auth = AuthController();
    auth.token = 'test-token';
    auth.user = const AuthUser(
      id: '1',
      email: 'premium@test.com',
      name: 'Premium',
      isPremium: true,
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider(create: (_) => LocaleController()),
        ],
        child: MaterialApp(
          home: MediaLibraryScreen(
            apiService: _mediaApi(
              token: 'test-token',
              results: [
                _videoJson(
                  id: 1,
                  vimeoId: '1217796650',
                  title: 'Copy of January 4',
                ),
                _videoJson(
                  id: 2,
                  vimeoId: '898217873',
                  title: 'January 4',
                ),
                _videoJson(
                  id: 3,
                  vimeoId: '494579763',
                  title: 'December 31',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(tester.takeException(), isNull);
    expect(find.text('The NORDINS'), findsOneWidget);
    expect(find.text("Walk through the Word from The Nordin's"), findsOneWidget);
    expect(find.text("Nordin's"), findsNothing);
    expect(find.textContaining('This library hosts Daily Devotionals'), findsNothing);
    expect(find.text('Unlock with Premium'), findsNothing);
    expect(find.text('Copy of January 4'), findsOneWidget);
    expect(find.text('January 4'), findsOneWidget);
    expect(find.text('Welcome to Media'), findsNothing);
    expect(find.text('Morning Devotional — Faith Over Fear'), findsNothing);
    expect(find.text('Video'), findsNothing);
    expect(find.text('Premium'), findsWidgets);
  });

  testWidgets('media catalog sends the session token to GET /api/media/', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final auth = AuthController(restoreSession: false);
    auth.token = 'subscriber-token';
    auth.sessionReady = true;
    auth.user = const AuthUser(
      id: '9',
      email: 'sub@test.com',
      name: 'Subscriber',
      isPremium: true,
      subscriptionStatus: 'active',
    );
    final capturedAuth = <String>[];

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider(create: (_) => LocaleController()),
        ],
        child: MaterialApp(
          home: MediaLibraryScreen(
            apiService: _mediaApi(
              token: 'subscriber-token',
              capturedAuthHeaders: capturedAuth,
              results: [
                _videoJson(
                  id: 12,
                  vimeoId: '1217796650',
                  title: 'Copy of January 4',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(capturedAuth, isNotEmpty);
    expect(capturedAuth.first, 'Token subscriber-token');
    expect(find.text('Copy of January 4'), findsOneWidget);
    expect(find.text('Welcome to Media'), findsNothing);
  });

  testWidgets('month filter keeps that month from every year', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final auth = AuthController(restoreSession: false);
    auth.token = 'subscriber-token';
    auth.sessionReady = true;
    auth.user = const AuthUser(
      id: '9',
      email: 'sub@test.com',
      name: 'Subscriber',
      isPremium: true,
      subscriptionStatus: 'active',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider(create: (_) => LocaleController()),
        ],
        child: MaterialApp(
          home: MediaLibraryScreen(
            apiService: _mediaApi(
              token: 'subscriber-token',
              results: [
                _videoJson(
                  id: 1,
                  vimeoId: 'feb-2024',
                  title: 'February 2024',
                  publishedAt: '2024-02-10T15:00:00Z',
                ),
                _videoJson(
                  id: 2,
                  vimeoId: 'feb-2025',
                  title: 'February 2025',
                  publishedAt: '2025-02-03T15:00:00Z',
                ),
                _videoJson(
                  id: 3,
                  vimeoId: 'mar-2025',
                  title: 'March 2025',
                  publishedAt: '2025-03-12T15:00:00Z',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('February 2024'), findsOneWidget);
    expect(find.text('February 2025'), findsOneWidget);
    expect(find.text('March 2025'), findsOneWidget);

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    expect(find.text('Year'), findsOneWidget);
    expect(find.text('Month'), findsOneWidget);
    await tester.tap(find.text('Any month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('February').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('February 2024'), findsOneWidget);
    expect(find.text('February 2025'), findsOneWidget);
    expect(find.text('March 2025'), findsNothing);
    expect(find.text('2 shown'), findsOneWidget);

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any year'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('February 2025'), findsOneWidget);
    expect(find.text('February 2024'), findsNothing);
    expect(find.text('March 2025'), findsNothing);
    expect(find.text('1 shown'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.widgetWithText(InputChip, 'February'),
        matching: find.byIcon(Icons.close),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('February 2025'), findsOneWidget);
    expect(find.text('March 2025'), findsOneWidget);
    expect(find.text('February 2024'), findsNothing);
    expect(find.text('2 shown'), findsOneWidget);

    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();

    expect(find.text('February 2024'), findsOneWidget);
    expect(find.text('February 2025'), findsOneWidget);
    expect(find.text('March 2025'), findsOneWidget);
    expect(find.text('3 shown'), findsOneWidget);
  });

  testWidgets('month filter uses the title date when recording is the month before', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final auth = AuthController(restoreSession: false);
    auth.token = 'subscriber-token';
    auth.sessionReady = true;
    auth.user = const AuthUser(
      id: '9',
      email: 'sub@test.com',
      name: 'Subscriber',
      isPremium: true,
      subscriptionStatus: 'active',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider(create: (_) => LocaleController()),
        ],
        child: MaterialApp(
          home: MediaLibraryScreen(
            apiService: _mediaApi(
              token: 'subscriber-token',
              results: [
                _videoJson(
                  id: 1,
                  vimeoId: 'jan-4',
                  title: 'January 4',
                  publishedAt: '2025-12-27T18:00:00Z',
                ),
                _videoJson(
                  id: 2,
                  vimeoId: 'dec-20',
                  title: 'December 20',
                  publishedAt: '2025-12-20T18:00:00Z',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('January').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('January 4'), findsOneWidget);
    expect(find.text('December 20'), findsNothing);
    expect(find.text('1 shown'), findsOneWidget);

    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any month'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('December').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('December 20'), findsOneWidget);
    expect(find.text('January 4'), findsNothing);

    await tester.tap(find.text('Clear filters'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Filters'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any year'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('January 4'), findsOneWidget);
    expect(find.text('December 20'), findsNothing);
    expect(find.text('1 shown'), findsOneWidget);
  });

  testWidgets('newest and oldest follow the day in the title', (tester) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    GoogleFonts.config.allowRuntimeFetching = false;
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1100, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final auth = AuthController(restoreSession: false);
    auth.token = 'subscriber-token';
    auth.sessionReady = true;
    auth.user = const AuthUser(
      id: '9',
      email: 'sub@test.com',
      name: 'Subscriber',
      isPremium: true,
      subscriptionStatus: 'active',
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthController>.value(value: auth),
          ChangeNotifierProvider(create: (_) => LocaleController()),
        ],
        child: MaterialApp(
          home: MediaLibraryScreen(
            apiService: _mediaApi(
              token: 'subscriber-token',
              results: [
                _videoJson(
                  id: 1,
                  vimeoId: 'jan-1',
                  title: 'January 1',
                  publishedAt: '2026-03-01T18:00:00Z',
                ),
                _videoJson(
                  id: 2,
                  vimeoId: 'jan-2',
                  title: 'January 2',
                  publishedAt: '2025-12-20T18:00:00Z',
                ),
                _videoJson(
                  id: 3,
                  vimeoId: 'jan-10',
                  title: 'January 10',
                  publishedAt: '2026-01-05T18:00:00Z',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expectReadingOrder(tester, ['January 10', 'January 2', 'January 1']);

    await tester.tap(find.text('Newest first'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Oldest first').last);
    await tester.pumpAndSettle();

    expectReadingOrder(tester, ['January 1', 'January 2', 'January 10']);

    await tester.tap(find.text('Oldest first'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Title A–Z').last);
    await tester.pumpAndSettle();

    expectReadingOrder(tester, ['January 1', 'January 10', 'January 2']);
  });
}

void expectReadingOrder(WidgetTester tester, List<String> titles) {
  for (var i = 0; i < titles.length - 1; i++) {
    final before = tester.getRect(find.text(titles[i]));
    final after = tester.getRect(find.text(titles[i + 1]));
    final earlierRow = before.bottom <= after.top + 1;
    final sameRow = (before.center.dy - after.center.dy).abs() < 40;
    expect(
      earlierRow || (sameRow && before.left < after.left),
      isTrue,
      reason: '${titles[i]} should precede ${titles[i + 1]}',
    );
  }
}
