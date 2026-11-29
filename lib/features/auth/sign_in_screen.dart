import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:phosphor_icons/phosphor_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthException;

import '../../backend/account.dart';
import '../../backend/backend.dart';
import '../../theme/app_theme.dart';
import '../../widgets/hud.dart';
import '../../widgets/pills.dart';

/// Sign in or create an account. Optional: the app works signed out, this
/// just adds backup of trips and SOS contacts, and posting reports.
class SignInScreen extends ConsumerStatefulWidget {
  const SignInScreen({super.key, this.reason});

  /// Shown under the title, e.g. "Sign in to post a report."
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
  String? _error;

  String? get _redirect => kIsWeb ? null : authRedirectUrl;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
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
      setState(() => _error = _friendly(e.message));
    } catch (_) {
      setState(() => _error = "Couldn't reach the server. Check your connection.");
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
    if (!_form.currentState!.validate()) return;
    await _go((auth) async {
      if (_mode == _Mode.signUp) {
        final signedIn = await auth.signUpWithEmail(
          email: _email.text,
          password: _password.text,
          name: _name.text,
          redirectTo: _redirect,
        );
        if (!signedIn) {
          setState(() => _mode = _Mode.checkEmail);
          return;
        }
      } else {
        await auth.signInWithEmail(
          email: _email.text,
          password: _password.text,
        );
      }
      if (mounted) context.pop(true);
    });
  }

  Future<void> _google() => _go(
    (auth) => auth.signInWithGoogle(redirectTo: _redirect),
  );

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

  @override
  Widget build(BuildContext context) {
    // Signed in from somewhere else (like Google coming back)? Close.
    ref.listen(currentAccountProvider, (_, next) {
      if (next != null && mounted && context.canPop()) context.pop(true);
    });

    final pal = context.palette;
    return Scaffold(
      backgroundColor: pal.ink,
      body: SafeArea(
        child: MaxWidthContent(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: CircleAction(
                  icon: PhosphorIconsRegular.x,
                  tooltip: 'Close',
                  onTap: () => context.pop(false),
                ),
              ),
              const SizedBox(height: 20),
              if (_mode == _Mode.checkEmail)
                _CheckEmail(
                  email: _email.text.trim(),
                  onBack: () => setState(() => _mode = _Mode.signIn),
                )
              else
                _formBody(context, pal),
            ],
          ),
        ),
      ),
    );
  }

  Widget _formBody(BuildContext context, SignalPalette pal) {
    final signUp = _mode == _Mode.signUp;
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Mark(color: pal.beacon),
          const SizedBox(height: 20),
          Text(
            signUp ? 'Create your account' : 'Welcome back',
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              letterSpacing: -0.6,
              color: pal.text,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            widget.reason ??
                'Back up your trips and SOS contacts, and share what signal '
                    'is like on the road.',
            style: TextStyle(fontSize: 15, height: 1.4, color: pal.muted),
          ),
          const SizedBox(height: 28),
          OutlinedButton.icon(
            onPressed: _busy ? null : _google,
            icon: const Icon(PhosphorIconsRegular.googleLogo, size: 20),
            label: const Text('Continue with Google'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              foregroundColor: pal.text,
              backgroundColor: pal.surface,
              side: BorderSide(color: pal.border),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: 20),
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
          const SizedBox(height: 20),
          AnimatedSize(
            duration: 220.ms,
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: signUp
                ? Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      controller: _name,
                      textCapitalization: TextCapitalization.words,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.name],
                      decoration: const InputDecoration(
                        labelText: 'Your name',
                        prefixIcon: Icon(PhosphorIconsRegular.userCircle),
                      ),
                    ),
                  )
                : const SizedBox(width: double.infinity),
          ),
          TextFormField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(
              labelText: 'Email',
              prefixIcon: Icon(PhosphorIconsRegular.envelope),
            ),
            validator: (v) => v != null && RegExp(r'^\S+@\S+\.\S+$').hasMatch(v.trim())
                ? null
                : 'Enter a valid email.',
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _password,
            obscureText: _hidePassword,
            textInputAction: TextInputAction.done,
            onFieldSubmitted: (_) => _submit(),
            autofillHints: [
              signUp ? AutofillHints.newPassword : AutofillHints.password,
            ],
            decoration: InputDecoration(
              labelText: 'Password',
              helperText: signUp ? 'At least 6 characters' : null,
              prefixIcon: const Icon(PhosphorIconsRegular.lockSimple),
              suffixIcon: IconButton(
                tooltip: _hidePassword ? 'Show password' : 'Hide password',
                icon: Icon(
                  _hidePassword
                      ? PhosphorIconsRegular.eye
                      : PhosphorIconsRegular.eyeSlash,
                ),
                onPressed: () =>
                    setState(() => _hidePassword = !_hidePassword),
              ),
            ),
            validator: (v) => (v ?? '').length >= 6
                ? null
                : 'Use at least 6 characters.',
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
            _ErrorLine(text: _error!),
            const SizedBox(height: 12),
          ],
          FilledButton(
            onPressed: _busy ? null : _submit,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
              shape: const StadiumBorder(),
              textStyle: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
              ),
            ),
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(signUp ? 'Create account' : 'Sign in'),
          ),
          const SizedBox(height: 12),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                signUp ? 'Already have an account?' : 'New to SignalSafe?',
                style: TextStyle(color: pal.muted, fontSize: 14),
              ),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _error = null;
                        _mode = signUp ? _Mode.signIn : _Mode.signUp;
                      }),
                child: Text(signUp ? 'Sign in' : 'Create account'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'SOS calls and texts always work from your phone, signed in or '
            'not.',
            textAlign: TextAlign.center,
            style: TextStyle(color: pal.muted, fontSize: 12, height: 1.4),
          ),
        ],
      ),
    ).animate().fadeIn(duration: 250.ms);
  }
}

/// The app's mark: a signal beacon in a soft circle.
class _Mark extends StatelessWidget {
  const _Mark({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        width: 56,
        height: 56,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          shape: BoxShape.circle,
        ),
        child: Icon(PhosphorIconsFill.cellSignalHigh, color: color, size: 26),
      ),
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
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: pal.errorContainer,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(PhosphorIconsRegular.warningCircle,
              size: 18, color: pal.onErrorContainer),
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

class _CheckEmail extends StatelessWidget {
  const _CheckEmail({required this.email, required this.onBack});
  final String email;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final pal = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Mark(color: pal.good),
        const SizedBox(height: 20),
        Text(
          'Check your inbox',
          style: TextStyle(
            fontSize: 28,
            fontWeight: FontWeight.w700,
            letterSpacing: -0.6,
            color: pal.text,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'We sent a confirmation link to $email. Tap it, then come back and '
          'sign in.',
          style: TextStyle(fontSize: 15, height: 1.4, color: pal.muted),
        ),
        const SizedBox(height: 28),
        FilledButton(
          onPressed: onBack,
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
            shape: const StadiumBorder(),
          ),
          child: const Text('Back to sign in'),
        ),
      ],
    ).animate().fadeIn(duration: 250.ms);
  }
}
