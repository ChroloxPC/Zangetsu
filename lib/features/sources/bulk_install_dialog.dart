import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/profiles/profile_sources.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_action_chip.dart';
import '../../core/tv/tv_alert_dialog.dart';
import '../../core/ui/app_dialog.dart';

/// One extension queued for bulk installation.
class BulkInstallItem {
  const BulkInstallItem({
    required this.id,
    required this.name,
    required this.install,
  });

  final String id;
  final String name;
  final Future<void> Function() install;
}

/// An item that failed during a bulk install run.
class BulkInstallFailure {
  const BulkInstallFailure({required this.item, required this.error});

  final BulkInstallItem item;
  final Object error;
}

/// Snapshot of a running bulk install.
class BulkInstallProgress {
  const BulkInstallProgress({
    required this.completed,
    required this.total,
    required this.succeeded,
    required this.failed,
    required this.activeNames,
  });

  final int completed;
  final int total;
  final int succeeded;
  final int failed;
  final List<String> activeNames;
}

/// Outcome of a bulk install pass.
class BulkInstallResult {
  const BulkInstallResult({
    required this.succeeded,
    required this.cancelled,
    required this.failures,
  });

  final int succeeded;
  final bool cancelled;
  final List<BulkInstallFailure> failures;
}

/// Runs [BulkInstallItem] tasks with bounded concurrency, cancellation, and
/// failure isolation (one failure never aborts the rest).
class BulkInstallRunner {
  static const int defaultMaxConcurrent = 3;

  static Future<BulkInstallResult> run(
    List<BulkInstallItem> items, {
    int maxConcurrent = defaultMaxConcurrent,
    bool Function()? isCancelled,
    void Function(BulkInstallProgress progress)? onProgress,
  }) async {
    if (items.isEmpty) {
      return const BulkInstallResult(
        succeeded: 0,
        cancelled: false,
        failures: [],
      );
    }

    final workerCount = math.max(1, math.min(maxConcurrent, items.length));
    var nextIndex = 0;
    var completed = 0;
    var succeeded = 0;
    final failures = <BulkInstallFailure>[];
    final active = <String>[];

    void notify() {
      onProgress?.call(
        BulkInstallProgress(
          completed: completed,
          total: items.length,
          succeeded: succeeded,
          failed: failures.length,
          activeNames: List.unmodifiable(active),
        ),
      );
    }

    notify();

    Future<void> worker() async {
      while (true) {
        if (isCancelled?.call() == true) return;
        if (nextIndex >= items.length) return;
        final item = items[nextIndex++];
        active.add(item.name);
        notify();
        try {
          await item.install();
          succeeded++;
        } catch (error) {
          failures.add(BulkInstallFailure(item: item, error: error));
        } finally {
          active.remove(item.name);
          completed++;
          notify();
        }
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    return BulkInstallResult(
      succeeded: succeeded,
      cancelled: isCancelled?.call() == true && completed < items.length,
      failures: List.unmodifiable(failures),
    );
  }
}

/// Compact "Install all" button adapted for both phone and TV.
class InstallAllButton extends StatelessWidget {
  const InstallAllButton({
    super.key,
    required this.onPressed,
    this.label = 'Install all',
    this.compact = false,
  });

  final VoidCallback? onPressed;
  final String label;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final isTv = sl.isRegistered<AppMode>() && sl<AppMode>().isTv;
    if (isTv) {
      return TvActionChip(
        label: label,
        icon: Icons.download_for_offline_outlined,
        emphasized: !compact,
        onTap: onPressed ?? () {},
        semanticLabel: label,
      );
    }
    return TextButton.icon(
      onPressed: onPressed,
      icon: const Icon(Icons.download_for_offline_outlined, size: 17),
      label: Text(label),
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 8 : 12,
          vertical: compact ? 4 : 8,
        ),
      ),
    );
  }
}

/// Runs the full "Install all" flow:
/// 1. Guard against locked secondary profiles.
/// 2. Prepare installable items from already-added repos (showing a spinner).
/// 3. Confirm with the exact count and a third-party code notice.
/// 4. Install with bounded concurrency, live progress, and Cancel support.
/// 5. Show failed extension names at the end with a Retry option.
Future<void> showBulkInstallFlow(
  BuildContext context, {
  required String sectionTitle,
  required Future<List<BulkInstallItem>> Function() prepare,
  int maxConcurrent = BulkInstallRunner.defaultMaxConcurrent,
  VoidCallback? onFinished,
}) async {
  if (sl.isRegistered<ProfileSources>() && sl<ProfileSources>().isLocked) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          content: Text("This profile uses the main profile's sources."),
        ),
      );
    return;
  }

  final messenger = ScaffoldMessenger.of(context);
  final nav = Navigator.of(context, rootNavigator: true);

  // Show a brief loading dialog while fetching/reading added repo catalogs.
  var prepOpen = true;
  unawaited(
    showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (_) => TvAlertDialog(
        title: 'Checking repositories',
        body: Row(
          children: [
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.accent,
              ),
            ),
            const SizedBox(width: 14),
            const Expanded(
              child: Text('Checking added repositories for extensions…'),
            ),
          ],
        ),
        actions: const [],
      ),
    ).whenComplete(() => prepOpen = false),
  );

  late final List<BulkInstallItem> items;
  try {
    items = await prepare();
  } catch (e) {
    if (prepOpen && nav.mounted) nav.pop();
    if (!context.mounted) return;
    messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text('Could not load repositories: $e')));
    return;
  }

  if (prepOpen && nav.mounted) nav.pop();
  if (!context.mounted) return;

  if (items.isEmpty) {
    messenger
      ..clearSnackBars()
      ..showSnackBar(
        const SnackBar(
          content: Text('No uninstalled extensions found in added repositories.'),
        ),
      );
    return;
  }

  final count = items.length;
  final confirmed = await AppDialog.confirm(
    context,
    title: 'Install $count extension${count == 1 ? '' : 's'}?',
    message:
        'Install $count uninstalled extension${count == 1 ? '' : 's'} from '
        'your added $sectionTitle repositories.\n\n'
        'Extensions run third-party code. Only install extensions from '
        'repositories you trust.',
    confirmLabel: 'Install $count',
  );
  if (!confirmed || !context.mounted) return;

  var pending = items;
  while (context.mounted && pending.isNotEmpty) {
    final result = await _runProgressDialog(
      context,
      sectionTitle: sectionTitle,
      items: pending,
      maxConcurrent: maxConcurrent,
    );
    onFinished?.call();
    if (result == null || !context.mounted) return;

    if (result.failures.isEmpty) {
      final msg = result.cancelled
          ? 'Cancelled (${result.succeeded} installed)'
          : 'Installed ${result.succeeded} '
                'extension${result.succeeded == 1 ? '' : 's'}';
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(msg)));
      return;
    }

    final retry = await _showFailuresDialog(
      context,
      sectionTitle: sectionTitle,
      result: result,
    );
    if (!retry) return;
    pending = [for (final f in result.failures) f.item];
  }
}

Future<BulkInstallResult?> _runProgressDialog(
  BuildContext context, {
  required String sectionTitle,
  required List<BulkInstallItem> items,
  required int maxConcurrent,
}) {
  return showDialog<BulkInstallResult>(
    context: context,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (_) => _BulkInstallProgressDialog(
      sectionTitle: sectionTitle,
      items: items,
      maxConcurrent: maxConcurrent,
    ),
  );
}

class _BulkInstallProgressDialog extends StatefulWidget {
  const _BulkInstallProgressDialog({
    required this.sectionTitle,
    required this.items,
    required this.maxConcurrent,
  });

  final String sectionTitle;
  final List<BulkInstallItem> items;
  final int maxConcurrent;

  @override
  State<_BulkInstallProgressDialog> createState() =>
      _BulkInstallProgressDialogState();
}

class _BulkInstallProgressDialogState
    extends State<_BulkInstallProgressDialog> {
  late BulkInstallProgress _progress = BulkInstallProgress(
    completed: 0,
    total: widget.items.length,
    succeeded: 0,
    failed: 0,
    activeNames: const [],
  );
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    final result = await BulkInstallRunner.run(
      widget.items,
      maxConcurrent: widget.maxConcurrent,
      isCancelled: () => _cancelled,
      onProgress: (p) {
        if (mounted) setState(() => _progress = p);
      },
    );
    if (!mounted) return;
    Navigator.of(context, rootNavigator: true).pop(result);
  }

  @override
  Widget build(BuildContext context) {
    final total = _progress.total;
    final ratio = total == 0 ? 0.0 : (_progress.completed / total).clamp(0.0, 1.0);
    final activeText = _progress.activeNames.isEmpty
        ? (_cancelled ? 'Finishing active downloads…' : 'Preparing…')
        : _progress.activeNames.join(', ');
    return TvAlertDialog(
      title: 'Installing ${widget.sectionTitle}',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 6,
              backgroundColor: AppColors.surface2,
              color: AppColors.accent,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            '${_progress.completed} of $total'
            '${_progress.failed > 0 ? ' • ${_progress.failed} failed' : ''}',
            style: AppText.caption.copyWith(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 4),
          Text(
            activeText,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ],
      ),
      actions: [
        TvAlertAction(
          label: _cancelled ? 'Cancelling…' : 'Cancel',
          autofocus: true,
          onTap: () {
            if (_cancelled) return;
            setState(() => _cancelled = true);
          },
        ),
      ],
    );
  }
}

Future<bool> _showFailuresDialog(
  BuildContext context, {
  required String sectionTitle,
  required BulkInstallResult result,
}) async {
  final failed = result.failures;
  final retry = await AppDialog.show<bool>(
    context,
    title: 'Install finished with errors',
    body: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${result.succeeded} installed, ${failed.length} failed'
          '${result.cancelled ? ' (cancelled)' : ''}:',
          style: AppText.body.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 10),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 220),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final f in failed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '• ${f.item.name}',
                      style: AppText.caption.copyWith(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ),
    actions: [
      TvAlertAction(
        label: 'Close',
        onTap: () => Navigator.of(context, rootNavigator: true).pop(false),
      ),
      TvAlertAction(
        label: 'Retry failed (${failed.length})',
        primary: true,
        autofocus: true,
        onTap: () => Navigator.of(context, rootNavigator: true).pop(true),
      ),
    ],
  );
  return retry == true;
}
