import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../../backend/account.dart';
import '../../backend/backend.dart';
import '../../core/local_store.dart';
import '../../theme/app_theme.dart';
import '../../theme/motion.dart';
import 'route_hero.dart';

/// Sign in or create an account. Optional: the app works signed out, this
/// just adds backup of trips and SOS contacts, and posting reports.
///
/// Layout: an animated route scene on top, and a card that slides up over
/// it with the form. After a first sign-in it hands over to the welcome
/// tour instead of closing.
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.reason});

  /// Replaces the subtitle, e.g. "Sign in to post a signal report."
  final String? reason;

  @override
  ConsumerState<SignInScreen> createState() => _SignInScreenState();
}

enum _Mode { signIn, signUp, checkEmail }

class _SignInScreenState extends ConsumerState<SignInScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  var _mode = _Mode.signIn;
  var _busy = false;
  var _hidePassword = true;
  var _left = false;
  String? _error;

  String? get _redirect => kIsWeb ? null : authRedirectUrl;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  /// Signed in: show the tour the first time, otherwise just close.
  void _finish(Account account) {
    if (_left || !mounted) return;
    _left = true;
    // Everyone sees the tour on their first launch now, so only show it
    // here if this phone somehow skipped it; otherwise just note it on the
    // new account and carry on with what they were doing.
    final seenHere = ref.read(localStoreProvider).tourSeen();
    if (!account.onboarded && !seenHere) {
      context.pushReplacement('/welcome');
      return;
    }
    if (!account.onboarded) {
      ref.read(authRepositoryProvider)?.markOnboarded().catchError((_) {});
    }
    if (context.canPop()) {
      context.pop(true);
    }
  }

  Future<void> _go(Future<void> Function(AuthRepository auth) action) async {
    final auth = ref.read(authRepositoryProvider);
    if (auth == null) {
      setState(() => _error = 'Accounts are off in demo mode.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action(auth);
    } on AuthException catch (e) {
      if (mounted) setState(() => _error = _friendly(e.message));
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = "Couldn't reach the server. Check your connection.",
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _friendly(String message) {
    final m = message.toLowerCase();
    if (m.contains('invalid login')) return 'Wrong email or password.';
    if (m.contains('already registered')) {
      return 'There\'s already an account with this email. Sign in instead.';
    }
    if (m.contains('not confirmed')) {
      return 'Confirm your email first. Check your inbox for our link.';
    }
    if (m.contains('provider is not enabled')) {
      return 'Google sign-in isn\'t switched on yet. Use email for now.';
    }
    return message;
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    if (!_form.currentState!.validate()) return;
    await _go((auth) async {
      if (_mode == _Mode.signUp) {
        final signedIn = await auth.signUpWithEmail(
          email: _email.text,
          password: _password.text,
          name: _name.text,
          redirectTo: _redirect,
        );
        if (!signedIn && mounted) setState(() => _mode = _Mode.checkEmail);
      } else {
        await auth.signInWithEmail(
          email: _email.text,
          password: _password.text,
        );
      }
      // Closing happens in the account listener below.
    });
  }

  /// Sends the confirmation link again. True if it went out.
  Future<bool> _resend() async {
    var sent = false;
    await _go((auth) async {
      await auth.resendConfirmation(email: _email.text, redirectTo: _redirect);
      sent = true;
    });
    return sent;
  }

  Future<void> _google() =>
      _go((auth) => auth.signInWithGoogle(redirectTo: _redirect));

  Future<void> _forgot() async {
    if (!_email.text.contains('@')) {
      setState(() => _error = 'Type your email above first.');
      return;
    }
    await _go((auth) async {
      await auth.resetPassword(_email.text, redirectTo: _redirect);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Reset link sent. Check your inbox.')),
        );
      }
    });
  }

  void _switch(_Mode to) => setState(() {
    _error = null;
    _mode = to;
  });

  @override
  Widget build(BuildContext context) {
    // Email sign-in, or Google coming back through the deep link.
    ref.listen(currentAccountProvider, (_, next) {
      if (next != null) _finish(next);
    });

    final pal = context.palette;
    final media = MediaQuery.of(context);
    final heroHeight = (media.size.height * 0.38).clamp(260.0, 380.0);

    return Scaffold(
      backgroundColor: pal.ink,
      body: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: heroHeight + 40,
            child: const RouteHero(),
          ),
          SingleChildScrollView(
            child: Column(
              children: [
                SizedBox(
                  height: heroHeight,
                  child: _HeroCopy(
                    topInset: media.padding.top,
                    onClose: () => context.pop(false),
                  ),
                ),
                Container(
                      width: double.infinity,
                      constraints: BoxConstraints(
                        minHeight: media.size.height - heroHeight,
                      ),
                      decoration: BoxDecoration(
                        color: pal.ink,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(28),
                        ),
                      ),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 480),
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(
                              20,
                              24,
                              20,
                              24 + media.padding.bottom,
                            ),
                            child: AnimatedSwitcher(
                              duration: Motion.standard,
                              child: _mode == _Mode.checkEmail
                                  ? _CheckEmail(
                                      key: const ValueKey('check'),
                                      email: _email.text.trim(),
                                      onBack: () => _switch(_Mode.signIn),
                                      onResend: _resend,
                                    )
                                  : _formBody(context, pal),
                            ),
                          ),
                        ),
                      ),
                    )
                    .animate()
                    .slideY(
                      begin: 0.08,
                      end: 0,
                      duration: 520.ms,
                      curve: Motion.enter,
                    )
                    .fadeIn(duration: 360.ms),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _formBody(BuildContext context, SignalPalette pal) {
    final signUp = _mode == _Mode.signUp;
    return Form(
      key: _form,
      child: Column(
        key: const ValueKey('form'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _ModeSwitch(
            signUp: signUp,
            onChanged: (up) => _switch(up ? _Mode.signUp : _Mode.signIn),
          ),
          const SizedBox(height: 20),
          if (widget.reason != null) ...[
            _ReasonLine(text: widget.reason!),
            const SizedBox(height: 16),
          ],
          _GoogleButton(onTap: _busy ? null : _google),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(child: Divider(color: pal.border)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'or with email',
                  style: TextStyle(color: pal.muted, fontSize: 13),
                ),
              ),
              Expanded(child: Divider(color: pal.border)),
            ],
          ),
          const SizedBox(height: 18),
          AnimatedSize(
            duration: Motion.standard,
            curve: Motion.enter,
            alignment: Alignment.topCenter,
            child: signUp
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _Field(
                      controller: _name,
                      label: 'Your name',
                      icon: PhosphorIconsRegular.userCircle,
                      capitalization: TextCapitalization.words,
                      autofill: AutofillHints.name,
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          _Field(
            controller: _email,
            label: 'Email',
            icon: PhosphorIconsRegular.envelope,
            keyboard: TextInputType.emailAddress,
            autofill: AutofillHints.email,
            validator: (v) =>
                v != null && RegExp(r'^\S+@\S+\.\S+$').hasMatch(v.trim())
                ? null
                : 'Enter a valid email.',
          ),
          const SizedBox(height: 12),
          _Field(
            controller: _password,
            label: 'Password',
            icon: PhosphorIconsRegular.lockSimple,
            obscure: _hidePassword,
            done: true,
            onSubmitted: _submit,
            autofill: signUp
                ? AutofillHints.newPassword
                : AutofillHints.password,
            helper: signUp ? 'At least 6 characters' : null,
            suffix: IconButton(
              tooltip: _hidePassword ? 'Show password' : 'Hide password',
              icon: Icon(
                _hidePassword
                    ? PhosphorIconsRegular.eye
                    : PhosphorIconsRegular.eyeSlash,
                size: 20,
              ),
              onPressed: () => setState(() => _hidePassword = !_hidePassword),
            ),
            validator: (v) =>
                (v ?? '').length >= 6 ? null : 'Use at least 6 characters.',
          ),
          if (!signUp)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _busy ? null : _forgot,
                child: const Text('Forgot password?'),
              ),
            )
          else
            const SizedBox(height: 16),
          if (_error != null) ...[
            _ErrorLine(text: _error!)
                .animate()
                .fadeIn()
                .shakeX(hz: 4, amount: 3),
            const SizedBox(height: 12),
          ],
          _PrimaryButton(
            label: signUp ? 'Create account' : 'Sign in',
            busy: _busy,
            onTap: _busy ? null : _submit,
          ),
          const SizedBox(height: 20),
          _Promise(pal: pal),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Pieces
// ---------------------------------------------------------------------------

/// Brand, headline and close button over the animated scene.
class _HeroCopy extends StatelessWidget {
  const _HeroCopy({required this.topInset, required this.onClose});

  final double topInset;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(20, topInset + 8, 20, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  PhosphorIconsFill.cellSignalHigh,
                  size: 18,
                  color: Color(0xFF1F5BD6),
                ),
              ),
              const SizedBox(width: 10),
              const Text(
                'SignalSafe',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: onClose,
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  backgroundColor: Colors.white.withValues(alpha: 0.14),
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  minimumSize: const Size(0, 40),
                  shape: const StadiumBorder(),
                  // Button text styles replace the theme font, so name it.
                  textStyle: const TextStyle(
                    fontFamily: dmSans,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                child: const Text('Not now'),
              ),
            ],
          ),
          const Spacer(),
          Flexible(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.bottomLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                        'Never drive into\na dead zone blind.',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 30,
                          height: 1.1,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.8,
                        ),
                      )
                      .animate()
                      .fadeIn(delay: 250.ms, duration: 500.ms)
                      .slideY(begin: 0.2, end: 0, curve: Motion.enter),
                  const SizedBox(height: 8),
                  Text(
                    'Signal along every road, before you leave.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.78),
                      fontSize: 15,
                    ),
                  ).animate().fadeIn(delay: 400.ms, duration: 500.ms),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Sign in | Create account, with a sliding white thumb.
class _ModeSwitch extends StatelessWidget {
  const _ModeSwitch({required this.signUp, required this.onChanged});

  final bool signUp;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    Widget tab(String label, bool up) => Expanded(
      child: Semantics(
        button: true,
        selected: signUp == up,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onChanged(up),
          child: Center(
            child: AnimatedDefaultTextStyle(
              duration: Motion.quick,
              // Replaces the inherited style outright, so name the font.
              style: TextStyle(
                fontFamily: dmSans,
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: signUp == up ? pal.text : pal.muted,
              ),
              child: Text(label),
            ),
          ),
        ),
      ),
    );

    return Container(
      height: 48,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: dark ? pal.elevated : const Color(0xFFE8ECF3),
        borderRadius: BorderRadius.circular(24),
      ),
      child: Stack(
        children: [
          AnimatedAlign(
            duration: Motion.standard,
            curve: Motion.enter,
            alignment: signUp ? Alignment.centerRight : Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: 0.5,
              heightFactor: 1,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: dark ? pal.surface : Colors.white,
                  borderRadius: BorderRadius.circular(20),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Row(children: [tab('Sign in', false), tab('Create account', true)]),
        ],
      ),
    );
  }
}

class _ReasonLine extends StatelessWidget {
  const _ReasonLine({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: pal.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            PhosphorIconsRegular.lockSimple,
            size: 18,
            color: pal.onSecondaryContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: pal.onSecondaryContainer,
                fontSize: 13,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GoogleButton extends StatelessWidget {
  const _GoogleButton({required this.onTap});
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        minimumSize: const Size.fromHeight(54),
        foregroundColor: pal.text,
        backgroundColor: pal.surface,
        side: BorderSide(color: pal.border),
        shape: const StadiumBorder(),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // Google's four colours, drawn as a simple ring with a bar.
          const SizedBox(width: 20, height: 20, child: _GoogleG()),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              'Continue with Google',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: pal.text,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GoogleG extends StatelessWidget {
  const _GoogleG();

  @override
  Widget build(BuildContext context) => CustomPaint(painter: _GPainter());
}

class _GPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final r = size.width / 2;
    final c = Offset(r, r);
    final rect = Rect.fromCircle(center: c, radius: r - 2);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.6;
    const quarter = 3.14159 / 2;
    // Blue (right, from the bar up), green (bottom), yellow (left-bottom),
    // red (top).
    canvas.drawArc(
      rect,
      -0.1,
      -0.75,
      false,
      p..color = const Color(0xFF4285F4),
    );
    canvas.drawArc(
      rect,
      0,
      quarter * 1.1,
      false,
      p..color = const Color(0xFF34A853),
    );
    canvas.drawArc(
      rect,
      quarter * 1.1,
      quarter * 0.9,
      false,
      p..color = const Color(0xFFFBBC05),
    );
    canvas.drawArc(
      rect,
      quarter * 2,
      quarter * 1.45,
      false,
      p..color = const Color(0xFFEA4335),
    );
    canvas.drawLine(
      c,
      Offset(size.width - 2, r),
      Paint()
        ..color = const Color(0xFF4285F4)
        ..strokeWidth = 3.6,
    );
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _Field extends StatelessWidget {
  const _Field({
    required this.controller,
    required this.label,
    required this.icon,
    this.keyboard,
    this.capitalization = TextCapitalization.none,
    this.autofill,
    this.obscure = false,
    this.done = false,
    this.onSubmitted,
    this.helper,
    this.suffix,
    this.validator,
  });

  final TextEditingController controller;
  final String label;
  final IconData icon;
  final TextInputType? keyboard;
  final TextCapitalization capitalization;
  final String? autofill;
  final bool obscure;
  final bool done;
  final VoidCallback? onSubmitted;
  final String? helper;
  final Widget? suffix;
  final FormFieldValidator<String>? validator;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    final dark = Theme.of(context).brightness == Brightness.dark;
    OutlineInputBorder border(Color c, [double w = 1]) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(16),
      borderSide: BorderSide(color: c, width: w),
    );
    return TextFormField(
      controller: controller,
      keyboardType: keyboard,
      textCapitalization: capitalization,
      obscureText: obscure,
      textInputAction: done ? TextInputAction.done : TextInputAction.next,
      onFieldSubmitted: (_) => onSubmitted?.call(),
      autofillHints: autofill == null ? null : [autofill!],
      validator: validator,
      style: TextStyle(fontSize: 15, color: pal.text),
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        filled: true,
        fillColor: dark ? pal.surface : Colors.white,
        prefixIcon: Icon(icon, size: 20, color: pal.muted),
        suffixIcon: suffix,
        contentPadding: const EdgeInsets.symmetric(vertical: 18),
        border: border(pal.border),
        enabledBorder: border(pal.border),
        focusedBorder: border(pal.beacon, 2),
        errorBorder: border(pal.sos),
        focusedErrorBorder: border(pal.sos, 2),
      ),
    );
  }
}

class _PrimaryButton extends StatelessWidget {
  const _PrimaryButton({
    required this.label,
    required this.busy,
    required this.onTap,
  });

  final String label;
  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: pal.beacon.withValues(alpha: 0.35),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(54),
          shape: const StadiumBorder(),
          backgroundColor: pal.beacon,
          disabledBackgroundColor: pal.beacon.withValues(alpha: 0.6),
          textStyle: const TextStyle(
            fontFamily: dmSans,
            fontSize: 16,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: AnimatedSwitcher(
          duration: Motion.quick,
          child: busy
              ? const SizedBox(
                  key: ValueKey('busy'),
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              : Row(
                  key: ValueKey(label),
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(label),
                    const SizedBox(width: 8),
                    const Icon(PhosphorIconsBold.arrowRight, size: 18),
                  ],
                ),
        ),
      ),
    );
  }
}

/// Three small promises, so people know what an account is for.
class _Promise extends StatelessWidget {
  const _Promise({required this.pal});
  final SignalPalette pal;

  @override
  Widget build(BuildContext context) {
    Widget item(IconData icon, String text) => Expanded(
      child: Column(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: pal.secondaryContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 17, color: pal.beacon),
          ),
          const SizedBox(height: 6),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 11.5, height: 1.3, color: pal.muted),
          ),
        ],
      ),
    );
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            item(
              PhosphorIconsRegular.cloudCheck,
              'Trips and contacts\nbacked up',
            ),
            item(
              PhosphorIconsRegular.usersThree,
              'Post and vote on\nsignal reports',
            ),
            item(
              PhosphorIconsRegular.phoneCall,
              'SOS works even\nwhen signed out',
            ),
          ],
        ),
      ],
    );
  }
}

class _ErrorLine extends StatelessWidget {
  const _ErrorLine({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: pal.errorContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          Icon(
            PhosphorIconsRegular.warningCircle,
            size: 18,
            color: pal.onErrorContainer,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(color: pal.onErrorContainer, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}

class _CheckEmail extends StatefulWidget {
  const _CheckEmail({
    super.key,
    required this.email,
    required this.onBack,
    required this.onResend,
  });
  final String email;
  final VoidCallback onBack;

  /// Sends the link again; true if it went out.
  final Future<bool> Function() onResend;

  @override
  State<_CheckEmail> createState() => _CheckEmailState();
}

class _CheckEmailState extends State<_CheckEmail> {
  /// Seconds until another resend is allowed (Supabase allows one a minute).
  int _wait = 0;
  bool _sending = false;
  Timer? _tick;

  Future<void> _resend() async {
    setState(() => _sending = true);
    final sent = await widget.onResend();
    if (!mounted) return;
    setState(() {
      _sending = false;
      if (sent) _wait = 60;
    });
    if (!sent) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("Couldn't send it just now. Try again in a minute."),
        ),
      );
      return;
    }
    _tick?.cancel();
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted || _wait <= 1) {
        t.cancel();
        if (mounted) setState(() => _wait = 0);
        return;
      }
      setState(() => _wait--);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: pal.successContainer,
              shape: BoxShape.circle,
            ),
            child: Icon(
              PhosphorIconsRegular.envelopeOpen,
              size: 28,
              color: pal.onSuccessContainer,
            ),
          ).animate().scale(duration: 400.ms, curve: Curves.easeOutBack),
        ),
        const SizedBox(height: 18),
        Text(
          'Check your inbox',
          style: TextStyle(
            fontSize: 26,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            color: pal.text,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'We sent a confirmation link to ${widget.email}. Open it on this '
          'phone to finish signing up. Not there? Check your spam folder.',
          style: TextStyle(fontSize: 15, height: 1.4, color: pal.muted),
        ),
        const SizedBox(height: 28),
        _PrimaryButton(
          label: 'Back to sign in',
          busy: false,
          onTap: widget.onBack,
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: _wait > 0 || _sending ? null : _resend,
          child: Text(
            _sending
                ? 'Sending…'
                : _wait > 0
                ? 'Sent again. You can resend in $_wait s'
                : 'Resend email',
          ),
        ),
      ],
    );
  }
}
