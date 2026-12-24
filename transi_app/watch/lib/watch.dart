import 'dart:convert';

import 'package:flutter/services.dart';

/// Something told on a journey. The same [id] takes the place of what was there.
class Note {
  const Note(
    this.id,
    this.channel,
    this.channelName,
    this.title,
    this.text, {
    this.rings = false,
    this.stays = false,
    this.until,
    this.buttons = const [],
    this.parts = const [],
    this.at = 0,
  });

  final int id;

  /// The traveller can set each channel in the settings of the phone.
  final String channel, channelName;
  final String title, text;

  /// Whether it makes itself heard; whether it stands there for as long as the journey is followed.
  final bool rings, stays;

  /// The phone counts down to this moment, in seconds since 1970.
  final int? until;

  /// What the service hears when a button is pressed, and what stands on it.
  final List<(String, String)> buttons;

  /// The way as a bar: how long each part is, and its colour. [at] is how much lies behind.
  final List<(int, int)> parts;
  final int at;
}

/// What Android does for a journey that is followed, beside the service itself.
class Watch {
  const Watch();

  static const _channel = MethodChannel('app.transi/watch');

  /// Whether processor and Wi-Fi have to stay on. Ends with the engine that asked for it.
  Future<void> hold(bool on) => _channel.invokeMethod<void>('hold', on);

  /// Wakes the phone for a minute at [time], in seconds since 1970, and starts the service when it does
  /// not run. Null: not any more. False when the phone does not promise to do it.
  Future<bool> wakeAt(int? time) async =>
      await _channel.invokeMethod<bool>('wake', time == null ? null : time * 1000) ?? false;

  /// How the service is started by [wakeAt].
  Future<void> startLike(Map<String, dynamic> options) => _channel.invokeMethod<void>('start', jsonEncode(options));

  Future<void> show(Note n) => _channel.invokeMethod<void>('show', {
    'id': n.id,
    'channel': n.channel,
    'channelName': n.channelName,
    'title': n.title,
    'text': n.text,
    'rings': n.rings,
    'stays': n.stays,
    'until': n.until == null ? null : n.until! * 1000,
    'buttons': [
      for (final (what, name) in n.buttons) [what, name],
    ],
    'parts': [
      for (final (length, colour) in n.parts) [length, colour],
    ],
    'at': n.at,
  });

  Future<void> cancel(int id) => _channel.invokeMethod<void>('cancel', id);
}
