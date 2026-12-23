import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../backend/backend_config.dart';
import '../../backend/coverage_consent.dart';

/// This pilot targets the same Supabase project as the encrypted field receiver.
/// Never send measurements from demo builds or alternate backends.
bool get supportsCommunityCoverage =>
    !kIsWeb &&
    defaultTargetPlatform == TargetPlatform.android &&
    BackendConfig.fromEnvironment().url == BackendConfig.defaultUrl;

const _channel = MethodChannel('signalsafe/community');

/// A token prevents a late dispose from stopping someone else's recording.
class NavigationContribution {
  final _token =
      UniqueKey().toString() + DateTime.now().microsecondsSinceEpoch.toString();
  bool _started = false;

  void start() {
    if (_started || !supportsCommunityCoverage) return;
    _started = true;
    unawaited(_send('begin'));
  }

  void finish() {
    if (!_started) return;
    _started = false;
    unawaited(_send('finish'));
  }

  Future<void> _send(String method) async {
    try {
      await _channel.invokeMethod<void>(method, _token);
    } on PlatformException {
      // Optional recording must never interrupt turn-by-turn guidance.
    } on MissingPluginException {
      // Hosts without the recorder can still navigate.
    }
  }
}

Future<void> showCommunityCoverage(
  BuildContext context, {
  Future<void> Function()? signIn,
}) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _CoverageSheet(signIn),
);

class _CoverageSheet extends StatefulWidget {
  const _CoverageSheet(this.signIn);
  final Future<void> Function()? signIn;

  @override
  State<_CoverageSheet> createState() => _CoverageSheetState();
}

class _CoverageSheetState extends State<_CoverageSheet>
    with WidgetsBindingObserver {
  Map<String, dynamic>? _info;
  String? _error;
  bool _busy = false;
  String? _notice;

  Future<void> _share(String action) async {
    final account = coverageConsent;
    final owner = account?.user;
    if (account == null || owner == null || _busy) return;
    final withdraw = action == 'withdraw';
    final enable = action == 'enable';
    final text = enable
        ? 'All new recordings from this phone will upload automatically on mobile data or Wi-Fi. The phone deletes each recording after the server confirms receipt. Failed uploads stay on the phone for retry. Existing private trips stay private. SignalSafe researchers can read your precise route, time, carrier and signal to check coverage, improve predictions and identify gaps. This may reveal home or work. Supabase links consent to your account and holds encrypted trips until import. The project keeps imported trips until withdrawal or account deletion. You can stop sharing or withdraw later.'
        : withdraw
        ? 'Stop contributions from every device on your account. This deletes queued uploads and removes your contributed trips from project analysis at the next dashboard sync. Local copies, exports and previously shared statistics remain.'
        : 'Stop future uploads on this device and clear its pending queue. Previously shared trips remain with the project. Local recording settings stay unchanged.';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(
          enable
              ? 'Share future recordings?'
              : withdraw
              ? 'Withdraw all contributions?'
              : 'Stop sharing on this phone?',
        ),
        content: SingleChildScrollView(child: Text(text)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(
              enable
                  ? 'I agree to share'
                  : withdraw
                  ? 'Withdraw'
                  : 'Stop sharing',
            ),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      if (enable) {
        await account.enroll(owner);
      } else {
        await account.stop(
          owner,
          _info?['device'] as String? ?? '',
          withdraw: withdraw,
        );
      }
      _notice = enable
          ? 'Sharing enabled for new recordings.'
          : withdraw
          ? 'Consent withdrawn for this account.'
          : 'Sharing stopped on this phone.';
    } catch (_) {
      _notice = enable
          ? 'Could not enable sharing. Check your connection and confirmed sign-in.'
          : 'Server confirmation unavailable. Check your connection and retry withdrawal to remove shared trips.';
    } finally {
      if (mounted) {
        await _refresh();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && !_busy) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    try {
      final info = await _channel.invokeMapMethod<String, dynamic>('status');
      if (mounted) {
        setState(() {
          _info = info;
          _error = null;
        });
      }
      final account = coverageConsent;
      final owner = account?.user;
      final hash = info?['device'] as String?;
      if (account != null && owner != null && hash != null && hash.isNotEmpty) {
        try {
          final status = await account.command('status', owner, hash);
          if (status['enabled'] == false &&
              mounted &&
              _info?['device'] == hash) {
            await _channel.invokeMethod<void>('stopSharing', owner);
            if (mounted)
              setState(() {
                _info = {...?info, 'paired': false, 'device': ''};
                _notice = 'Sharing has been withdrawn for this device.';
              });
          }
        } catch (_) {
          // Network loss must not discard a legitimate offline queue.
        }
      }
    } on PlatformException catch (e) {
      if (mounted) {
        setState(() => _error = e.message ?? 'Recording unavailable');
      }
    } on MissingPluginException {
      if (mounted) {
        setState(() => _error = 'Recorder unavailable on this device.');
      }
    }
  }

  Future<void> _change(String method) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _channel.invokeMethod<Object?>(method);
      if (method != 'recorder') await _refresh();
    } on PlatformException catch (e) {
      if (mounted) setState(() => _error = e.message ?? 'Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    final paired = info?['paired'] == true;
    final automatic = info?['automatic'] == true;
    final theme = Theme.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Community coverage', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 12),
            const Text(
              'Help check SignalSafe predictions. Recording saves precise GPS, time, carrier, service and signal for the default data SIM every few seconds, even offline or with the screen off.',
            ),
            if (info != null) ...[
              const SizedBox(height: 16),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  paired ? Icons.cloud_done_outlined : Icons.phone_android,
                ),
                title: Text(paired ? 'Encrypted sync on' : 'Phone only'),
                subtitle: Text(
                  paired
                      ? "${info['queued']} pending · ${info['status']}\nRecordings are removed from this phone after confirmed upload."
                      : 'Sharing is off. Recordings stay on your phone.',
                ),
              ),
              if (coverageConsent?.user != null) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Contribute coverage'),
                  subtitle: Text(
                    !paired && info['recording'] == true
                        ? 'Finish this recording before enabling sharing.'
                        : 'Send new recordings to SignalSafe for coverage research.',
                  ),
                  value: paired,
                  onChanged: _busy || (!paired && info['recording'] == true)
                      ? null
                      : (v) => _share(v ? 'enable' : 'pause'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => _share('withdraw'),
                  child: const Text('Withdraw all contributions'),
                ),
              ] else if (widget.signIn != null)
                OutlinedButton(
                  onPressed: () {
                    Navigator.pop(context);
                    unawaited(widget.signIn!());
                  },
                  child: const Text('Sign in to contribute'),
                ),
              if (_notice != null) Text(_notice!),
              const Divider(height: 28),
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                title: const Text('Record during navigation'),
                subtitle: Text(
                  paired
                      ? 'Record and share every future drive on this phone.'
                      : 'Record every future drive on this phone.',
                ),
                value: automatic,
                onChanged: _busy
                    ? null
                    : (on) => _change(on ? 'enable' : 'disable'),
              ),
              if (automatic && info['permitted'] != true)
                TextButton(
                  onPressed: _busy ? null : () => _change('enable'),
                  child: const Text('Restore recording permissions'),
                ),
              const Text(
                'Signing out stops automatic recording and sharing on this phone. Recording stops on arrival, when navigation closes or after four hours. Stop earlier from the recording notification.',
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: _busy ? null : () => _change('recorder'),
                icon: const Icon(Icons.settings_input_antenna),
                label: Text(
                  info['recording'] == true
                      ? 'Manage recording'
                      : 'Recorder and sync settings',
                ),
              ),
            ] else if (_error == null)
              const LinearProgressIndicator(),
            if (_error != null)
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
          ],
        ),
      ),
    );
  }
}
