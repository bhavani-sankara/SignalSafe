// Things that belong to an account (posting reports, saving trips, your
// name) ask you to sign in first. Everything else, including SOS, works
// signed out.

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../backend/account.dart';
import '../../backend/backend.dart' show backendEnabledProvider;

/// True when the action can go ahead: demo mode, already signed in, or the
/// person signs in now. [why] is shown on the sign-in screen.
Future<bool> requireAccount(
  BuildContext context,
  WidgetRef ref,
  String why,
) async {
  if (!ref.read(backendEnabledProvider)) return true;
  if (ref.read(currentAccountProvider) != null) return true;
  final ok = await context.push<bool>(
    Uri(path: '/sign-in', queryParameters: {'reason': why}).toString(),
  );
  // A first sign-in hands over to the welcome tour instead of returning
  // true; the person just taps again afterwards.
  return ok == true && ref.read(currentAccountProvider) != null;
}
