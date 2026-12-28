import 'dart:io';

import 'package:flutter/services.dart';

/// Battery-optimization status for the app process. OEM skins kill
/// backgrounded apps aggressively; exempting Pulse keeps playback alive
/// when the screen locks.
class BatteryService {
  static const _channel = MethodChannel('com.pulse/media');

  static bool get isAndroid => Platform.isAndroid;

  static Future<bool> isIgnoringOptimizations() async {
    if (!isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'isIgnoringBatteryOptimizations',
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens Pulse's Android App Info page so the user can disable
  /// Android's automatic pause/unused-app restriction manually.
  static Future<bool> openAppDetailsSettings() async {
    if (!isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Opens Android's battery-optimization exemption prompt (or the
  /// optimization settings list on devices without the prompt).
  static Future<bool> requestIgnoreOptimizations() async {
    if (!isAndroid) return true;
    try {
      return await _channel.invokeMethod<bool>(
            'requestIgnoreBatteryOptimizations',
          ) ??
          false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
