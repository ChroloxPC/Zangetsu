import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';

/// Progress snapshot emitted while a bulk install job is running.
class BulkInstallProgress {
  const BulkInstallProgress({
    required this.done,
    required this.total,
    required this.installed,
    required this.failed,
  });

  final int done;
  final int total;
  final int installed;
  final int failed;

  double get fraction => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// Summary returned when [runBulkInstall] finishes or is cancelled.
class BulkInstallResult {
  const BulkInstallResult({
    required this.installed,
    required this.failed,
    required this.cancelled,
  });

  final int installed;
  final int failed;
  final bool cancelled;
}

/// Runs [installItem] across [items] using a fast bounded-concurrency worker
/// pool so installing dozens of repo sources finishes rapidly without flooding
/// the network or Android PackageInstaller.
Future<BulkInstallResult> runBulkInstall<T>({
  required List<T> items,
  required Future<bool> Function(T item) installItem,
  int maxConcurrent = 6,
  bool Function()? isCancelled,
  void Function(BulkInstallProgress progress)? onProgress,
}) async {
  final total = items.length;
  if (total == 0) {
    return const BulkInstallResult(installed: 0, failed: 0, cancelled: false);
  }
  final workerCount = maxConcurrent.clamp(1, total);
  var nextIndex = 0;
  var done = 0;
  var installed = 0;
  var failed = 0;
  var cancelled = false;

  Future<void> worker() async {
    while (true) {
      if (isCancelled?.call() ?? false) {
        cancelled = true;
        return;
      }
      final i = nextIndex++;
      if (i >= total) return;
      final item = items[i];
      var ok = false;
      try {
        ok = await installItem(item);
      } catch (_) {
        ok = false;
      }
      done++;
      if (ok) {
        installed++;
      } else {
        failed++;
      }
      onProgress?.call(
        BulkInstallProgress(
          done: done,
          total: total,
          installed: installed,
          failed: failed,
        ),
      );
    }
  }

  await Future.wait([for (var w = 0; w < workerCount; w++) worker()]);
  return BulkInstallResult(
    installed: installed,
    failed: failed,
    cancelled: cancelled,
  );
}

/// Compact action card displayed at the top of Repositories tabs and single
/// repo catalog pages so the user can install all missing sources in one tap.
class BulkInstallBanner extends StatelessWidget {
  const BulkInstallBanner({
    super.key,
    required this.pendingCount,
    required this.subtitle,
    required this.busy,
    required this.loadingCatalogs,
    this.progress,
    required this.onInstallAll,
    this.onCancel,
  });

  final int pendingCount;
  final String subtitle;
  final bool busy;
  final bool loadingCatalogs;
  final BulkInstallProgress? progress;
  final VoidCallback onInstallAll;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final p = progress;
    final statusText = busy
        ? (loadingCatalogs && (p == null || p.total == 0)
              ? 'Loading repositories…'
              : 'Installing ${p?.done ?? 0}/${p?.total ?? pendingCount}'
                    '${(p?.failed ?? 0) > 0 ? ' • ${p!.failed} failed' : ''}')
        : subtitle;

    final enabled = !busy && (pendingCount > 0 || loadingCatalogs);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: busy
              ? AppColors.accent.withValues(alpha: 0.45)
              : AppColors.surface2,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: AppColors.accentSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  busy
                      ? Icons.downloading_rounded
                      : Icons.download_for_offline_rounded,
                  color: AppColors.accent,
                  size: 20,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      busy ? 'Installing all sources' : 'Install all',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(
                        fontWeight: FontWeight.w700,
                        color: AppColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusText,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              if (busy && onCancel != null)
                TextButton(
                  onPressed: onCancel,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.textSecondary,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                  ),
                  child: const Text('Stop'),
                )
              else
                FilledButton(
                  onPressed: enabled ? onInstallAll : null,
                  style: FilledButton.styleFrom(
                    backgroundColor: AppColors.accent,
                    foregroundColor: Colors.white,
                    disabledBackgroundColor: AppColors.surface2,
                    disabledForegroundColor: AppColors.textTertiary,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    minimumSize: const Size(0, 36),
                    shape: const StadiumBorder(),
                  ),
                  child: Text(
                    pendingCount > 0 ? 'Install all ($pendingCount)' : 'All installed',
                    style: AppText.caption.copyWith(
                      fontWeight: FontWeight.w700,
                      color: enabled ? Colors.white : AppColors.textTertiary,
                    ),
                  ),
                ),
            ],
          ),
          if (busy) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: p != null && p.total > 0 ? p.fraction : null,
                minHeight: 4,
                color: AppColors.accent,
                backgroundColor: AppColors.surface2,
              ),
            ),
          ],
        ],
      ),
    );
  }
}
