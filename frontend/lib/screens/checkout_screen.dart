import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_application_1/controllers/auth_controller.dart';
import 'package:flutter_application_1/services/api_service.dart';
import 'package:flutter_application_1/services/auth_service.dart';
import 'package:flutter_application_1/widgets/stripe_embedded_checkout.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:provider/provider.dart';

const _navy = Color(0xFF1B264F);
const _gold = Color(0xFFD4AF37);
const _pink = Color(0xFFa1375a);

enum BillingPeriod { monthly, yearly }

const premiumMonthlyPriceDollars = 15;
const premiumYearlyPriceDollars = 150;

/// Discount vs twelve monthly payments, rounded to the nearest percent.
int yearlyBillingDiscountPercent({
  int monthlyDollars = premiumMonthlyPriceDollars,
  int yearlyDollars = premiumYearlyPriceDollars,
}) {
  final billedMonthly = monthlyDollars * 12;
  if (billedMonthly <= 0) return 0;
  return (((billedMonthly - yearlyDollars) * 100) / billedMonthly).round();
}

String yearlyBillingDiscountLabel() =>
    'Save ${yearlyBillingDiscountPercent()}%';

String yearlyBillingDiscountVsMonthlyLabel() =>
    '${yearlyBillingDiscountLabel()} vs monthly';

String subscriptionConsentLabel(BillingPeriod period) => period == BillingPeriod.yearly
    ? 'I acknowledge I am subscribing to a yearly Premium plan (\$150/year) that renews until I cancel.'
    : 'I acknowledge I am subscribing to a monthly Premium plan (\$15/month) that renews until I cancel.';

/// Shown on real monthly checkout. The code itself is entered in Stripe.
String? monthlyPromoCheckoutHint(BillingPeriod period) {
  if (period != BillingPeriod.monthly) return null;
  return 'Have a promo code? Enter it in the Stripe form. '
      'A code can make the first charge \$0. '
      'The plan then renews at \$15/month until you cancel.';
}

/// Required acknowledgment shown before monthly/yearly checkout can proceed.
class SubscriptionConsentCheckbox extends StatelessWidget {
  const SubscriptionConsentCheckbox({
    super.key,
    required this.billingPeriod,
    required this.value,
    required this.onChanged,
  });

  final BillingPeriod billingPeriod;
  final bool value;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: CheckboxListTile(
        value: value,
        onChanged: onChanged,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        activeColor: _navy,
        title: Text(
          subscriptionConsentLabel(billingPeriod),
          style: GoogleFonts.figtree(
            fontSize: 13,
            color: _navy,
            height: 1.35,
          ),
        ),
      ),
    );
  }
}

/// Premium checkout.
///
/// Real path: Stripe Embedded Checkout when keys are configured.
/// TEMPORARY path: visual-only payment form that gifts Premium via
/// `/api/billing/mock-activate/` — card fields never leave the device.
/// Remove mock UI + endpoint once Stripe credentials are live
/// (`BILLING_MOCK_CHECKOUT=false`).
class CheckoutScreen extends StatefulWidget {
  const CheckoutScreen({
    super.key,
    this.billingPeriod = BillingPeriod.monthly,
    @visibleForTesting this.forceMockCheckout = false,
  });

  final BillingPeriod billingPeriod;

  /// Skip billing config and show mock checkout (widget tests).
  @visibleForTesting
  final bool forceMockCheckout;

  @override
  State<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<CheckoutScreen> {
  final _api = ApiService();

  bool _loadingConfig = true;
  bool _startingCheckout = false;
  bool _stripeConfigured = false;
  bool _mockCheckout = false;
  String? _error;
  String? _publishableKey;
  String? _clientSecret;
  String? _sessionId;
  bool _confirmingPurchase = false;
  bool _purchaseHandled = false;
  Timer? _statusPollTimer;

  String get _priceLabel =>
      widget.billingPeriod == BillingPeriod.monthly ? '\$15.00' : '\$150.00';

  String get _pricePeriod =>
      widget.billingPeriod == BillingPeriod.monthly ? '/ month' : '/ year';

  String get _periodApiValue =>
      widget.billingPeriod == BillingPeriod.monthly ? 'monthly' : 'yearly';

  String get _planSummary {
    final price = '$_priceLabel $_pricePeriod';
    if (widget.billingPeriod != BillingPeriod.yearly) return price;
    return '$price · ${yearlyBillingDiscountLabel()}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final auth = context.read<AuthController>();
      _api.setAccessToken(auth.token);
      if (widget.forceMockCheckout) {
        setState(() {
          _loadingConfig = false;
          _mockCheckout = true;
          _stripeConfigured = false;
        });
        return;
      }
      _loadConfigAndStart();
    });
  }

  @override
  void dispose() {
    _stopStatusPolling();
    super.dispose();
  }

  void _stopStatusPolling() {
    _statusPollTimer?.cancel();
    _statusPollTimer = null;
  }

  void _startStatusPolling() {
    _stopStatusPolling();
    // Stripe's onComplete / return_url often miss on Flutter web (especially with
    // the body overlay). Poll session-status so Premium still syncs after pay.
    _statusPollTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      unawaited(_pollSessionStatus());
    });
  }

  Future<void> _pollSessionStatus() async {
    if (!mounted || _purchaseHandled || _confirmingPurchase) return;
    final sessionId = _sessionId;
    if (sessionId == null || sessionId.isEmpty) return;
    try {
      final auth = context.read<AuthController>();
      _api.setAccessToken(auth.token);
      final status = await _api.getCheckoutSessionStatus(sessionId);
      final userJson = status['user'];
      if (userJson is Map<String, dynamic>) {
        await auth.applyUser(AuthUser.fromJson(userJson));
      }
      if (status['status'] == 'complete' ||
          auth.hasPremiumAccess ||
          auth.needsEmailVerification ||
          auth.isPremium) {
        await _handlePurchaseSuccess();
      }
    } catch (_) {
      // Keep polling; transient API blips are common right after payment.
    }
  }

  Future<void> _handlePurchaseSuccess() async {
    if (!mounted || _purchaseHandled) return;
    _purchaseHandled = true;
    _stopStatusPolling();
    if (mounted) setState(() => _confirmingPurchase = true);
    final complete = await _confirmSessionIfNeeded();
    if (!mounted) return;
    if (!complete) {
      _purchaseHandled = false;
      if (mounted) setState(() => _confirmingPurchase = false);
      _startStatusPolling();
      return;
    }
    await _returnToChatbot();
  }

  Future<void> _loadConfigAndStart() async {
    setState(() {
      _loadingConfig = true;
      _error = null;
    });
    try {
      final config = await _api.getBillingConfig();
      final configured = config['configured'] == true;
      final mock = config['mock_checkout'] == true;
      final pk = (config['publishable_key'] as String?) ?? '';
      if (!mounted) return;
      setState(() {
        _stripeConfigured = configured && pk.isNotEmpty && !mock;
        _mockCheckout = mock;
        _publishableKey = pk;
        _loadingConfig = false;
      });
      if (_stripeConfigured) {
        await _startCheckoutSession();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingConfig = false;
        _error = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      });
    }
  }

  Future<void> _startCheckoutSession() async {
    setState(() {
      _startingCheckout = true;
      _error = null;
      _clientSecret = null;
    });
    try {
      final auth = context.read<AuthController>();
      _api.setAccessToken(auth.token);
      final session = await _api.createCheckoutSession(billingPeriod: _periodApiValue);
      if (!mounted) return;
      setState(() {
        _clientSecret = session['client_secret'] as String?;
        _sessionId = session['session_id'] as String?;
        _publishableKey =
            (session['publishable_key'] as String?)?.isNotEmpty == true
                ? session['publishable_key'] as String
                : _publishableKey;
        _startingCheckout = false;
        _purchaseHandled = false;
      });
      if (_sessionId != null && _sessionId!.isNotEmpty) {
        _startStatusPolling();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _startingCheckout = false;
        _error = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      });
    }
  }

  Future<void> _returnToChatbot() async {
    if (!mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  Future<bool> _confirmSessionIfNeeded() async {
    final sessionId = _sessionId;
    if (sessionId == null || sessionId.isEmpty) return false;
    Object? lastError;
    for (var attempt = 0; attempt < 6; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 400 * attempt));
      }
      try {
        final auth = context.read<AuthController>();
        _api.setAccessToken(auth.token);
        final status = await _api.getCheckoutSessionStatus(sessionId);
        final userJson = status['user'];
        if (userJson is Map<String, dynamic>) {
          await auth.applyUser(AuthUser.fromJson(userJson));
        } else {
          await auth.refreshMe();
        }
        if (status['status'] == 'complete' ||
            auth.hasPremiumAccess ||
            auth.needsEmailVerification ||
            auth.isPremium) {
          return true;
        }
      } catch (e) {
        lastError = e;
      }
    }
    if (!mounted) return false;
    try {
      await context.read<AuthController>().refreshMe();
      final refreshed = context.read<AuthController>();
      if (refreshed.hasPremiumAccess ||
          refreshed.needsEmailVerification ||
          refreshed.isPremium) {
        return true;
      }
    } catch (_) {}
    // Fallback: payment may have completed in Stripe even if this session
    // status poll raced; sync any active Stripe subscription onto the profile.
    try {
      final auth = context.read<AuthController>();
      _api.setAccessToken(auth.token);
      final sync = await _api.syncSubscription();
      final userJson = sync['user'];
      if (userJson is Map<String, dynamic>) {
        await auth.applyUser(AuthUser.fromJson(userJson));
      }
      if (sync['synced'] == true ||
          auth.hasPremiumAccess ||
          auth.needsEmailVerification ||
          auth.isPremium) {
        return true;
      }
    } catch (e) {
      lastError ??= e;
    }
    if (lastError != null && mounted) {
      setState(() {
        _error =
            'Payment may have succeeded, but Premium status did not refresh. '
            'Open Subscriptions or sign out/in to retry. '
            '(${lastError.toString().replaceFirst(RegExp(r'^Exception:\s*'), '')})';
      });
    }
    return false;
  }

  Future<void> _onStripeCheckoutComplete() async {
    await _handlePurchaseSuccess();
  }

  Future<void> _onMockCheckoutSuccess(AuthUser user) async {
    await context.read<AuthController>().applyUser(user);
    if (!mounted) return;
    await _returnToChatbot();
  }

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    final auth = context.watch<AuthController>();
    final promoHint = _mockCheckout
        ? null
        : monthlyPromoCheckoutHint(widget.billingPeriod);

    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        elevation: 0,
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back, color: _navy),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: Text(
          'Complete your Premium plan',
          style: GoogleFonts.figtree(
            color: _navy,
            fontWeight: FontWeight.bold,
            fontSize: isMobile ? 18 : 20,
          ),
        ),
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isMobile ? 20 : 32,
                  isMobile ? 12 : 16,
                  isMobile ? 20 : 32,
                  8,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(height: 2, width: 48, color: _gold),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Signed in as ${auth.user?.email ?? 'member'} · '
                      '$_planSummary',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.figtree(
                        fontSize: 13,
                        color: Colors.black54,
                      ),
                    ),
                    if (widget.billingPeriod == BillingPeriod.yearly) ...[
                      const SizedBox(height: 6),
                      Text(
                        yearlyBillingDiscountVsMonthlyLabel(),
                        textAlign: TextAlign.center,
                        style: GoogleFonts.figtree(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: _gold,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Text(
                      _mockCheckout
                          ? 'Enter card details to continue. (Temporary demo checkout — nothing is charged or stored.)'
                          : 'Card and billing fields are provided by Stripe. '
                              'A payment overlay will open — scroll to Confirm.',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.figtree(
                        fontSize: 13,
                        height: 1.4,
                        color: Colors.black54,
                      ),
                    ),
                    if (promoHint != null) ...[
                      const SizedBox(height: 6),
                      Text(
                        promoHint,
                        textAlign: TextAlign.center,
                        style: GoogleFonts.figtree(
                          fontSize: 13,
                          height: 1.4,
                          color: Colors.black54,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    isMobile ? 12 : 24,
                    0,
                    isMobile ? 12 : 24,
                    isMobile ? 12 : 20,
                  ),
                  child: LayoutBuilder(
                    builder: (context, box) {
                      final stripeHeight = box.maxHeight.clamp(640.0, 1600.0);
                      if (_loadingConfig || _startingCheckout) {
                        return const Center(
                          child: CircularProgressIndicator(color: _navy),
                        );
                      }
                      if (_error != null && !_mockCheckout) {
                        return ListView(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Colors.red.shade50,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.red.shade200),
                              ),
                              child: Text(
                                _error!,
                                style: GoogleFonts.figtree(
                                  color: Colors.red.shade800,
                                ),
                              ),
                            ),
                            const SizedBox(height: 12),
                            OutlinedButton(
                              onPressed: _loadConfigAndStart,
                              child: const Text('Try again'),
                            ),
                          ],
                        );
                      }
                      if (_mockCheckout) {
                        return SingleChildScrollView(
                          child: _MockCheckoutForm(
                            billingPeriod: _periodApiValue,
                            priceLabel: '$_priceLabel $_pricePeriod',
                            onSuccess: _onMockCheckoutSuccess,
                          ),
                        );
                      }
                      if (_stripeConfigured &&
                          _publishableKey != null &&
                          _clientSecret != null) {
                        return StripeEmbeddedCheckout(
                          publishableKey: _publishableKey!,
                          clientSecret: _clientSecret!,
                          height: stripeHeight,
                          onComplete: _onStripeCheckoutComplete,
                        );
                      }
                      return const SingleChildScrollView(child: _SetupHint());
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// TEMPORARY visual checkout — card values stay in memory only and are cleared
/// on submit. Delete this widget when Stripe Embedded Checkout is live.
class _MockCheckoutForm extends StatefulWidget {
  const _MockCheckoutForm({
    required this.billingPeriod,
    required this.priceLabel,
    required this.onSuccess,
  });

  final String billingPeriod;
  final String priceLabel;
  final Future<void> Function(AuthUser user) onSuccess;

  @override
  State<_MockCheckoutForm> createState() => _MockCheckoutFormState();
}

class _MockCheckoutFormState extends State<_MockCheckoutForm> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _cardController = TextEditingController();
  final _expiryController = TextEditingController();
  final _cvcController = TextEditingController();
  final _zipController = TextEditingController();
  final _api = ApiService();

  bool _submitting = false;
  bool _acknowledged = false;
  String? _error;

  @override
  void dispose() {
    _wipeSensitiveFields();
    _nameController.dispose();
    _cardController.dispose();
    _expiryController.dispose();
    _cvcController.dispose();
    _zipController.dispose();
    super.dispose();
  }

  void _wipeSensitiveFields() {
    // Never persist — clear local controllers so typed values cannot linger.
    _nameController.clear();
    _cardController.clear();
    _expiryController.clear();
    _cvcController.clear();
    _zipController.clear();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _submitting = true;
      _error = null;
    });

    // Wipe card fields before the network call so values never leave this widget.
    _wipeSensitiveFields();

    try {
      final auth = context.read<AuthController>();
      _api.setAccessToken(auth.token);
      final result = await _api.mockActivatePremium(billingPeriod: widget.billingPeriod);
      final userJson = result['user'];
      if (userJson is! Map<String, dynamic>) {
        throw Exception('Unexpected response from mock checkout.');
      }
      final user = AuthUser.fromJson(userJson);
      if (!mounted) return;
      await widget.onSuccess(user);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = e.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
      });
    }
  }

  InputDecoration _decoration(String label, {String? hint}) => InputDecoration(
        labelText: label,
        hintText: hint,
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

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F7F4),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _gold.withValues(alpha: 0.45)),
      ),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.lock_outline, size: 16, color: _navy),
                const SizedBox(width: 6),
                Text(
                  'Secure checkout',
                  style: GoogleFonts.figtree(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _navy,
                  ),
                ),
                const Spacer(),
                Text(
                  widget.priceLabel,
                  style: GoogleFonts.figtree(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: _navy,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _nameController,
              textCapitalization: TextCapitalization.words,
              textInputAction: TextInputAction.next,
              decoration: _decoration('Name on card'),
              validator: (v) =>
                  (v == null || v.trim().isEmpty) ? 'Enter the name on the card' : null,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _cardController,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.next,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(19),
                _CardNumberFormatter(),
              ],
              decoration: _decoration('Card number', hint: 'ACCT-000015'),
              validator: (v) {
                final digits = (v ?? '').replaceAll(' ', '');
                if (digits.length < 13) return 'Enter a valid card number';
                return null;
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _expiryController,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                      _ExpiryFormatter(),
                    ],
                    decoration: _decoration('Expiry', hint: 'MM/YY'),
                    validator: (v) {
                      if (v == null || !RegExp(r'^\d{2}/\d{2}$').hasMatch(v)) {
                        return 'MM/YY';
                      }
                      return null;
                    },
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _cvcController,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.next,
                    obscureText: true,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(4),
                    ],
                    decoration: _decoration('CVC', hint: '123'),
                    validator: (v) =>
                        (v == null || v.length < 3) ? 'Invalid' : null,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextFormField(
                    controller: _zipController,
                    keyboardType: TextInputType.text,
                    textInputAction: TextInputAction.done,
                    inputFormatters: [LengthLimitingTextInputFormatter(10)],
                    decoration: _decoration('ZIP'),
                    validator: (v) =>
                        (v == null || v.trim().length < 3) ? 'Required' : null,
                  ),
                ),
              ],
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(
                _error!,
                style: GoogleFonts.figtree(color: Colors.red.shade800, fontSize: 13),
              ),
            ],
            const SizedBox(height: 16),
            SubscriptionConsentCheckbox(
              billingPeriod: widget.billingPeriod == 'yearly'
                  ? BillingPeriod.yearly
                  : BillingPeriod.monthly,
              value: _acknowledged,
              onChanged: (checked) =>
                  setState(() => _acknowledged = checked ?? false),
            ),
            const SizedBox(height: 12),
            FilledButton(
              onPressed: (_submitting || !_acknowledged) ? null : _submit,
              style: FilledButton.styleFrom(
                backgroundColor: _navy,
                foregroundColor: Colors.white,
                disabledBackgroundColor: _navy.withValues(alpha: 0.35),
                padding: const EdgeInsets.symmetric(vertical: 16),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _submitting
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : Text(
                      'Subscribe · ${widget.priceLabel}',
                      style: GoogleFonts.figtree(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
            ),
            const SizedBox(height: 10),
            Text(
              'Demo mode: payment fields are not stored or charged.',
              textAlign: TextAlign.center,
              style: GoogleFonts.figtree(fontSize: 11, color: Colors.black45),
            ),
          ],
        ),
      ),
    );
  }
}

class _CardNumberFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i > 0 && i % 4 == 0) buf.write(' ');
      buf.write(digits[i]);
    }
    final formatted = buf.toString();
    return TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }
}

class _ExpiryFormatter extends TextInputFormatter {
  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final digits = newValue.text.replaceAll(RegExp(r'\D'), '');
    var text = digits;
    if (digits.length >= 3) {
      text = '${digits.substring(0, 2)}/${digits.substring(2)}';
    } else if (digits.length >= 1 && oldValue.text.length < newValue.text.length && digits.length == 2) {
      text = '$digits/';
    }
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}

class _SetupHint extends StatelessWidget {
  const _SetupHint();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFFF8F7F4),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _gold.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Connect Stripe to enable checkout',
            style: GoogleFonts.figtree(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: _navy,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'Add these to tokens.env (or config.env), then restart the server:\n\n'
            'STRIPE_SECRET_KEY=sk_test_...\n'
            'STRIPE_PUBLISHABLE_KEY=pk_test_...\n'
            'STRIPE_WEBHOOK_SECRET=whsec_...\n'
            'PUBLIC_APP_URL=https://your-public-url\n'
            'BILLING_MOCK_CHECKOUT=false\n\n'
            'Webhook endpoint: POST /api/billing/webhook/',
            style: GoogleFonts.figtree(
              fontSize: 13,
              height: 1.45,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    );
  }
}
