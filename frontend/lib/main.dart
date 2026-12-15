import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_application_1/billing_return_url.dart';
import 'package:flutter_application_1/chat_history_merge.dart';
import 'package:flutter_application_1/chat_input_limits.dart';
import 'package:flutter_application_1/chat_sanitize.dart';
import 'package:flutter_application_1/chat_session_store.dart';
import 'package:flutter_application_1/chat_stream.dart';
import 'package:flutter_application_1/chat_stream_scroll.dart';
import 'package:flutter_application_1/sermon_sources.dart';
import 'package:flutter_application_1/site_banner.dart';
import 'package:flutter_application_1/controllers/auth_controller.dart';
import 'package:flutter_application_1/l10n/app_locale.dart';
import 'package:flutter_application_1/l10n/app_strings.dart';
import 'package:flutter_application_1/screens/checkout_screen.dart';
import 'package:flutter_application_1/screens/email_verification_screen.dart';
import 'package:flutter_application_1/screens/landing_screen.dart';
import 'package:flutter_application_1/screens/login_screen.dart';
import 'package:flutter_application_1/screens/media_library_screen.dart';
import 'package:flutter_application_1/screens/paywall_screen.dart';
import 'package:flutter_application_1/screens/prayer_inbox_screen.dart';
import 'package:flutter_application_1/screens/response_reports_inbox_screen.dart';
import 'package:flutter_application_1/widgets/church_events_nav_overlay.dart';
import 'package:flutter_application_1/widgets/ingested_documents_panel.dart';
import 'package:flutter_application_1/models/ingested_document.dart';
import 'package:flutter_application_1/services/api_service.dart';
import 'package:flutter_application_1/services/auth_service.dart';
import 'package:flutter_application_1/widgets/account_profile_chip.dart';
import 'package:flutter_application_1/widgets/app_bar_identity_cluster.dart';
import 'package:flutter_application_1/widgets/chat_nav_actions.dart';
import 'package:flutter_application_1/widgets/chat_response_action_button.dart';
import 'package:flutter_application_1/widgets/sermon_source_link.dart';
import 'package:flutter_application_1/widgets/new_tab.dart';
import 'package:flutter_application_1/widgets/sermon_library_slide_panel.dart';
import 'package:flutter_application_1/widgets/site_status_banner.dart';
import 'package:flutter_application_1/widgets/response_sources_dropdown.dart';
import 'package:flutter_application_1/widgets/user_account_badge.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:flutter_application_1/widgets/vimeo_player_src.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

// ─── Constants ───────────────────────────────────────────────────────────────
const _navy = Color(0xFF1B264F);
const _gold = Color(0xFFD4AF37);
const _pink = Color(0xFFa1375a);
const _surface = Color(0xFFF4F4F9);
/// Matches [_buildInputArea] bottom padding and desktop sermon sidebar `margin.bottom`.
const _layoutBottomInsetDesktop = 30.0;
const _layoutBottomInsetMobile = 15.0;
/// Min height from [_buildInputArea] top padding through the send row (excludes bottom inset).
const _chatInputBarBlockHeight = 74.0;
const _prayerFabClearanceBelowWide = 1900.0;
/// Phone/tablet sermon-library drawer. Wide enough for Nordins Website / Chat / Media /
/// Events on one row without feeling oversized.
const _compactSidebarWidth = 310.0;

/// Prevents Material 3 stretch / glow from painting grey at the viewport edge on web.
class _NoOverscrollScrollBehavior extends MaterialScrollBehavior {
  const _NoOverscrollScrollBehavior();

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}

enum _SidebarPanel { sermonLibrary, previousChats }

InputDecoration _authInputDecoration(String label) => InputDecoration(
      labelText: label,
      labelStyle: GoogleFonts.figtree(color: _navy),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: Colors.grey.shade300),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: _gold, width: 2),
      ),
    );

// ─── App Root ─────────────────────────────────────────────────────────────────
void main() => runApp(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => AuthController()),
          ChangeNotifierProvider(create: (_) => LocaleController()..load()),
        ],
        child: const SermonBrainApp(),
      ),
    );

class SermonBrainApp extends StatelessWidget {
  const SermonBrainApp({super.key, this.loadSiteBanner});

  /// When null, the banner is loaded from `GET /api/site-banner/`.
  final Future<SiteBannerNotice> Function()? loadSiteBanner;

  @override
  Widget build(BuildContext context) {
    final locale = context.watch<LocaleController>();
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: Locale(locale.languageCode),
      scrollBehavior: const _NoOverscrollScrollBehavior(),
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: _navy,
          primary: _navy,
          secondary: _gold,
          surface: Colors.white,
        ),
        scaffoldBackgroundColor: Colors.white,
        textTheme: GoogleFonts.figtreeTextTheme(),
      ),
      navigatorObservers: [AppPageNavigation.observer],
      builder: (context, child) {
        return SiteBannerFrame(
          load: loadSiteBanner ?? () => ApiService().getSiteBanner(),
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const AppAccessGate(),
    );
  }
}

/// Root router: splash → landing / verify email / paywall / chat.
class AppAccessGate extends StatefulWidget {
  const AppAccessGate({super.key});

  @override
  State<AppAccessGate> createState() => _AppAccessGateState();
}

class _AppAccessGateState extends State<AppAccessGate> {
  final _api = ApiService();
  BillingPeriod _billingPeriod = BillingPeriod.monthly;
  bool _launchCheckout = false;
  bool _billingReturnScheduled = false;
  bool _handlingBillingReturn = false;

  void _scheduleBillingReturn(AuthController auth) {
    if (_billingReturnScheduled || !auth.sessionReady) return;
    _billingReturnScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_handleBillingReturnIfNeeded());
    });
  }

  Future<void> _handleBillingReturnIfNeeded() async {
    if (!kIsWeb || _handlingBillingReturn) return;
    final uri = Uri.base;
    final billing = uri.queryParameters['billing'];
    if (billing != 'success' && billing != 'payment_updated') return;
    final sessionId = uri.queryParameters['session_id'];
    if (sessionId == null || sessionId.isEmpty) return;

    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated) return;

    _handlingBillingReturn = true;
    _api.setAccessToken(auth.token);
    try {
      for (var attempt = 0; attempt < 6; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
        }
        try {
          final status = await _api.getCheckoutSessionStatus(sessionId);
          final userJson = status['user'];
          if (userJson is Map<String, dynamic>) {
            await auth.applyUser(AuthUser.fromJson(userJson));
          } else {
            await auth.refreshMe();
          }
          if (status['status'] == 'complete' ||
              status['payment_method_updated'] == true ||
              auth.hasPremiumAccess ||
              auth.needsEmailVerification ||
              auth.isPremium) {
            break;
          }
        } catch (_) {
          if (attempt == 5) rethrow;
        }
      }
      if (!auth.hasPremiumAccess) {
        await auth.refreshMe();
      }
    } catch (_) {
      await auth.refreshMe();
    }
  }

  void _markCheckoutIntent() {
    _launchCheckout = true;
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    _scheduleBillingReturn(auth);

    if (!auth.sessionReady) {
      return const _SessionSplash();
    }
    if (auth.needsEmailVerification) {
      return const EmailVerificationScreen();
    }
    if (auth.hasPremiumAccess) {
      return const ChatScreen();
    }
    if (auth.isAuthenticated) {
      return PaywallScreen(
        billingPeriod: _billingPeriod,
        autoStartCheckout: _launchCheckout,
        onBillingPeriodChanged: (period) {
          setState(() => _billingPeriod = period);
        },
      );
    }
    return LandingScreen(
      billingPeriod: _billingPeriod,
      onBillingPeriodChanged: (period) {
        setState(() => _billingPeriod = period);
      },
      onStartCheckout: _markCheckoutIntent,
    );
  }
}

class _SessionSplash extends StatelessWidget {
  const _SessionSplash();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Image.asset(
              'assets/images/nordins_main_logo.png',
              height: 88,
              fit: BoxFit.contain,
            ),
            const SizedBox(height: 24),
            const SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(strokeWidth: 2.5, color: _navy),
            ),
            const SizedBox(height: 16),
            Text(
              'Loading…',
              style: GoogleFonts.figtree(color: _gold, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

// ─── Chat Screen ──────────────────────────────────────────────────────────────
class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  // Services & controllers
  final _apiService = ApiService();
  final _tokenStorage = const TokenStorage();
  final _controller = TextEditingController();
  final _scrollController = ScrollController();
  final _streamScroll = ChatStreamScrollPolicy();
  Timer? _replyRevealTimer;
  String _revealTarget = '';
  int _visibleReplyChars = 0;
  ChatSessionRuntime? _revealRuntime;
  String? _revealSessionId;
  late final ChatStreamFollow _streamFollow = ChatStreamFollow(
    policy: _streamScroll,
    controller: _scrollController,
    isGenerating: () => _sessions.current.isGenerating,
    onPinned: () {
      if (!mounted || !_showBackToBottomButton) return;
      setState(() => _showBackToBottomButton = false);
    },
  );
  final _chatFocusNode = FocusNode();
  final _inputAreaKey = GlobalKey();
  final stt.SpeechToText _speechToText = stt.SpeechToText();
  late final ChatSessionStore _sessions =
      ChatSessionStore(initialSessionId: const Uuid().v4());
  bool _authInitialized = false;
  _SidebarPanel _sidebarPanel = _SidebarPanel.sermonLibrary;
  bool _eventsNavPanelOpen = false;
  late final VoidCallback _onPageChange = _closeChurchEventsPanel;
  bool _ingestedDocsOpen = false;
  List<Map<String, dynamic>> _chatHistoryEntries = [];
  final Set<String> _deletedSessionIds = {};
  bool _selectingChats = false;
  final Set<String> _selectedChatIds = {};
  Timer? _liveHistoryTimer;
  bool _liveHistoryPollInFlight = false;
  /// Server still has a reply streaming that this tab is not generating.
  bool _followRemoteStream = false;

  AppStrings get _s => context.read<LocaleController>().strings;
  String get _languageCode => context.read<LocaleController>().languageCode;
  String? _appliedLanguageCode;
  bool _translatingThread = false;
  LocaleController? _localeListener;

  // Visible chat view — always the current session's runtime lists/flags.
  String get sessionId => _sessions.currentSessionId;
  set sessionId(String value) => _sessions.currentSessionId = value;
  List<Map<String, dynamic>> get _messages => _sessions.current.messages;
  List<String> get _librarySermons => _sessions.current.librarySermons;
  set _librarySermons(List<String> value) =>
      _sessions.current.librarySermons = value;
  List<String> get _previousSermons => _sessions.current.previousSermons;
  set _previousSermons(List<String> value) =>
      _sessions.current.previousSermons = value;
  bool get _isLoading => _sessions.current.isLoading;
  bool get _isFirstMessage => _sessions.current.isFirstMessage;
  set _isFirstMessage(bool value) => _sessions.current.isFirstMessage = value;
  bool _isButtonTapped = false;
  bool _showBackToBottomButton = false;
  bool _speechAvailable = false;
  bool _isListening = false;
  String _textBeforeSpeech = '';
  /// True for the rest of the pointer that just pressed Stop, so a rebuilt
  /// send button cannot start a new reply on the same click.
  bool _absorbComposerTap = false;
  /// True while the latest AI bubble is still receiving generated tokens.
  bool get _isStreamingReply => _sessions.current.isStreamingReply;

  bool get _showThinkingLogo => _sessions.current.showThinkingLogo;
  /// Full [_buildInputArea] height including bottom inset; grows with multiline input.
  double _inputAreaHeight = _layoutBottomInsetDesktop + _chatInputBarBlockHeight;

  // Prayer request panel
  bool _prayerPanelExpanded = false;
  bool _prayerSubmitting = false;
  bool _prayerSubmitted = false;
  String? _prayerError;
  bool _submitAnonymously = false;
  final _prayerFormKey = GlobalKey<FormState>();
  final _prayerNameController = TextEditingController();
  final _prayerEmailController = TextEditingController();
  final _prayerPhoneController = TextEditingController();
  final _prayerTextController = TextEditingController();
  bool _prayerPrefilled = false;

  // Animations
  late final AnimationController _pulseController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat(reverse: true);

  late final AnimationController _libraryDrawerController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
  );

  late final Animation<double> _wobbleAnimation =
      Tween<double>(begin: 0.7, end: 1.2).animate(
    CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
  );

  late final Animation<double> _fadeAnimation =
      Tween<double>(begin: 0.2, end: 1.0).animate(
    CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
  );
  
  String _boldBibleReferences(String text) {
  // Matches: BookName Chapter:Verse or Chapter:Verse-Verse
  // Handles multi-word books (e.g., "1 Kings", "Song of Solomon")
  // Handles ranges (e.g., 3:1-14) and optional translation tags (e.g., (NKJV))
final bibleRefRegex = RegExp(
    r'((?:1|2|3)\s)?'                // optional numeric prefix like "1 ", "2 "
    r'[A-Z][a-z]+'                   // book name first word (capitalized)
    r'(?:\s[A-Z][a-z]+)*'            // optional additional capitalized words
    r'\s\d+'                         // chapter number
    r'(?:-\d+)?'                     // optional chapter range (e.g., 2-4)
    r'(?::\d+(?:-(?:\d+:\d+|\d+))?)?' // optional :verse, :verse-endverse, or :verse-chapter:verse
    r'(?:\s\([A-Z]+\))?',            // optional translation (e.g., (NKJV))
    caseSensitive: true,
  );

  return text.replaceAllMapped(bibleRefRegex, (match) {
    final ref = match.group(0)!;
    if (text.substring(
      match.start > 2 ? match.start - 2 : 0,
      match.start
    ).endsWith('**')) return ref;
    return '**$ref**';
  });
}

  // ─── Lifecycle ──────────────────────────────────────────────────────────────
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    AppPageNavigation.addListener(_onPageChange);
    ChatNavActions.openEvents = _openChurchEvents;
    _controller.addListener(_enforceChatInputLimit);
    _scrollController.addListener(() {
      final isFarFromBottom =
          _scrollController.offset < _scrollController.position.maxScrollExtent - 500;
      if (isFarFromBottom != _showBackToBottomButton) {
        setState(() => _showBackToBottomButton = isFarFromBottom);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncAuthState();
      unawaited(_apiService.warmupChat());
      await _handleBillingReturn();
      if (!mounted) return;
      _syncLiveHistoryPolling();
      _localeListener = context.read<LocaleController>();
      _appliedLanguageCode = _localeListener!.languageCode;
      _localeListener!.addListener(_onLocaleChanged);
    });
  }

  void _enforceChatInputLimit() {
    final text = _controller.text;
    final clamped = clampChatInput(text);
    if (clamped == text) return;
    final offset = _controller.selection.baseOffset.clamp(0, clamped.length);
    _controller.value = TextEditingValue(
      text: clamped,
      selection: TextSelection.collapsed(offset: offset),
    );
  }

  void _onLocaleChanged() {
    if (!mounted || _localeListener == null) return;
    final next = _localeListener!.languageCode;
    if (next == _appliedLanguageCode) return;
    _appliedLanguageCode = next;
    _retranslateThreadForLanguage(next);
  }

  String _messageDisplayText(Map<String, dynamic> msg) {
    final key = msg['localKey'] as String?;
    if (key == 'responseCancelled') return _s.responseCancelled;
    if (key == 'serverError') return _s.serverError;
    final text = (msg['text'] as String?) ?? '';
    if (msg['role'] == 'ai') {
      return sanitizeVisibleChatText(text, language: _languageCode);
    }
    return text;
  }

  Future<void> _retranslateThreadForLanguage(String language) async {
    if (_translatingThread || !mounted) return;

    // Local system bubbles update immediately via localKey + setState.
    var touchedLocal = false;
    for (final msg in _messages) {
      if (msg['role'] == 'ai' && msg['localKey'] is String) {
        touchedLocal = true;
        break;
      }
    }
    if (touchedLocal) setState(() {});

    final aiIndexes = <int>[];
    final texts = <String>[];
    for (var i = 0; i < _messages.length; i++) {
      final msg = _messages[i];
      if (msg['role'] != 'ai') continue;
      if (msg['localKey'] is String) continue;
      final text = (msg['text'] as String?)?.trim() ?? '';
      if (text.isEmpty) continue;
      aiIndexes.add(i);
      texts.add(text);
    }
    if (texts.isEmpty) return;

    setState(() => _translatingThread = true);
    try {
      final translated = await _apiService.translateTexts(
        texts: texts,
        language: language,
      );
      if (!mounted || language != _languageCode) return;
      setState(() {
        for (var i = 0; i < aiIndexes.length; i++) {
          if (i >= translated.length) break;
          final next = sanitizeVisibleChatText(
            translated[i].trim(),
            language: language,
          );
          if (next.isEmpty) continue;
          _messages[aiIndexes[i]] = {
            ..._messages[aiIndexes[i]],
            'text': _boldBibleReferences(next),
          };
        }
      });
      await _persistChatHistory();
    } catch (e) {
      debugPrint('Thread retranslate failed: $e');
    } finally {
      if (mounted) setState(() => _translatingThread = false);
    }
  }

  /// Every saved chat stays in the sidebar. The server matches this cap.
  static const _guestHistoryId = 'guest';
  static const _premiumHistoryCap = 1000;
  static const _freeHistoryCap = 1000;

  String get _historyStorageId {
    final auth = context.read<AuthController>();
    return auth.user?.id ?? _guestHistoryId;
  }

  bool get _isPremiumUser {
    final auth = context.read<AuthController>();
    return auth.hasPremiumAccess;
  }

  int get _maxHistoryEntries =>
      _isPremiumUser ? _premiumHistoryCap : _freeHistoryCap;

  Future<void> _handleBillingReturn() async {
    if (!kIsWeb) return;
    final uri = Uri.base;
    final billing = uri.queryParameters['billing'];
    final sessionId = uri.queryParameters['session_id'];
    if ((billing != 'success' && billing != 'payment_updated') ||
        sessionId == null ||
        sessionId.isEmpty) {
      return;
    }

    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated) return;
    _apiService.setAccessToken(auth.token);
    try {
      Map<String, dynamic>? status;
      for (var attempt = 0; attempt < 6; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
        }
        try {
          status = await _apiService.getCheckoutSessionStatus(sessionId);
          final userJson = status['user'];
          if (userJson is Map<String, dynamic>) {
            await auth.applyUser(AuthUser.fromJson(userJson));
          } else {
            await auth.refreshMe();
          }
          if (status['status'] == 'complete' ||
              status['payment_method_updated'] == true ||
              auth.hasPremiumAccess ||
              auth.needsEmailVerification ||
              auth.isPremium) {
            break;
          }
        } catch (_) {
          if (attempt == 5) rethrow;
        }
      }
      if (!mounted) return;
      // Trim/expand history cap after premium unlock.
      await _reloadChatHistory();
      if (!mounted) return;
      if (billing == 'payment_updated' &&
          (status?['status'] == 'complete' ||
              status?['payment_method_updated'] == true)) {
        clearBillingReturnQuery();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Your payment method was updated.'),
          ),
        );
        return;
      }
      final complete = status?['status'] == 'complete' ||
          auth.hasPremiumAccess ||
          auth.needsEmailVerification ||
          auth.isPremium;
      if (complete) {
        // Land on chat (or the email-verification gate) with no thank-you dialog.
        // Clear the Stripe return params so a refresh does not replay this path.
        clearBillingReturnQuery();
      }
    } catch (_) {
      await auth.refreshMe();
    }
  }

  /// Initializes speech only when the mic button is used. Never shows error UI.
  Future<bool> _ensureSpeechReady() async {
    if (_speechAvailable) return true;

    final available = await _speechToText.initialize(
      debugLogging: kDebugMode,
      onStatus: (status) {
        if (!mounted) return;
        final listening = status == stt.SpeechToText.listeningStatus;
        if (_isListening != listening) {
          setState(() => _isListening = listening);
        }
      },
      onError: (_) {
        if (!mounted) return;
        setState(() => _isListening = false);
      },
    );
    if (!mounted) return false;
    setState(() => _speechAvailable = available);
    return available;
  }

  Future<void> _toggleVoiceInput() async {
    if (_isLoading) return;

    if (_isListening) {
      await _speechToText.stop();
      if (mounted) setState(() => _isListening = false);
      return;
    }

    // Mic permission / speech init is requested only after the user taps the button.
    if (!await _ensureSpeechReady()) return;

    _textBeforeSpeech = _controller.text.trimRight();
    if (_textBeforeSpeech.isNotEmpty) {
      _textBeforeSpeech = '$_textBeforeSpeech ';
    }

    setState(() => _isListening = true);
    try {
      await _speechToText.listen(
        localeId: context.read<LocaleController>().language.speechLocaleId,
        onResult: (result) {
          if (!mounted) return;
          final spoken = result.recognizedWords.trim();
          final next = clampChatInput('$_textBeforeSpeech$spoken');
          _controller.value = TextEditingValue(
            text: next,
            selection: TextSelection.collapsed(offset: next.length),
          );
          setState(() {});
        },
        listenOptions: stt.SpeechListenOptions(
          partialResults: true,
          cancelOnError: true,
          listenMode: stt.ListenMode.dictation,
          pauseFor: const Duration(seconds: 3),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _isListening = false);
      return;
    }

    if (!mounted) return;
    if (!_speechToText.isListening) {
      setState(() => _isListening = false);
    }
  }

  Future<void> _syncAuthState() async {
    final auth = context.read<AuthController>();
    _apiService.setAccessToken(auth.token);

    final storageId = auth.user?.id ?? _guestHistoryId;
    final savedSession = await _tokenStorage.loadChatSessionId(storageId);
    var history = await _tokenStorage.loadChatHistory(storageId);
    _deletedSessionIds
      ..clear()
      ..addAll(await _tokenStorage.loadDeletedChatSessionIds(storageId));

    // Signed-in users: merge local cache with durable server backup so history
    // survives rebuilds, deploys, and device switches.
    if (auth.isAuthenticated) {
      try {
        final remote = await _apiService.getChatHistory();
        history = await _mergeRemoteChatHistory(history, remote, storageId);
        final active = preferActiveSessionId(
          savedSession,
          remote['active_session_id']?.toString(),
        );
        if (active.isNotEmpty && !_deletedSessionIds.contains(active)) {
          await _tokenStorage.saveChatSessionId(storageId, active);
        }
      } catch (e) {
        debugPrint('Chat history server sync failed: $e');
      }
    }

    final maxEntries = auth.hasPremiumAccess ? _premiumHistoryCap : _freeHistoryCap;
    history = omitDeletedHistoryEntries(history, _deletedSessionIds)
        .take(maxEntries)
        .toList();
    await _tokenStorage.saveChatHistory(storageId, history);
    await _tokenStorage.saveDeletedChatSessionIds(storageId, _deletedSessionIds);
    if (auth.isAuthenticated) {
      unawaited(_pushChatHistoryToServer(history, storageId: storageId));
    }

    if (mounted) {
      setState(() {
        _chatHistoryEntries = history;
        _pruneChatSelection();
        if (savedSession != null && !_deletedSessionIds.contains(savedSession)) {
          sessionId = savedSession;
        }
        final preferred = preferActiveSessionId(
          _deletedSessionIds.contains(savedSession) ? null : savedSession,
          null,
        );
        if (preferred.isNotEmpty) sessionId = preferred;
      });
      await _restoreMessagesForCurrentSession(storageId);
    }

    _followRemoteStream = auth.isAuthenticated &&
        historyNeedsLivePolling(
          history,
          isLocallyGenerating: _sessions.isGenerating,
        );
    if (mounted) setState(() => _authInitialized = true);
  }

  void _stopLiveHistoryPolling() {
    _liveHistoryTimer?.cancel();
    _liveHistoryTimer = null;
  }

  /// Start the 400ms poll only while another client is still streaming.
  void _syncLiveHistoryPolling() {
    if (!mounted || !_followRemoteStream) {
      _stopLiveHistoryPolling();
      return;
    }
    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated) {
      _followRemoteStream = false;
      _stopLiveHistoryPolling();
      return;
    }
    if (_liveHistoryTimer != null) return;
    _liveHistoryTimer = Timer.periodic(const Duration(milliseconds: 400), (_) {
      unawaited(_pollLiveChatHistory());
    });
  }

  /// One server read. Used when the Chats tab opens and when the window
  /// regains focus. Starts the fast poll only if that read is still streaming.
  Future<void> _refreshRemoteChatHistory() async {
    if (!mounted) return;
    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated) {
      await _reloadChatHistory();
      return;
    }
    await _pollLiveChatHistory();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !_authInitialized) return;
    unawaited(_refreshRemoteChatHistory());
  }

  Future<void> _pollLiveChatHistory() async {
    if (!mounted || _liveHistoryPollInFlight) return;
    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated) {
      _followRemoteStream = false;
      _stopLiveHistoryPolling();
      return;
    }
    _liveHistoryPollInFlight = true;
    try {
      _apiService.setAccessToken(auth.token);
      final remote = await _apiService.getChatHistory();
      if (!mounted) return;
      final remoteEntries = _historyEntriesFromPayload(remote);
      final remoteDeleted = _deletedIdsFromPayload(remote);
      _followRemoteStream = historyNeedsLivePolling(
        remoteEntries,
        isLocallyGenerating: _sessions.isGenerating,
      );
      if (remoteEntries.isEmpty && remoteDeleted.isEmpty) return;
      final storageId = _historyStorageId;
      final merged = await _mergeRemoteChatHistory(
        _chatHistoryEntries,
        remote,
        storageId,
      );
      if (!mounted) return;
      final localGenerating = _sessions.current.activeClient != null;
      Map<String, dynamic>? currentRemote;
      for (final entry in merged) {
        if (entry['sessionId'] == sessionId) {
          currentRemote = entry;
          break;
        }
      }
      final runtime = _sessions.ensure(sessionId);
      final shouldApply = currentRemote != null &&
          remoteHistoryEntryIsAhead(
            localMessages: runtime.messages,
            remoteEntry: currentRemote,
            localGenerating: localGenerating,
          );
      final changed =
          chatHistorySnapshotKey(merged) != chatHistorySnapshotKey(_chatHistoryEntries);
      if (!mounted || (!changed && !shouldApply)) return;
      setState(() {
        _chatHistoryEntries = merged;
        _pruneChatSelection();
        if (shouldApply && currentRemote != null) {
          runtime.loadFromHistoryEntry(currentRemote);
        }
      });
      if (shouldApply) {
        _scrollToBottom(followStream: true);
      }
      if (changed) {
        await _tokenStorage.saveChatHistory(
          _historyStorageId,
          omitDeletedHistoryEntries(merged, _deletedSessionIds),
        );
      }
    } catch (e) {
      debugPrint('Live chat history poll failed: $e');
    } finally {
      _liveHistoryPollInFlight = false;
      if (mounted) _syncLiveHistoryPolling();
    }
  }

  List<Map<String, dynamic>> _historyEntriesFromPayload(
    Map<String, dynamic> payload,
  ) {
    return (payload['entries'] as List<dynamic>? ?? const [])
        .whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
  }

  List<String> _deletedIdsFromPayload(Map<String, dynamic> payload) {
    final raw = payload['deleted_session_ids'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item.trim(),
    ];
  }

  Future<void> _adoptPersistedDeletions([String? storageId]) async {
    if (!mounted && storageId == null) return;
    final id = storageId ?? _historyStorageId;
    final stored = await _tokenStorage.loadDeletedChatSessionIds(id);
    _deletedSessionIds.addAll(stored);
  }

  Future<List<Map<String, dynamic>>> _mergeRemoteChatHistory(
    List<Map<String, dynamic>> local,
    Map<String, dynamic> remote,
    String storageId,
  ) async {
    await _adoptPersistedDeletions(storageId);
    final reconciled = reconcileDeletedSessionIds(
      localDeleted: _deletedSessionIds,
      remoteEntries: _historyEntriesFromPayload(remote),
      remoteDeleted: _deletedIdsFromPayload(remote),
    );
    _deletedSessionIds
      ..clear()
      ..addAll(reconciled);
    await _tokenStorage.saveDeletedChatSessionIds(storageId, _deletedSessionIds);
    return omitDeletedHistoryEntries(
      mergeChatHistoryEntries(
        local,
        _historyEntriesFromPayload(remote),
        deletedSessionIds: _deletedSessionIds,
      ),
      _deletedSessionIds,
    );
  }

  void _pruneChatSelection() {
    final visible = {
      for (final entry in _chatHistoryEntries)
        (entry['sessionId']?.toString() ?? ''),
    }..remove('');
    _selectedChatIds.removeWhere((id) => !visible.contains(id));
    if (_chatHistoryEntries.isEmpty) _selectingChats = false;
  }

  void _clearChatSelectionMemory() {
    _deletedSessionIds.clear();
    _selectedChatIds.clear();
    _selectingChats = false;
  }

  /// Returns whether the signed-in server copy accepted the save.
  /// Guest history is local only, so that path reports success.
  Future<bool> _pushChatHistoryToServer(
    List<Map<String, dynamic>> entries, {
    String? storageId,
  }) async {
    if (!mounted) return false;
    final auth = context.read<AuthController>();
    final id = storageId ?? _historyStorageId;
    await _adoptPersistedDeletions(id);
    if (!auth.isAuthenticated) return true;
    try {
      _apiService.setAccessToken(auth.token);
      final safe = omitDeletedHistoryEntries(entries, _deletedSessionIds);
      final active = _deletedSessionIds.contains(sessionId) ? '' : sessionId;
      final remote = await _apiService.putChatHistory(
        entries: safe,
        activeSessionId: active,
        schemaVersion: TokenStorage.chatHistorySchemaVersion,
        deletedSessionIds: _deletedSessionIds.toList(),
      );
      final merged = await _mergeRemoteChatHistory(
        _chatHistoryEntries,
        remote,
        id,
      );
      if (mounted &&
          chatHistorySnapshotKey(merged) !=
              chatHistorySnapshotKey(_chatHistoryEntries)) {
        setState(() {
          _chatHistoryEntries = merged;
          _pruneChatSelection();
        });
      }
      return true;
    } catch (e) {
      debugPrint('Chat history server save failed: $e');
      return false;
    }
  }

  Future<void> _restoreMessagesForCurrentSession(String userId) async {
    for (final entry in _chatHistoryEntries) {
      if (entry['sessionId'] == sessionId) {
        if (!mounted) return;
        setState(() {
          final runtime = _sessions.switchTo(sessionId, historyEntry: entry);
          // Force hydrate on cold restore even if an empty runtime shell existed.
          if (runtime.messages.isEmpty) {
            runtime.loadFromHistoryEntry(entry);
          }
        });
        return;
      }
    }
    // No matching thread for this session — start clean so another chat's
    // bubbles cannot bleed into this one after sign-in / sign-out.
    if (!mounted) return;
    setState(() {
      _sessions.current.clearContent();
    });
  }

  Future<void> _persistSessionId() async {
    await _tokenStorage.saveChatSessionId(_historyStorageId, sessionId);
  }

  Map<String, dynamic> _currentChatSnapshot([ChatSessionRuntime? runtime]) {
    final session = runtime ?? _sessions.current;
    return session.toHistorySnapshot(
      title: _chatHistoryTitleFor(session),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
  }

  String _chatHistoryTitleFor(ChatSessionRuntime session) {
    for (final msg in session.messages) {
      if (msg['role'] == 'user') {
        final text = (msg['text'] as String? ?? '').trim();
        if (text.isNotEmpty) {
          return text.length > 48 ? '${text.substring(0, 48)}…' : text;
        }
      }
    }
    return _s.newConversation;
  }

  String _chatHistoryTitle() => _chatHistoryTitleFor(_sessions.current);

  Future<void> _persistChatHistory([ChatSessionRuntime? runtime]) async {
    if (!mounted) return;
    final storageId = _historyStorageId;
    await _adoptPersistedDeletions(storageId);
    final session = runtime ?? _sessions.current;
    if (session.messages.isEmpty) return;

    final snapshot = _currentChatSnapshot(session);
    final sid = session.sessionId;
    if (_deletedSessionIds.contains(sid)) return;
    final updated = <Map<String, dynamic>>[
      snapshot,
      ...omitDeletedHistoryEntries(
        _chatHistoryEntries.where((e) => e['sessionId'] != sid).toList(),
        _deletedSessionIds,
      ),
    ]..sort((a, b) => (b['updatedAt'] as int? ?? 0).compareTo(a['updatedAt'] as int? ?? 0));

    final trimmed = updated.take(_maxHistoryEntries).toList();
    await _tokenStorage.saveChatHistory(storageId, trimmed);
    if (mounted) {
      setState(() {
        _chatHistoryEntries = _withGeneratingSessionsVisible(trimmed, updated);
        _pruneChatSelection();
      });
    }
    // Always mirror signed-in history to the server so deploys cannot wipe it.
    unawaited(_pushChatHistoryToServer(trimmed, storageId: storageId));
  }

  /// Keep chats that are still generating in the sidebar even if the free
  /// history cap dropped them from persisted storage.
  List<Map<String, dynamic>> _withGeneratingSessionsVisible(
    List<Map<String, dynamic>> trimmed,
    List<Map<String, dynamic>> allCandidates,
  ) {
    final display = List<Map<String, dynamic>>.from(trimmed);
    for (final entry in allCandidates) {
      final entrySid = entry['sessionId'] as String?;
      if (entrySid == null || _deletedSessionIds.contains(entrySid)) continue;
      if (!_sessions.isGenerating(entrySid)) continue;
      if (display.any((e) => e['sessionId'] == entrySid)) continue;
      display.add(entry);
    }
    display.sort((a, b) =>
        (b['updatedAt'] as int? ?? 0).compareTo(a['updatedAt'] as int? ?? 0));
    return display;
  }

  Future<void> _reloadChatHistory() async {
    final storageId = _historyStorageId;
    await _adoptPersistedDeletions(storageId);
    final history = omitDeletedHistoryEntries(
      await _tokenStorage.loadChatHistory(storageId),
      _deletedSessionIds,
    );
    final trimmed = history.take(_maxHistoryEntries).toList();
    if (trimmed.length != history.length) {
      await _tokenStorage.saveChatHistory(storageId, trimmed);
    }
    if (mounted) {
      setState(() {
        _chatHistoryEntries = _withGeneratingSessionsVisible(
          trimmed,
          [
            ...trimmed,
            ..._chatHistoryEntries,
            for (final runtime in [
              if (_sessions.peek(_sessions.currentSessionId) != null)
                _sessions.current,
            ])
              if (runtime.isGenerating) _currentChatSnapshot(runtime),
          ],
        );
        _pruneChatSelection();
      });
    }
  }

  Future<bool> _saveChatHistoryEntries(
    List<Map<String, dynamic>> entries, {
    String? storageId,
  }) async {
    final id = storageId ?? _historyStorageId;
    final trimmed = omitDeletedHistoryEntries(entries, _deletedSessionIds)
        .take(_maxHistoryEntries)
        .toList();
    await _tokenStorage.saveChatHistory(id, trimmed);
    if (mounted) {
      setState(() {
        _chatHistoryEntries = trimmed;
        _pruneChatSelection();
      });
    }
    return _pushChatHistoryToServer(trimmed, storageId: id);
  }

  Future<bool> _removeChatSessions(Set<String> sessionIds) async {
    final ids = sessionIds.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty || !mounted) return false;
    final storageId = _historyStorageId;
    _deletedSessionIds.addAll(ids);
    await _tokenStorage.saveDeletedChatSessionIds(storageId, _deletedSessionIds);
    final updated = [
      for (final entry in _chatHistoryEntries)
        if (!ids.contains(entry['sessionId']?.toString())) entry,
    ];
    final removedActive = ids.contains(sessionId);
    for (final sid in ids) {
      _sessions.disposeSession(sid, cancelledText: _s.responseCancelled);
    }
    _selectedChatIds.removeAll(ids);
    if (removedActive && mounted) {
      setState(() {
        _sessions.startNewChat(const Uuid().v4());
        _showBackToBottomButton = false;
      });
      await _tokenStorage.saveChatSessionId(storageId, sessionId);
    }
    return _saveChatHistoryEntries(updated, storageId: storageId);
  }

  void _showChatDeleteResult({required bool synced, required int count}) {
    if (!mounted) return;
    final message = synced
        ? (count == 1 ? _s.chatDeleted : _s.chatsDeleted)
        : _s.chatDeleteSyncFailed;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _confirmDeleteChatHistoryEntry(Map<String, dynamic> entry) async {
    final sid = entry['sessionId'] as String?;
    if (sid == null) return;

    final title = (entry['title'] as String? ?? 'this conversation').trim();
    final delete = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_s.deleteChatTitle, style: GoogleFonts.figtree(fontWeight: FontWeight.bold, color: _navy)),
        content: Text(
          _s.deleteChatBody(title.length > 60 ? '${title.substring(0, 60)}…' : title),
          style: GoogleFonts.figtree(color: Colors.black87),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(_s.cancel)),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(backgroundColor: _pink),
            child: Text(_s.delete, style: GoogleFonts.figtree(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (delete != true || !mounted) return;
    final synced = await _removeChatSessions({sid});
    _showChatDeleteResult(synced: synced, count: 1);
  }

  void _toggleChatSelected(String sid) {
    if (sid.isEmpty) return;
    setState(() {
      if (!_selectedChatIds.add(sid)) _selectedChatIds.remove(sid);
    });
  }

  Future<void> _confirmDeleteSelectedChats() async {
    final ids = Set<String>.from(_selectedChatIds);
    if (ids.isEmpty || !mounted) return;
    final delete = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          _s.deleteSelectedTitle(ids.length),
          style: GoogleFonts.figtree(fontWeight: FontWeight.bold, color: _navy),
        ),
        content: Text(
          _s.deleteSelectedBody,
          style: GoogleFonts.figtree(color: Colors.black87),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(_s.cancel)),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(backgroundColor: _pink),
            child: Text(_s.delete, style: GoogleFonts.figtree(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    if (delete != true || !mounted) return;
    final synced = await _removeChatSessions(ids);
    if (mounted) {
      setState(() {
        _selectingChats = false;
        _selectedChatIds.clear();
      });
    }
    _showChatDeleteResult(synced: synced, count: ids.length);
  }

  @override
  void dispose() {
    AppPageNavigation.removeListener(_onPageChange);
    WidgetsBinding.instance.removeObserver(this);
    _stopLiveHistoryPolling();
    _localeListener?.removeListener(_onLocaleChanged);
    if (ChatNavActions.openEvents == _openChurchEvents) {
      ChatNavActions.openEvents = null;
    }
    if (_speechToText.isListening) {
      _speechToText.stop();
    }
    _replyRevealTimer?.cancel();
    _sessions.disposeAll(cancelledText: '');
    _pulseController.dispose();
    _libraryDrawerController.dispose();
    _scrollController.dispose();
    _controller.dispose();
    _chatFocusNode.dispose();
    _prayerNameController.dispose();
    _prayerEmailController.dispose();
    _prayerPhoneController.dispose();
    _prayerTextController.dispose();
    super.dispose();
  }

  void _prefillPrayerFormFromAuth() {
    if (_prayerPrefilled) return;
    final auth = context.read<AuthController>();
    if (!auth.isAuthenticated || auth.user == null) return;
    _prayerNameController.text = auth.user!.name;
    _prayerEmailController.text = auth.user!.email;
    _prayerPrefilled = true;
  }

  void _togglePrayerPanel({bool? expanded}) {
    setState(() {
      _prayerPanelExpanded = expanded ?? !_prayerPanelExpanded;
      if (_prayerPanelExpanded) {
        _prayerSubmitted = false;
        _prayerError = null;
        _prefillPrayerFormFromAuth();
      }
    });
  }

  Future<void> _submitPrayerRequest() async {
    if (_prayerSubmitting) return;
    if (!_prayerFormKey.currentState!.validate()) return;

    setState(() {
      _prayerSubmitting = true;
      _prayerError = null;
    });

    try {
      await _apiService.submitPrayerRequest(
        prayerText: _prayerTextController.text.trim(),
        name: _submitAnonymously ? null : _prayerNameController.text.trim(),
        email: _submitAnonymously ? null : _prayerEmailController.text.trim(),
        phone: _prayerPhoneController.text.trim().isEmpty ? null : _prayerPhoneController.text.trim(),
        isAnonymous: _submitAnonymously,
      );
      if (!mounted) return;
      setState(() {
        _prayerSubmitting = false;
        _prayerSubmitted = true;
        _prayerTextController.clear();
        _prayerPhoneController.clear();
        if (!_submitAnonymously) {
          _prayerNameController.clear();
          _prayerEmailController.clear();
          _prayerPrefilled = false;
        }
      });
      Future.delayed(const Duration(seconds: 2), () {
        if (!mounted || !_prayerSubmitted) return;
        setState(() {
          _prayerPanelExpanded = false;
          _prayerSubmitted = false;
          _submitAnonymously = false;
        });
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _prayerSubmitting = false;
        _prayerError = _s.prayerSubmitFailed;
      });
    }
  }

  // ─── Helpers ────────────────────────────────────────────────────────────────
  void _scrollToBottom({bool followStream = false}) {
    if (followStream) {
      _streamFollow.followLatest();
      return;
    }

    _streamScroll.pinToBottom();

    Future<void> scrollSmoothly() async {
      if (!_scrollController.hasClients) return;

      final position = _scrollController.position;
      final distance = position.maxScrollExtent - position.pixels;
      if (distance <= 1) {
        if (mounted) setState(() => _showBackToBottomButton = false);
        return;
      }

      // One continuous ease — chat ListView uses a large cacheExtent so
      // maxScrollExtent is already accurate for typical conversation length.
      await _scrollController.animateTo(
        position.maxScrollExtent,
        duration: Duration(
          milliseconds: (distance / 2.2).clamp(350, 900).round(),
        ),
        curve: Curves.easeInOutCubic,
      );

      if (!_streamScroll.shouldFollowStream) return;

      // Tiny follow-up animate only if late layout grew the extent (no jumpTo).
      if (_scrollController.hasClients) {
        final leftover = _scrollController.position.maxScrollExtent -
            _scrollController.position.pixels;
        if (leftover > 2) {
          await _scrollController.animateTo(
            _scrollController.position.maxScrollExtent,
            duration: Duration(
              milliseconds: (leftover / 2).clamp(100, 250).round(),
            ),
            curve: Curves.easeOut,
          );
        }
      }

      if (mounted) setState(() => _showBackToBottomButton = false);
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(scrollSmoothly());
    });
  }

  Future<void> _launchUrl(String urlString) async {
    final url = Uri.parse(urlString);
    if (await canLaunchUrl(url)) {
      await launchUrl(url, mode: LaunchMode.externalApplication);
    } else {
      debugPrint('Could not launch $urlString');
    }
  }

  Future<void> _launchSermonDoc(String sermonName) async {
    final tab = openNewTab();
    final ref = parseSermonSourceRef(sermonName);
    final stem = ref.displayStem;
    if (stem.isEmpty) {
      tab.close();
      return;
    }

    try {
      final data = await _apiService.getIngestedDocuments(limit: 5, match: stem);
      final docs = List<Map<String, dynamic>>.from(data['documents'] ?? const []);
      if (docs.isNotEmpty) {
        final doc = docs.first;
        final sourceKind = (doc['source_kind'] ?? '').toString();
        final fileUrl =
            (doc['file_url'] ?? doc['file_path'] ?? '').toString();
        final vimeoId = (doc['vimeo_id'] ?? '').toString().trim();
        final privacyHash = (doc['privacy_hash'] ?? '').toString().trim();
        final isVideo = sourceKind == 'video' ||
            isVideoFileUrl(fileUrl, sourceKind: sourceKind) ||
            isVideoSermonSource(sermonName);

        if (isVideo) {
          if (vimeoId.isNotEmpty) {
            tab.openUrl(
              vimeoPlayerSrc(
                vimeoId,
                privacyHash: privacyHash.isEmpty ? null : privacyHash,
                startSeconds: ref.seekSeconds,
              ),
            );
            return;
          }
          tab.close();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  'No Vimeo media match for “$stem”.',
                  style: GoogleFonts.figtree(),
                ),
              ),
            );
          }
          return;
        }

        final parsed = IngestedDocumentItem.fromJson(doc);
        if (parsed.id > 0) {
          final bytes = await _apiService.getDocumentFile(parsed.id);
          tab.openPdfBytes(bytes);
          return;
        }

        if (!parsed.viewOnly && fileUrl.isNotEmpty) {
          tab.openUrl(fileUrl);
          return;
        }
      }

      final bytes = await _apiService.getSermonPdfByName(stem);
      tab.openPdfBytes(bytes);
    } catch (e, st) {
      debugPrint('Error opening sermon link: $e\n$st');
      tab.close();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_s.couldNotOpenSource(stem))),
        );
      }
    }
  }

  void _copyToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_s.copiedToClipboard), duration: const Duration(seconds: 2)),
      );
    }
  }

  List<String> _parseSources(dynamic raw) => parseSermonSources(raw);

  // ─── Chat Actions ───────────────────────────────────────────────────────────
  Future<void> _clearChat() async {
    await _persistChatHistory();
    if (!mounted) return;
    // Leave any in-flight reply on the previous session running in the background.
    setState(() {
      _sessions.startNewChat(const Uuid().v4());
      _showBackToBottomButton = false;
    });
    _persistSessionId();
  }

  Future<void> _openLogin() async {
    _closeChurchEventsPanel();
    final signedIn = await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
    if (signedIn == true && mounted) {
      await _syncAuthState();
      if (mounted) {
        _syncLiveHistoryPolling();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_s.signedInAs(context.read<AuthController>().user?.name ?? 'user'))),
        );
      }
    }
  }

  void _openPrayerInbox() {
    _closeChurchEventsPanel();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => PrayerInboxScreen(apiService: _apiService),
      ),
    );
  }

  void _openResponseReportsInbox() {
    _closeChurchEventsPanel();
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ResponseReportsInboxScreen(apiService: _apiService),
      ),
    );
  }

  Future<void> _reportResponse(int index) async {
    final msg = _messages[index];
    final rawId = msg['message_id'];
    final messageId = rawId is int ? rawId : int.tryParse('$rawId');
    if (messageId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This response cannot be reported yet.')),
      );
      return;
    }
    if (msg['reported'] == true) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You already reported this response.')),
      );
      return;
    }
    final ok = await showReportResponseSheet(
      context: context,
      apiService: _apiService,
      messageId: messageId,
      sessionId: sessionId,
    );
    if (!ok || !mounted) return;
    setState(() => _messages[index]['reported'] = true);
    await _persistChatHistory();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Thanks — your report was submitted.')),
    );
  }

  void _openMedia() {
    // TODO: gate on Premium subscription.
    _closeChurchEventsPanel();
    _closeLibraryDrawer(jump: true);
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const MediaLibraryScreen()),
    );
  }

  void _openChurchEvents() {
    if (_eventsNavPanelOpen) {
      _closeChurchEventsPanel();
      return;
    }
    _closeLibraryDrawer();
    setState(() => _eventsNavPanelOpen = true);
  }

  void _closeLibraryDrawer({bool jump = false}) {
    if (_libraryDrawerController.isDismissed) return;
    if (jump) {
      _libraryDrawerController.value = 0;
    } else {
      _libraryDrawerController.reverse();
    }
  }

  void _closeChurchEventsPanel() {
    if (!mounted || !_eventsNavPanelOpen) return;
    setState(() => _eventsNavPanelOpen = false);
  }

  void _toggleIngestedDocs({bool? open}) {
    setState(() {
      _ingestedDocsOpen = open ?? !_ingestedDocsOpen;
      if (_ingestedDocsOpen) {
        _sidebarPanel = _SidebarPanel.sermonLibrary;
      }
    });
  }

  void _closeIngestedDocs() {
    if (!_ingestedDocsOpen) return;
    setState(() => _ingestedDocsOpen = false);
  }

  Future<void> _openIngestedPdf(IngestedDocumentItem document) async {
    final tab = openNewTab();
    try {
      final bytes = await _apiService.getDocumentFile(document.id);
      tab.openPdfBytes(bytes);
    } catch (e, st) {
      debugPrint('Error opening library document: $e\n$st');
      tab.close();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_s.couldNotOpenSource(document.title))),
      );
    }
  }

  void _focusChatNav() {
    setState(() => _eventsNavPanelOpen = false);
  }

  Widget _buildEventsNavPanel(AuthController auth) {
    return ChurchEventsNavOverlay(
      apiService: _apiService,
      isStaff: auth.isAuthenticated && (auth.user?.isStaff ?? false),
      onClose: _closeChurchEventsPanel,
      panelKey: ValueKey('events-nav-${auth.user?.id ?? 'guest'}-${auth.user?.isStaff ?? false}'),
    );
  }

  void _selectSidebarPanel(_SidebarPanel panel) {
    if (panel == _SidebarPanel.previousChats) {
      unawaited(_refreshRemoteChatHistory());
    }
    setState(() {
      _sidebarPanel = panel;
      if (panel != _SidebarPanel.sermonLibrary) {
        _ingestedDocsOpen = false;
      }
    });
  }

  Widget _buildIngestedDocsPanel({required bool embeddedInSidebar}) {
    return IngestedDocumentsPanel(
      apiService: _apiService,
      strings: _s,
      embeddedInSidebar: embeddedInSidebar,
      onClose: _closeIngestedDocs,
      onOpenDocument: (doc) {
        unawaited(_openIngestedPdf(doc));
      },
    );
  }

  void _loadChatFromHistory(Map<String, dynamic> entry) {
    final sid = entry['sessionId'] as String? ?? sessionId;
    setState(() {
      // View switch only — do not cancel streams on other chats.
      _sessions.switchTo(sid, historyEntry: entry);
      _showBackToBottomButton = false;
    });
    _persistSessionId();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToBottom());
  }

  void _showProfileSheet() {
    showAccountProfileSheet(
      context,
      apiService: _apiService,
      onOpenMedia: _openMedia,
      onOpenPrayerInbox: _openPrayerInbox,
      onOpenResponseReports: _openResponseReportsInbox,
      onSignedOut: () {
        if (!mounted) return;
        _followRemoteStream = false;
        _stopLiveHistoryPolling();
        _clearChatSelectionMemory();
        _sessions.disposeAll(cancelledText: _s.responseCancelled);
        setState(() {
          _sessions.startNewChat(const Uuid().v4());
          _chatHistoryEntries = [];
          _sidebarPanel = _SidebarPanel.sermonLibrary;
          _showBackToBottomButton = false;
        });
        _persistSessionId();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_s.signedOut)),
        );
      },
    );
  }

  bool _isCurrentStream(ChatSessionRuntime runtime, int epoch) {
    return runtime.isCurrentStream(epoch);
  }

  void _paintChatStreamFailure(ChatSessionRuntime runtime, int epoch) {
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;
    setState(() {
      applyChatStreamFailure(
        runtime.messages,
        errorText: _s.serverError,
      );
    });
    unawaited(_persistChatHistory(runtime));
  }

  void _onComposerPrimaryTap() {
    if (_isLoading || _isStreamingReply) {
      _stopResponse();
      return;
    }
    if (_absorbComposerTap) return;
    _sendMessage();
  }

  void _stopReplyReveal() {
    _replyRevealTimer?.cancel();
    _replyRevealTimer = null;
  }

  void _flushReplyReveal() {
    _stopReplyReveal();
    final runtime = _revealRuntime;
    if (runtime == null || _revealTarget.isEmpty) return;
    _visibleReplyChars = _revealTarget.length;
    applyChatStreamDelta(runtime.messages, _revealTarget);
  }

  void _stepReplyReveal() {
    final runtime = _revealRuntime;
    final target = _revealTarget;
    if (!mounted || runtime == null || target.isEmpty) {
      _stopReplyReveal();
      return;
    }
    if (_visibleReplyChars > target.length) {
      _visibleReplyChars = target.length;
    }
    if (_visibleReplyChars >= target.length) {
      _stopReplyReveal();
      return;
    }
    _visibleReplyChars = nextReplyRevealEnd(_visibleReplyChars, target);
    applyChatStreamDelta(runtime.messages, target.substring(0, _visibleReplyChars));
    setState(() {});
    if (_revealSessionId == _sessions.currentSessionId) {
      _scrollToBottom(followStream: true);
    }
    if (_visibleReplyChars >= target.length) {
      _stopReplyReveal();
    }
  }

  void _ensureReplyReveal() {
    if (_replyRevealTimer != null) return;
    _stepReplyReveal();
    if (_visibleReplyChars >= _revealTarget.length) return;
    _replyRevealTimer = Timer.periodic(const Duration(milliseconds: 32), (_) {
      _stepReplyReveal();
    });
  }

  void _queueReplyReveal(
    ChatSessionRuntime runtime,
    String display,
    String boundSessionId,
  ) {
    if (boundSessionId != _sessions.currentSessionId) {
      applyChatStreamDelta(runtime.messages, display);
      setState(() {});
      return;
    }
    _revealRuntime = runtime;
    _revealSessionId = boundSessionId;
    _revealTarget = display;
    _ensureReplyReveal();
  }

  Future<void> _waitForReplyReveal() async {
    while (mounted &&
        _replyRevealTimer != null &&
        _visibleReplyChars < _revealTarget.length) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
  }

  void _stopResponse() {
    _flushReplyReveal();
    final runtime = _sessions.current;
    if (!runtime.isLoading &&
        runtime.activeClient == null &&
        !runtime.isStreamingReply) {
      return;
    }
    _absorbComposerTap = true;
    setState(() {
      runtime.stopStream(cancelledText: _s.responseCancelled);
    });
    unawaited(_persistChatHistory(runtime));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _absorbComposerTap = false;
      });
    });
  }

  void _appendStreamDelta(String delta, int epoch, String boundSessionId) {
    if (delta.isEmpty) return;
    final runtime = _sessions.peek(boundSessionId) ?? _sessions.ensure(boundSessionId);
    if (!_isCurrentStream(runtime, epoch)) return;
    runtime.streamRaw += delta;
    final display = _boldBibleReferences(
      sanitizeVisibleChatText(runtime.streamRaw, language: _languageCode),
    );
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;
    _queueReplyReveal(runtime, display, boundSessionId);
  }

  void _replaceStreamText(String text, int epoch, String boundSessionId) {
    final runtime = _sessions.peek(boundSessionId) ?? _sessions.ensure(boundSessionId);
    if (!_isCurrentStream(runtime, epoch)) return;
    runtime.streamRaw = text;
    final display = _boldBibleReferences(
      sanitizeVisibleChatText(runtime.streamRaw, language: _languageCode),
    );
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;
    _stopReplyReveal();
    _revealRuntime = runtime;
    _revealSessionId = boundSessionId;
    _revealTarget = display;
    _visibleReplyChars = display.length;
    applyChatStreamDelta(runtime.messages, display);
    setState(() {});
    if (boundSessionId == _sessions.currentSessionId) {
      _scrollToBottom(followStream: true);
    }
  }

Future<void> _sendMessage() async {
  // Guard clause: prevent sending if already loading or this tap stopped one
  if (_isLoading || _absorbComposerTap) return;

  if (_isListening || _speechToText.isListening) {
    await _speechToText.stop();
    if (mounted) setState(() => _isListening = false);
  }

  final userText = clampChatInput(_controller.text.trim());
  if (userText.isEmpty) return;
  _controller.clear();
  await _submitMessage(userText, addUserMessage: true);
}

  void _regenerateResponse(int index) {
    if (index <= 0 || index >= _messages.length) return;
    if (_messages[index]['localKey'] is String) return;
    if (_isLoading || _isStreamingReply) return;
    final userMessage = _messages[index - 1];
    if (userMessage["role"] != "user") return;
    final prompt = userMessage["text"] as String;
    setState(() => _messages.removeAt(index));
    _submitMessage(prompt, addUserMessage: false, regenerate: true);
  }

Future<void> _submitMessage(String userText, {required bool addUserMessage, bool regenerate = false}) async {
  final runtime = _sessions.current;
  final boundSessionId = runtime.sessionId;
  // Only one in-flight reply per chat; other chats may still stream.
  if (runtime.isGenerating) return;

  _stopReplyReveal();
  _revealTarget = '';
  _visibleReplyChars = 0;
  _revealRuntime = null;
  _revealSessionId = null;
  final client = http.Client();
  final epoch = runtime.beginStream(client: client);
  if (epoch == null) {
    client.close();
    return;
  }

  setState(() {
    if (addUserMessage) {
      runtime.messages.add({"role": "user", "text": userText});
      runtime.isFirstMessage = false;
    }
  });
  _scrollToBottom();
  // Persist early so the chat appears in the sidebar with a loading indicator.
  unawaited(_persistChatHistory(runtime));

  try {
    final data = await _apiService.streamMessage(
      userText,
      boundSessionId,
      regenerate: regenerate,
      language: _languageCode,
      client: client,
      onDelta: (delta) => _appendStreamDelta(delta, epoch, boundSessionId),
      onReplace: (text) => _replaceStreamText(text, epoch, boundSessionId),
      isCancelled: () =>
          runtime.streamCancelled || epoch != runtime.streamEpoch,
    );
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;
    await _waitForReplyReveal();
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;
    await _persistSessionId();
    if (!mounted || !_isCurrentStream(runtime, epoch)) return;

    final streamed = sanitizeVisibleChatText(
      runtime.streamRaw,
      language: _languageCode,
    );
    final serverAnswer = sanitizeVisibleChatText(
      (data['answer'] as String?) ?? '',
      language: _languageCode,
    );
    final raw = replyTextAfterStream(
      streamed: streamed,
      serverAnswer: serverAnswer,
    );
    final answer = _boldBibleReferences(raw.isNotEmpty ? raw : streamed);
    final messageId = data['message_id'];
    setState(() {
      if (!mounted || !_isCurrentStream(runtime, epoch)) return;

      final sources = List<String>.from(data['sources'] ?? []);
      var completed = completeChatStreamAnswer(
        runtime.messages,
        answer: answer,
        sources: sources,
        messageId: messageId,
      );
      if (!completed &&
          (runtime.messages.isEmpty ||
              runtime.messages.last['role'] != 'ai')) {
        runtime.messages.add({
          'role': 'ai',
          'text': answer,
          'sources': sources,
          if (messageId != null) 'message_id': messageId,
          'reported': false,
        });
        completed = true;
      }
      if (!completed) return;

      final nextLibrary = advanceLibrarySermons(
        library: runtime.librarySermons,
        previous: runtime.previousSermons,
        sources: data['sources'],
      );
      runtime.librarySermons = nextLibrary.library;
      runtime.previousSermons = nextLibrary.previous;
    });
    if (!_isCurrentStream(runtime, epoch)) return;
    if (boundSessionId == _sessions.currentSessionId) {
      _scrollToBottom(followStream: true);
    }
    await _persistChatHistory(runtime);
  } on http.ClientException {
    _paintChatStreamFailure(runtime, epoch);
  } catch (_) {
    _paintChatStreamFailure(runtime, epoch);
  } finally {
    if (epoch == runtime.streamEpoch) {
      if (mounted) {
        setState(() => runtime.finishStreamCleanup(epoch));
      } else {
        runtime.finishStreamCleanup(epoch);
      }
    }
  }
}

  // ─── Build ───────────────────────────────────────────────────────────────────
  void _measureInputAreaHeight() {
    final context = _inputAreaKey.currentContext;
    if (context == null) return;
    final height = context.size?.height;
    if (height == null) return;
    if ((height - _inputAreaHeight).abs() < 0.5) return;
    if (!mounted) return;
    setState(() => _inputAreaHeight = height);
  }

  void _scheduleInputAreaMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _measureInputAreaHeight());
  }

  double _prayerFabBottom(double screenWidth, bool isMobile, double viewInsetBottom) {
    final layoutBottomInset = isMobile ? _layoutBottomInsetMobile : _layoutBottomInsetDesktop;
    const gap = 8.0;
    if (screenWidth < _prayerFabClearanceBelowWide) {
      // Measured height already includes the bottom layout inset.
      return _inputAreaHeight + gap + viewInsetBottom;
    }
    // Wide screens sit in the corner by default; lift by any multiline growth.
    final singleLineHeight = layoutBottomInset + _chatInputBarBlockHeight;
    final growth = (_inputAreaHeight - singleLineHeight).clamp(0.0, double.infinity);
    return layoutBottomInset + growth + gap + viewInsetBottom;
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthController>();
    context.watch<LocaleController>();
    if (!_authInitialized && auth.isAuthenticated) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _syncAuthState());
    }
    _apiService.setAccessToken(auth.token);

    final screenWidth = MediaQuery.of(context).size.width;
    final isMobileOrTablet = screenWidth < 1024;
    final isMobile = screenWidth < 600;
    final viewInsetBottom = MediaQuery.of(context).viewInsets.bottom;
    final prayerFabBottom = _prayerFabBottom(screenWidth, isMobile, viewInsetBottom);
    final prayerFabRight = isMobile ? 10.0 : 20.0;
    _scheduleInputAreaMeasure();

    if (!isMobileOrTablet && !_libraryDrawerController.isDismissed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _libraryDrawerController.isDismissed) return;
        _libraryDrawerController.value = 0;
      });
    }

    final scaffold = Scaffold(
      key: _scaffoldKey,
      backgroundColor: Colors.white,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leadingWidth: isMobileOrTablet ? 56 : 0,
        leading: isMobileOrTablet ? const SizedBox.shrink() : null,
        centerTitle: false,
        backgroundColor: Colors.white,
        elevation: 0,
        toolbarHeight: isMobileOrTablet ? 100 : 120,
        title: Padding(
          padding: EdgeInsets.only(
            left: isMobileOrTablet ? 10.0 : 60.0,
          ),
          child: GestureDetector(
            onTap: () => _launchUrl("https://thenordins.org/"),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: Image.asset(
                'assets/images/nordins_main_logo.png',
                height: isMobileOrTablet ? 80 : 95,
                fit: BoxFit.contain,
              ),
            ),
          ),
        ),
        actions: [
          if (auth.isAuthenticated && auth.user!.isStaff && screenWidth > 600)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                tooltip: _s.prayerInbox,
                onPressed: _openPrayerInbox,
                icon: const Icon(Icons.volunteer_activism_outlined, color: _navy),
              ),
            ),
          if (auth.isAuthenticated && auth.user!.isStaff && screenWidth > 600)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: IconButton(
                tooltip: 'Response reports',
                onPressed: _openResponseReportsInbox,
                icon: const Icon(Icons.flag_outlined, color: _navy),
              ),
            ),
          AppBarIdentityCluster(
            isMobile: isMobile,
            account: auth.isAuthenticated
                ? AccountProfileChip(
                    apiService: _apiService,
                    isMobile: isMobile,
                    dense: isMobile,
                    onOpenMedia: _openMedia,
                    onOpenPrayerInbox: _openPrayerInbox,
                    onOpenResponseReports: _openResponseReportsInbox,
                    onSignedOut: () {
                      if (!mounted) return;
                      _followRemoteStream = false;
                      _stopLiveHistoryPolling();
                      _sessions.disposeAll(cancelledText: _s.responseCancelled);
                      _clearChatSelectionMemory();
                      setState(() {
                        _sessions.startNewChat(const Uuid().v4());
                        _chatHistoryEntries = [];
                        _sidebarPanel = _SidebarPanel.sermonLibrary;
                        _showBackToBottomButton = false;
                      });
                      _persistSessionId();
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(content: Text(_s.signedOut)),
                      );
                    },
                  )
                : null,
          ),
          if (!isMobileOrTablet)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildNavButton(_s.home, () => _launchUrl("https://thenordins.org/")),
                _buildNavButton(_s.chat, _focusChatNav),
                _buildNavButton(_s.media, _openMedia),
                _buildNavButton(_s.events, _openChurchEvents),
                const SizedBox(width: 40),
              ],
            ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: Row(
                  children: [
                    if (!isMobileOrTablet) _buildSidebar(isMobile: false),
                    Expanded(child: _buildChatInterface(isMobile)),
                  ],
                ),
              ),
            ],
          ),
          if (_ingestedDocsOpen && !isMobileOrTablet)
            Positioned(
              top: 20,
              left: 20 + 320 + 12,
              bottom: _layoutBottomInsetDesktop,
              width: 320,
              child: _buildIngestedDocsPanel(embeddedInSidebar: false),
            ),
          if (_eventsNavPanelOpen)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: NotificationListener<ScrollNotification>(
                onNotification: (_) => true,
                child: NotificationListener<OverscrollIndicatorNotification>(
                  onNotification: (notification) {
                    notification.disallowIndicator();
                    return true;
                  },
                  child: _buildEventsNavPanel(auth),
                ),
              ),
            ),
          if (_prayerPanelExpanded)
            Positioned.fill(
              child: GestureDetector(
                onTap: () => _togglePrayerPanel(expanded: false),
                child: Container(color: Colors.black12),
              ),
            ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            bottom: prayerFabBottom,
            right: prayerFabRight,
            child: _buildPrayerRequestPanel(
              isCompactViewport: isMobileOrTablet,
              iconOnlyCollapsed: isMobile,
            ),
          ),
        ],
      ),
    );

    if (!isMobileOrTablet) return scaffold;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        scaffold,
        SermonLibrarySlidePanel(
          animation: _libraryDrawerController,
          panelWidth: _compactSidebarWidth,
          openTooltip: _s.openSermonLibrary,
          closeTooltip: _s.closeSermonLibrary,
          panel: _buildSidebar(isMobile: true),
        ),
      ],
    );
  }

  // ─── Sidebar ─────────────────────────────────────────────────────────────────
  Widget _buildSidebarTabSwitcher() {
    Widget tab(String label, _SidebarPanel panel, IconData icon) {
      final selected = _sidebarPanel == panel;
      return Expanded(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _selectSidebarPanel(panel),
            borderRadius: BorderRadius.circular(12),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: selected ? Colors.white.withValues(alpha: 0.14) : Colors.transparent,
                border: Border.all(
                  color: selected ? _gold : Colors.white24,
                  width: selected ? 1.5 : 1,
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: selected ? _gold : Colors.white70, size: 18),
                  const SizedBox(height: 4),
                  Text(
                    label,
                    textAlign: TextAlign.center,
                    style: GoogleFonts.figtree(
                      color: selected ? Colors.white : Colors.white70,
                      fontSize: 11,
                      fontWeight: selected ? FontWeight.bold : FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Row(
      children: [
        tab(_s.sermons, _SidebarPanel.sermonLibrary, Icons.menu_book_outlined),
        const SizedBox(width: 8),
        tab(_s.chats, _SidebarPanel.previousChats, Icons.history),
      ],
    );
  }

  Widget _buildPreviousChatsPanel(AuthController auth) {
    if (_chatHistoryEntries.isEmpty) {
      return Text(
        auth.hasPremiumAccess
            ? _s.historyEmptySignedIn
            : _s.historyEmptyGuest,
        style: GoogleFonts.figtree(color: Colors.white70, fontSize: 14),
      );
    }

    final visibleIds = [
      for (final entry in _chatHistoryEntries)
        if ((entry['sessionId']?.toString() ?? '').isNotEmpty)
          entry['sessionId'].toString(),
    ];
    final allSelected = visibleIds.isNotEmpty &&
        visibleIds.every(_selectedChatIds.contains);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            TextButton(
              key: const Key('chat-history-select'),
              onPressed: () {
                setState(() {
                  _selectingChats = !_selectingChats;
                  if (!_selectingChats) _selectedChatIds.clear();
                });
              },
              style: TextButton.styleFrom(
                foregroundColor: _gold,
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: Text(
                _selectingChats ? _s.doneSelecting : _s.selectChats,
                style: GoogleFonts.figtree(fontWeight: FontWeight.bold, fontSize: 13),
              ),
            ),
            if (_selectingChats) ...[
              const Spacer(),
              TextButton(
                key: const Key('chat-history-select-all'),
                onPressed: () {
                  setState(() {
                    if (allSelected) {
                      _selectedChatIds.clear();
                    } else {
                      _selectedChatIds
                        ..clear()
                        ..addAll(visibleIds);
                    }
                  });
                },
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white70,
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: Text(
                  _s.selectAll,
                  style: GoogleFonts.figtree(fontWeight: FontWeight.w600, fontSize: 13),
                ),
              ),
            ],
          ],
        ),
        Expanded(
          child: ListView(
            physics: const ClampingScrollPhysics(),
            children: _chatHistoryEntries.map(_buildChatHistoryLink).toList(),
          ),
        ),
        if (_selectingChats && _selectedChatIds.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton.icon(
              key: const Key('chat-history-delete-selected'),
              onPressed: _confirmDeleteSelectedChats,
              style: FilledButton.styleFrom(
                backgroundColor: _pink,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(
                _s.deleteSelected(_selectedChatIds.length),
                style: GoogleFonts.figtree(fontWeight: FontWeight.bold),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildChatHistoryLink(Map<String, dynamic> entry) {
    final title = (entry['title'] as String? ?? _s.conversation).trim();
    final updatedAt = entry['updatedAt'] as int?;
    final sid = entry['sessionId'] as String? ?? '';
    final isActive = sid == sessionId;
    final isGenerating = sid.isNotEmpty && _sessions.isGenerating(sid);
    String subtitle = '';
    if (updatedAt != null) {
      final dt = DateTime.fromMillisecondsSinceEpoch(updatedAt);
      subtitle =
          '${dt.month}/${dt.day}/${dt.year} · ${dt.hour == 0 ? 12 : (dt.hour > 12 ? dt.hour - 12 : dt.hour)}:${dt.minute.toString().padLeft(2, '0')} ${dt.hour >= 12 ? 'PM' : 'AM'}';
    }

    bool isHovered = false;
    return StatefulBuilder(
      builder: (context, setState) => MouseRegion(
        onEnter: (_) => setState(() => isHovered = true),
        onExit: (_) => setState(() => isHovered = false),
        child: AnimatedContainer(
          duration: isHovered ? const Duration(milliseconds: 250) : Duration.zero,
          curve: isHovered ? Curves.easeOut : Curves.linear,
          margin: const EdgeInsets.symmetric(vertical: 4.0, horizontal: 12.0),
          transform: isHovered ? (Matrix4.identity()..translate(0.0, -3.0)) : Matrix4.identity(),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            color: isActive
                ? Colors.white.withValues(alpha: 0.12)
                : (isHovered ? Colors.white.withValues(alpha: 0.07) : Colors.transparent),
            border: isActive ? Border.all(color: _gold.withValues(alpha: 0.6)) : null,
            boxShadow: isHovered
                ? [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.2),
                      blurRadius: 15,
                      offset: const Offset(0, 6),
                      spreadRadius: -4,
                    )
                  ]
                : [],
          ),
          child: InkWell(
            key: Key('chat-history-entry-$sid'),
            borderRadius: BorderRadius.circular(20),
            onTap: () {
              if (_selectingChats) {
                _toggleChatSelected(sid);
                return;
              }
              _loadChatFromHistory(entry);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 12.0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_selectingChats)
                    SizedBox(
                      width: 24,
                      height: 24,
                      child: IgnorePointer(
                        child: Checkbox(
                          key: Key('chat-history-check-$sid'),
                          value: _selectedChatIds.contains(sid),
                          activeColor: _gold,
                          checkColor: _navy,
                          side: const BorderSide(color: Colors.white70),
                          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          visualDensity: VisualDensity.compact,
                          onChanged: (_) {},
                        ),
                      ),
                    )
                  else if (isGenerating)
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: AnimatedBuilder(
                        animation: _pulseController,
                        builder: (_, __) => Opacity(
                          opacity: _fadeAnimation.value,
                          child: Transform.scale(
                            scale: _wobbleAnimation.value,
                            child: ColorFiltered(
                              colorFilter: const ColorFilter.mode(
                                Colors.white,
                                BlendMode.srcIn,
                              ),
                              child: Image.asset(
                                'assets/images/nordins_transparent_logo.png',
                                height: 18,
                                width: 18,
                              ),
                            ),
                          ),
                        ),
                      ),
                    )
                  else
                    Icon(
                      isActive ? Icons.chat_bubble : Icons.chat_bubble_outline,
                      color: _gold,
                      size: 18,
                    ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.figtree(
                              color: Colors.white,
                              fontSize: 14,
                              fontWeight: isActive ? FontWeight.w600 : FontWeight.w400,
                            ),
                          ),
                          if (subtitle.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              subtitle,
                              style: GoogleFonts.figtree(color: Colors.white54, fontSize: 11),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  if (!_selectingChats)
                    IconButton(
                      onPressed: () => _confirmDeleteChatHistoryEntry(entry),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      color: Colors.white54,
                      visualDensity: VisualDensity.compact,
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                      tooltip: _s.deleteChat,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSidebar({required bool isMobile}) {
    final auth = context.watch<AuthController>();

    return Container(
      width: isMobile ? double.infinity : 320,
      margin: isMobile ? EdgeInsets.zero : const EdgeInsets.only(left: 20, bottom: _layoutBottomInsetDesktop, top: 20),
      padding: isMobile
          ? const EdgeInsets.fromLTRB(16, 24, 16, 24)
          : const EdgeInsets.all(24),
      decoration: BoxDecoration(
        borderRadius: isMobile ? BorderRadius.zero : BorderRadius.circular(32),
        gradient: const LinearGradient(
          colors: [_pink, _navy],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isMobile) ...[
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildNavButton(
                      _s.home,
                      () => _launchUrl("https://thenordins.org/"),
                      textColor: Colors.white,
                      horizontalPadding: 6,
                    ),
                    _buildNavButton(
                      _s.chat,
                      () {
                        _closeLibraryDrawer();
                        _focusChatNav();
                      },
                      textColor: Colors.white,
                      horizontalPadding: 6,
                    ),
                    _buildNavButton(
                      _s.media,
                      _openMedia,
                      textColor: Colors.white,
                      horizontalPadding: 6,
                    ),
                    _buildNavButton(
                      _s.events,
                      _openChurchEvents,
                      textColor: Colors.white,
                      horizontalPadding: 6,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(height: 1, color: Colors.white24),
            ],
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (isMobile) const SizedBox(height: 20),
                        _buildSidebarTabSwitcher(),
                        const SizedBox(height: 20),
                        if (_sidebarPanel == _SidebarPanel.sermonLibrary) ...[
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  _s.sermonLibrary,
                                  overflow: TextOverflow.ellipsis,
                                  style: GoogleFonts.figtree(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Tooltip(
                                message: _s.browseAllDocuments,
                                child: Material(
                                  color: Colors.transparent,
                                  child: InkWell(
                                    onTap: () => _toggleIngestedDocs(),
                                    borderRadius: BorderRadius.circular(8),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Text(
                                            _s.fullLibrary,
                                            style: GoogleFonts.figtree(
                                              color: const Color(0xFFB8B8B8),
                                              fontSize: 11,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                          Icon(
                                            _ingestedDocsOpen
                                                ? Icons.chevron_left
                                                : Icons.chevron_right,
                                            color: _gold,
                                            size: 20,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Container(height: 2, width: 40, color: _gold),
                          const SizedBox(height: 20),
                          Expanded(
                            child: withoutVideoSermonSources(_librarySermons).isEmpty &&
                                    withoutVideoSermonSources(_previousSermons).isEmpty
                                ? Text(_s.sermonLibraryEmpty,
                                    style: GoogleFonts.figtree(color: Colors.white70, fontSize: 14))
                                : ListView(
                                    physics: _eventsNavPanelOpen
                                        ? const NeverScrollableScrollPhysics()
                                        : const ClampingScrollPhysics(),
                                    children: [
                                      ...withoutVideoSermonSources(_librarySermons)
                                          .map(_buildSermonLink),
                                      if (withoutVideoSermonSources(_previousSermons).isNotEmpty) ...[
                                        const SizedBox(height: 20),
                                        Row(children: [
                                          const Expanded(child: Divider(color: Colors.white24)),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 8.0),
                                            child: Text(_s.lastQuestionSources,
                                                style: GoogleFonts.figtree(
                                                    color: _gold, fontSize: 12, fontWeight: FontWeight.bold)),
                                          ),
                                          const Expanded(child: Divider(color: Colors.white24)),
                                        ]),
                                        const SizedBox(height: 10),
                                        ...withoutVideoSermonSources(_previousSermons).map(
                                            (s) => Opacity(opacity: 0.7, child: _buildSermonLink(s))),
                                      ],
                                    ],
                                  ),
                          ),
                        ] else ...[
                          Text(_s.previousChats,
                              style: GoogleFonts.figtree(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          Container(height: 2, width: 40, color: _gold),
                          const SizedBox(height: 20),
                          Expanded(child: _buildPreviousChatsPanel(auth)),
                        ],
                        const SizedBox(height: 20),
                        _buildAuthFooter(auth),
                        const SizedBox(height: 12),
                        Center(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 20.0),
                            child: OutlinedButton.icon(
                              onPressed: _clearChat,
                              icon: const Icon(Icons.delete_sweep_outlined, color: _gold, size: 20),
                              label: Text(_s.newChat,
                                  style: GoogleFonts.figtree(
                                      color: _gold, fontWeight: FontWeight.bold, letterSpacing: 0.5)),
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: _gold, width: 1.5),
                                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                foregroundColor: _gold.withOpacity(0.1),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (isMobile && _ingestedDocsOpen)
                    Positioned.fill(
                      child: _buildIngestedDocsPanel(embeddedInSidebar: true),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPrayerRequestPanel({
    required bool isCompactViewport,
    required bool iconOnlyCollapsed,
  }) {
    final maxHeight = MediaQuery.of(context).size.height * 0.65;
    final panelWidth =
        isCompactViewport ? MediaQuery.of(context).size.width - 32 : 420.0;

    if (!_prayerPanelExpanded) {
      final fab = Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(28),
        child: InkWell(
          onTap: () => _togglePrayerPanel(expanded: true),
          borderRadius: BorderRadius.circular(28),
          child: Container(
            padding: iconOnlyCollapsed
                ? const EdgeInsets.all(14)
                : const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(28),
              gradient: const LinearGradient(colors: [_pink, _navy]),
            ),
            child: iconOnlyCollapsed
                ? const Icon(Icons.volunteer_activism, color: _gold, size: 24)
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.volunteer_activism, color: _gold, size: 22),
                      const SizedBox(width: 8),
                      Text(
                        _s.prayerRequestForm,
                        style: GoogleFonts.figtree(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      );
      return iconOnlyCollapsed
          ? Tooltip(message: _s.prayerRequestForm, child: fab)
          : fab;
    }

    return Material(
      elevation: 12,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOutCubic,
        width: panelWidth,
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: _gold, width: 1.5),
          boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 24, offset: const Offset(0, 8))],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              decoration: const BoxDecoration(
                borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
                gradient: LinearGradient(colors: [_pink, _navy]),
              ),
              child: Row(
                children: [
                  const Icon(Icons.volunteer_activism, color: _gold, size: 22),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _s.prayerRequest,
                      style: GoogleFonts.figtree(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    onPressed: () => _togglePrayerPanel(expanded: false),
                    icon: const Icon(Icons.close, color: Colors.white70, size: 22),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: _prayerSubmitted
                    ? Column(
                        children: [
                          const Icon(Icons.check_circle_outline, color: Colors.green, size: 48),
                          const SizedBox(height: 12),
                          Text(
                            _s.prayerReceived,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.figtree(fontSize: 16, fontWeight: FontWeight.w600, color: _navy),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            _s.prayerTeamLifting,
                            textAlign: TextAlign.center,
                            style: GoogleFonts.figtree(fontSize: 14, color: Colors.black54),
                          ),
                        ],
                      )
                    : Form(
                        key: _prayerFormKey,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              _s.sharePrayerNeed,
                              style: GoogleFonts.figtree(fontSize: 14, color: Colors.black54),
                            ),
                            const SizedBox(height: 16),
                            if (_prayerError != null) ...[
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: Colors.red.shade50,
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: Colors.red.shade200),
                                ),
                                child: Text(_prayerError!, style: GoogleFonts.figtree(color: Colors.red.shade800, fontSize: 13)),
                              ),
                              const SizedBox(height: 12),
                            ],
                            CheckboxListTile(
                              value: _submitAnonymously,
                              onChanged: _prayerSubmitting
                                  ? null
                                  : (v) => setState(() => _submitAnonymously = v ?? false),
                              contentPadding: EdgeInsets.zero,
                              controlAffinity: ListTileControlAffinity.leading,
                              title: Text(_s.submitAnonymously, style: GoogleFonts.figtree(fontSize: 14, color: _navy)),
                              activeColor: _navy,
                            ),
                            if (!_submitAnonymously) ...[
                              TextFormField(
                                controller: _prayerNameController,
                                decoration: _authInputDecoration(_s.name),
                                validator: (v) {
                                  if (_submitAnonymously) return null;
                                  if (v == null || v.trim().isEmpty) return _s.enterYourName;
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                              TextFormField(
                                controller: _prayerEmailController,
                                keyboardType: TextInputType.emailAddress,
                                decoration: _authInputDecoration(_s.email),
                                validator: (v) {
                                  if (_submitAnonymously) return null;
                                  if (v == null || v.trim().isEmpty) return _s.enterYourEmail;
                                  if (!v.contains('@')) return _s.enterValidEmail;
                                  return null;
                                },
                              ),
                              const SizedBox(height: 12),
                            ],
                            TextFormField(
                              controller: _prayerPhoneController,
                              keyboardType: TextInputType.phone,
                              decoration: _authInputDecoration(_s.phoneOptional),
                            ),
                            const SizedBox(height: 12),
                            TextFormField(
                              controller: _prayerTextController,
                              minLines: 4,
                              maxLines: 6,
                              decoration: _authInputDecoration(_s.yourPrayerRequest),
                              validator: (v) {
                                if (v == null || v.trim().length < 10) {
                                  return _s.prayerTooShort;
                                }
                                return null;
                              },
                            ),
                            const SizedBox(height: 16),
                            FilledButton(
                              onPressed: _prayerSubmitting ? null : _submitPrayerRequest,
                              style: FilledButton.styleFrom(
                                backgroundColor: _navy,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                              ),
                              child: _prayerSubmitting
                                  ? const SizedBox(
                                      height: 20,
                                      width: 20,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                    )
                                  : Text(_s.submitPrayerRequest, style: GoogleFonts.figtree(fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAuthFooter(AuthController auth) {
    if (auth.isAuthenticated && auth.user != null) {
      final user = auth.user!;
      return InkWell(
        onTap: _showProfileSheet,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: Colors.white24),
          ),
          child: Row(
            children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: _gold.withOpacity(0.25),
                backgroundImage: user.avatarUrl != null ? NetworkImage(user.avatarUrl!) : null,
                child: user.avatarUrl == null
                    ? Text(
                        user.name.isNotEmpty ? user.name[0].toUpperCase() : '?',
                        style: GoogleFonts.figtree(fontWeight: FontWeight.bold, color: Colors.white),
                      )
                    : null,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    UserNameWithAccountBadge(
                      user: user,
                      style: GoogleFonts.figtree(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                      overflow: TextOverflow.ellipsis,
                    ),
                    Text(user.email,
                        style: GoogleFonts.figtree(color: Colors.white70, fontSize: 12),
                        overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Colors.white54, size: 20),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _s.signInToSave,
          textAlign: TextAlign.center,
          style: GoogleFonts.figtree(color: Colors.white70, fontSize: 12),
        ),
        const SizedBox(height: 10),
        FilledButton(
          onPressed: _openLogin,
          style: FilledButton.styleFrom(
            backgroundColor: _gold,
            foregroundColor: _navy,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          ),
          child: Text(_s.signIn, style: GoogleFonts.figtree(fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }

  // ─── Chat Interface ───────────────────────────────────────────────────────────
  Widget _buildChatInterface(bool isMobile) {
    final mq = MediaQuery.of(context);
    final screenWidth = mq.size.width;
    final narrowViewport = screenWidth < _prayerFabClearanceBelowWide;

    // Hide the welcome box when the keyboard is open (viewInsets.bottom > 0)
    // or when vertical space is too tight to display it cleanly (< 400px).
    final keyboardOpen = mq.viewInsets.bottom > 0;
    final enoughVerticalSpace = mq.size.height - mq.viewInsets.bottom > 400;
    final showWelcomeBox = _isFirstMessage && !keyboardOpen && enoughVerticalSpace;

    return Column(
      children: [
        Expanded(
          child: SelectionArea(
            child: Stack(
              children: [
                Center(
                  child: Container(
                    constraints: const BoxConstraints(maxWidth: 1100),
                    child: Stack(
                      children: [
                        NotificationListener<Notification>(
                          onNotification: _streamFollow.handle,
                          child: ListView.builder(
                            controller: _scrollController,
                            physics: const AlwaysScrollableScrollPhysics(),
                            // Keep offscreen messages measured so Back to bottom
                            // can animate to the true end in one smooth scroll.
                            cacheExtent: 100000,
                            padding: EdgeInsets.symmetric(horizontal: isMobile ? 15 : 20, vertical: 20),
                            itemCount: _messages.length,
                            itemBuilder: (context, index) {
                              final msg = _messages[index];
                              return _buildChatBubble(msg, msg["role"] == "user", isMobile, index);
                            },
                          ),
                        ),
                        if (_showBackToBottomButton)
                          Positioned(
                            left: narrowViewport ? (isMobile ? 8 : 12) : null,
                            right: narrowViewport ? null : (isMobile ? 8 : 12),
                            bottom: 12,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 200),
                              child: TextButton.icon(
                                key: const ValueKey('scrollBtn'),
                                onPressed: _scrollToBottom,
                                icon: const Icon(Icons.arrow_downward, size: 16),
                                label: Text(
                                  _s.backToBottom,
                                  style: GoogleFonts.figtree(fontWeight: FontWeight.w600),
                                ),
                                style: TextButton.styleFrom(
                                  foregroundColor: _navy,
                                  backgroundColor: Colors.white.withValues(alpha: 0.92),
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                    side: BorderSide(color: _gold.withValues(alpha: 0.55)),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_isFirstMessage)
                  Center(
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 1),
                      constraints: const BoxConstraints(maxWidth: 600),
                      margin: const EdgeInsets.all(20),
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: showWelcomeBox ? Colors.white : Colors.transparent,
                        borderRadius: BorderRadius.circular(20),
                        boxShadow: showWelcomeBox
                            ? [BoxShadow(color: Colors.black.withOpacity(0.08), blurRadius: 30)]
                            : [],
                        border: Border.all(
                          color: showWelcomeBox ? _gold : Colors.transparent,
                          width: 1.5,
                        ),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.auto_awesome, color: _gold, size: 40),
                          const SizedBox(height: 16),
                          Text(
                            _s.welcomeTitle,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: isMobile ? 18 : 22,
                              fontWeight: FontWeight.bold,
                              color: _navy,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            isMobile
                                ? '${_s.welcomeBody} ${_s.welcomeMobileLibraryHint}'
                                : '${_s.welcomeBody} ${_s.welcomeBibleVerify}',
                            textAlign: TextAlign.center,
                            style: GoogleFonts.figtree(fontSize: 14, color: Colors.black54),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (_showThinkingLogo)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16.0),
            child: Center(
              child: AnimatedBuilder(
                animation: _pulseController,
                builder: (_, __) => Opacity(
                  opacity: _fadeAnimation.value,
                  child: Transform.scale(
                    scale: _wobbleAnimation.value,
                    child: Image.asset(
                      'assets/images/nordins_transparent_logo.png',
                      height: 48,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (_translatingThread)
          Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: Text(
              _s.translatingReplies,
              textAlign: TextAlign.center,
              style: GoogleFonts.figtree(fontSize: 13, color: Colors.black54),
            ),
          ),
        _buildInputArea(isMobile),
      ],
    );
  }

  // ─── Widgets ──────────────────────────────────────────────────────────────────
Widget _buildChatBubble(Map<String, dynamic> msg, bool isUser, bool isMobile, int index) {
  // Logic to determine if this is the most recent message in the chat
  final isLastMessage = index == _messages.length - 1;
  final sources = isUser ? const <String>[] : _parseSources(msg['sources']);

  return Align(
    alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
    child: Container(
      constraints: BoxConstraints(
        maxWidth: MediaQuery.of(context).size.width * (isMobile ? 0.85 : 0.7),
      ),
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: isUser ? const LinearGradient(colors: [_pink, _navy]) : null,
        color: isUser ? null : _surface,
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(16),
          topRight: const Radius.circular(16),
          bottomLeft: Radius.circular(isUser ? 16 : 0),
          bottomRight: Radius.circular(isUser ? 0 : 16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          MarkdownBody(
            data: _messageDisplayText(msg),
            styleSheet: MarkdownStyleSheet(
              p: GoogleFonts.figtree(
                fontSize: 15, 
                color: isUser ? Colors.white : Colors.black87,
              ),
              strong: GoogleFonts.figtree(
                fontWeight: FontWeight.bold, 
                color: isUser ? Colors.white : Colors.black,
              ),
              h1: GoogleFonts.figtree(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: isUser ? Colors.white : Colors.black,
              ),
              h2: GoogleFonts.figtree(
                fontSize: 17,
                fontWeight: FontWeight.bold,
                color: isUser ? Colors.white : Colors.black,
              ),
              h3: GoogleFonts.figtree(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: isUser ? Colors.white : Colors.black,
              ),
              h4: GoogleFonts.figtree(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: isUser ? Colors.white : Colors.black,
              ),
              listBullet: GoogleFonts.figtree(
                fontSize: 15,
                color: isUser ? Colors.white : Colors.black87,
              ),
              listIndent: 24,
              blockSpacing: 10,
            ),
          ),
          if (!isUser && msg["streaming"] != true) ...[
            if (sources.isNotEmpty) ...[
              const SizedBox(height: 10),
              _buildResponseSourcesDropdown(sources, isMobile: isMobile),
            ],
            const SizedBox(height: 10),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                // The Copy button remains available for all messages
                ChatResponseActionButton(
                  icon: Icons.copy_rounded,
                  tooltip: _s.copyToClipboard,
                  onTap: () => _copyToClipboard(_messageDisplayText(msg)),
                ),
                
                // The Regenerate button only appears if this is the latest AI message
                if (isLastMessage) ...[
                  const SizedBox(width: 4),
                  ChatResponseActionButton(
                    icon: Icons.refresh_rounded,
                    tooltip: _s.regenerateResponse,
                    onTap: _isLoading ? null : () => _regenerateResponse(index),
                  ),
                ],
                if (msg["message_id"] != null) ...[
                  const SizedBox(width: 4),
                  ChatResponseActionButton(
                    icon: msg["reported"] == true ? Icons.flag : Icons.flag_outlined,
                    tooltip: msg["reported"] == true ? "Already reported" : "Report response",
                    onTap: msg["reported"] == true || _isLoading
                        ? null
                        : () => _reportResponse(index),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    ),
  );
}

  Widget _buildInputArea(bool isMobile) {
    return Container(
      key: _inputAreaKey,
      padding: EdgeInsets.only(
        bottom: isMobile ? _layoutBottomInsetMobile : _layoutBottomInsetDesktop,
        left: isMobile ? 10 : 20,
        right: isMobile ? 10 : 20,
        top: 10,
      ),
      child: Center(
        child: Container(
          constraints: const BoxConstraints(maxWidth: 1100),
          decoration: BoxDecoration(
            color: _surface,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: _isListening ? _gold : Colors.grey.shade300,
              width: _isListening ? 1.5 : 1,
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('chatInputField'),
                      controller: _controller,
                      focusNode: _chatFocusNode,
                      maxLength: kChatInputMaxLength,
                      maxLengthEnforcement: MaxLengthEnforcement.enforced,
                      inputFormatters: [
                        LengthLimitingTextInputFormatter(kChatInputMaxLength),
                      ],
                      onChanged: (_) {
                        setState(() {});
                        _scheduleInputAreaMeasure();
                      },
                      minLines: 1,
                      maxLines: 5,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) {
                        if (_isListening) {
                          _speechToText.stop();
                        }
                        if (_controller.text.trim().isEmpty) {
                          _chatFocusNode.requestFocus();
                        } else if (!_isLoading) {
                          _sendMessage();
                        }
                      },
                      decoration: InputDecoration(
                        hintText: _isListening ? _s.listeningHint : _s.howCanIHelp,
                        border: InputBorder.none,
                        counterText: '',
                        contentPadding: const EdgeInsets.only(left: 16, right: 8, top: 14, bottom: 14),
                      ),
                    ),
                    if (chatInputLength(_controller.text) >= kChatInputCounterThreshold)
                      Padding(
                        padding: const EdgeInsets.only(right: 8, bottom: 6),
                        child: Align(
                          alignment: Alignment.centerRight,
                          child: Text(
                            '${chatInputLength(_controller.text)} / $kChatInputMaxLength',
                            key: const ValueKey('chatInputCharCount'),
                            style: GoogleFonts.figtree(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: chatInputLength(_controller.text) >= kChatInputMaxLength
                                  ? _pink
                                  : _navy.withValues(alpha: 0.55),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6.0, right: 2.0),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Tooltip(
                    message: _isListening ? _s.stopVoiceInput : _s.askWithVoice,
                    child: GestureDetector(
                      onTap: _toggleVoiceInput,
                      child: AnimatedBuilder(
                        animation: _pulseController,
                        builder: (context, child) {
                          final scale = _isListening ? (0.92 + (_wobbleAnimation.value - 0.7) * 0.2) : 1.0;
                          return Transform.scale(scale: scale, child: child);
                        },
                        child: Container(
                          width: 40,
                          height: 40,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _isListening ? _pink : Colors.white,
                            border: Border.all(
                              color: _isListening ? _pink : _navy.withValues(alpha: 0.35),
                              width: 1.5,
                            ),
                          ),
                          child: Icon(
                            _isListening ? Icons.mic : Icons.mic_none,
                            color: _isListening ? Colors.white : _navy,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 6.0, right: 4.0, left: 4.0),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTapDown: (_) => setState(() => _isButtonTapped = true),
                    onTapUp: (_) => setState(() => _isButtonTapped = false),
                    onTapCancel: () => setState(() => _isButtonTapped = false),
                    onTap: _onComposerPrimaryTap,
                    child: AnimatedScale(
                      scale: _isButtonTapped ? 1.3 : (_controller.text.isNotEmpty || _isLoading ? 1.15 : 1.0),
                      duration: const Duration(milliseconds: 150),
                      curve: Curves.easeOutBack,
                      child: Container(
                        width: 40,
                        height: 40,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: LinearGradient(colors: [_pink, _navy]),
                          boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 4, offset: Offset(0, 2))],
                        ),
                        child: Icon(_isLoading ? Icons.stop : Icons.arrow_upward,
                            color: Colors.white, size: _isLoading ? 22 : 18),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildNavButton(
    String label,
    VoidCallback onTap, {
    Color textColor = Colors.black,
    double horizontalPadding = 10.0,
  }) {
    bool isHovered = false;
    return StatefulBuilder(
      builder: (context, setState) => MouseRegion(
        onEnter: (_) => setState(() => isHovered = true),
        onExit: (_) => setState(() => isHovered = false),
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          onTap: onTap,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Padding(
                  padding: const EdgeInsets.only(bottom: 6.0),
                  child: Text(
                    label.toUpperCase(),
                    style: TextStyle(
                      fontFamily: 'Times New Roman',
                      color: textColor,
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                Positioned(
                  bottom: 0, left: 0, right: 0,
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                      height: 2,
                      width: isHovered ? 200 : 0,
                      color: _gold,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildResponseSourcesDropdown(List<String> sources, {required bool isMobile}) {
    return ResponseSourcesDropdown(
      sources: sources,
      isMobile: isMobile,
      title: _s.sermonSourcesCount(sources.length),
      onSourceTap: _launchSermonDoc,
    );
  }

  Widget _buildSermonLink(String sermonTitle) {
    return SermonSourceLink(
      key: ValueKey(sermonTitle),
      title: sermonTitle,
      onTap: () => _launchSermonDoc(sermonTitle),
    );
  }

}