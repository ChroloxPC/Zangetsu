import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/update/update_service.dart';

void main() {
  test('in-app update checks and downloads are disabled', () async {
    expect(UpdateService.appUpdatesDisabled, isTrue);
    final service = UpdateService(dio: Dio());
    final info = await service.checkForUpdate(respectSkip: false);
    expect(info, isNull);
    await expectLater(
      service.downloadApk('https://example.invalid/app.apk'),
      throwsStateError,
    );
  });
}
