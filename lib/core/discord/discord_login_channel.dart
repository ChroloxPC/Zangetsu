import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Bridges to Android's native `DiscordLoginActivity` (Kizzy-style WebView
/// sign-in for Phone + Desktop QR-Code login for Android TV).
class DiscordLoginChannel {
  DiscordLoginChannel._();

  static const MethodChannel _channel = MethodChannel('zangetsu/discord_login');

  static bool get supportsWebViewLogin =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Launches the native Discord login WebView and returns the session token,
  /// or null if the user cancelled or WebView login is unavailable.
  static Future<String?> openLogin({
    bool isTv = false,
    bool? desktopMode,
  }) async {
    if (!supportsWebViewLogin) return null;
    try {
      final token = await _channel.invokeMethod<String>('login', {
        'tvMode': isTv,
        'desktopMode': desktopMode ?? isTv,
      });
      final cleaned = token?.trim() ?? '';
      return cleaned.isEmpty ? null : cleaned;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      debugPrint('[discord] WebView login failed: ${e.message}');
      return null;
    }
  }
}
