import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/sources/bulk_install.dart';

void main() {
  group('runBulkInstall', () {
    test('installs items concurrently up to maxConcurrent and tracks failures', () async {
      var active = 0;
      var peak = 0;
      final events = <BulkInstallProgress>[];

      final result = await runBulkInstall<int>(
        items: [1, 2, 3, 4, 5, 6, 7],
        maxConcurrent: 3,
        installItem: (n) async {
          active++;
          if (active > peak) peak = active;
          await Future<void>.delayed(const Duration(milliseconds: 10));
          active--;
          if (n == 4) throw StateError('boom');
          return n != 6;
        },
        onProgress: events.add,
      );

      expect(peak, 3);
      expect(result.cancelled, isFalse);
      expect(result.installed, 5);
      expect(result.failed, 2);
      expect(events.length, 7);
      expect(events.last.done, 7);
      expect(events.last.total, 7);
    });

    test('stops dispatching new items when cancelled', () async {
      final seen = <int>[];
      var cancel = false;

      final result = await runBulkInstall<int>(
        items: [1, 2, 3, 4, 5, 6],
        maxConcurrent: 1,
        isCancelled: () => cancel,
        installItem: (n) async {
          seen.add(n);
          if (n == 2) cancel = true;
          return true;
        },
      );

      expect(result.cancelled, isTrue);
      expect(seen, [1, 2]);
      expect(result.installed, 2);
      expect(result.failed, 0);
    });
  });
}
