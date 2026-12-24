import 'package:flutter/services.dart';

/// Keeps the phone awake while a journey is under way, and wakes it before one. In between it may
/// sleep: a service alone does not keep it from that.
class Awake {
  const Awake();

  static const _channel = MethodChannel('app.transi/awake');

  /// Whether processor and Wi-Fi have to stay on. Ends with the engine that asked for it.
  Future<void> hold(bool on) => _channel.invokeMethod<void>('hold', on);

  /// Wakes the phone for a minute at [time], in seconds since 1970. Null: not any more. False when
  /// the phone does not promise to do it.
  Future<bool> wakeAt(int? time) async =>
      await _channel.invokeMethod<bool>('wake', time == null ? null : time * 1000) ?? false;
}
