import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show AuthChangeEvent;

import '../../backend/backend.dart';

/// Listen above the router so recovery works even if Sign In has closed.
final recoveryProvider = StreamProvider<String?>((ref) async* {
  final auth = ref.watch(authRepositoryProvider);
  if (auth == null) return;
  String? recovering;
  await for (final state in auth.changes) {
    final id = state.session?.user.id;
    if (state.event == AuthChangeEvent.passwordRecovery && id != null) {
      recovering = id;
      yield id;
    } else if (recovering != null && id != recovering) {
      recovering = null;
      yield null;
    }
  }
});

class PasswordRecovery extends StatefulWidget {
  const PasswordRecovery({super.key, required this.save, required this.cancel});

  final Future<void> Function(String) save;
  final Future<void> Function() cancel;

  @override
  State<PasswordRecovery> createState() => _PasswordRecoveryState();
}

class _PasswordRecoveryState extends State<PasswordRecovery> {
  final password = TextEditingController();
  final repeat = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    password.dispose();
    repeat.dispose();
    super.dispose();
  }

  Future<void> submit({bool cancel = false}) async {
    if (busy) return;
    if (!cancel && password.text.length < 8) {
      setState(() => error = 'Use at least 8 characters.');
      return;
    }
    if (!cancel && password.text != repeat.text) {
      setState(() => error = 'The passwords do not match.');
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (cancel) {
        await widget.cancel();
      } else {
        await widget.save(password.text);
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = cancel ? 'Could not sign out. Try again.'
              : 'Could not update the password. Try again or request a new link.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Reset password'), automaticallyImplyLeading: false),
    body: SafeArea(
      child: ListView(padding: const EdgeInsets.all(24), children: [
        TextField(
          controller: password, enabled: !busy, obscureText: true,
          autofillHints: const [AutofillHints.newPassword],
          decoration: const InputDecoration(labelText: 'New password'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: repeat, enabled: !busy, obscureText: true,
          decoration: const InputDecoration(labelText: 'Confirm password'),
          onSubmitted: (_) => submit(),
        ),
        if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
        const SizedBox(height: 24),
        FilledButton(onPressed: busy ? null : () => submit(), child: const Text('Save password')),
        TextButton(onPressed: busy ? null : () => submit(cancel: true), child: const Text('Cancel and sign out')),
      ]),
    ),
  );
}
