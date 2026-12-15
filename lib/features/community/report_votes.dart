import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:phosphor_icons/phosphor_icons.dart';

import '../../core/models.dart';
import '../../core/session.dart';
import '../../theme/app_theme.dart';
import '../auth/require_account.dart';

/// A flag uses the same single vote slot as agree and disagree.
void setReportVote(WidgetRef ref, String id, String? vote) {
  ref.read(sessionProvider.notifier).update((s) {
    final target = s.reports.where((r) => r.id == id).firstOrNull;
    if (target == null || target.mine) return s;
    final flags = {...s.flaggedIds}..remove(id);
    if (vote == 'outdated') flags.add(id);
    return s.copyWith(
      flaggedIds: flags,
      reports: [for (final r in s.reports) r.id == id ? r.withVote(vote) : r],
    );
  });
}

class ReportVotes extends ConsumerWidget {
  const ReportVotes({super.key, required this.report});
  final SignalReport report;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(
      sessionProvider.select(
        (s) => s?.reports.where((r) => r.id == report.id).firstOrNull,
      ),
    );
    if (current == null) return const SizedBox.shrink();
    final palette = context.palette;
    Widget option(String side, String label, int count, IconData icon) {
      final selected = current.myVote == side;
      final text = current.voteCount == 0 ? label : '$label  $count';
      if (current.mine) {
        return Text(text, style: TextStyle(color: palette.muted));
      }
      return Semantics(
        selected: selected,
        child: TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: selected ? palette.beacon : palette.muted,
            backgroundColor: selected ? palette.primaryContainer : null,
            padding: const EdgeInsets.symmetric(horizontal: 10),
          ),
          onPressed: () async {
            if (!await requireAccount(
                  context,
                  ref,
                  'Sign in to vote on this report.',
                ) ||
                !context.mounted) {
              return;
            }
            setReportVote(ref, current.id, selected ? null : side);
          },
          icon: Icon(icon, size: 18),
          label: Text(text),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!current.mine || current.voteCount > 0)
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                option(
                  'agree',
                  'Agree',
                  current.agreeCount,
                  PhosphorIconsRegular.thumbsUp,
                ),
                option(
                  'disagree',
                  'Disagree',
                  current.disagreeCount,
                  PhosphorIconsRegular.thumbsDown,
                ),
              ],
            ),
          if (current.voteSummary case final summary?)
            Text(summary, style: TextStyle(color: palette.muted, fontSize: 13)),
        ],
      ),
    );
  }
}
