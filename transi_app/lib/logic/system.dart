import 'dart:io';

import 'package:flutter/services.dart';

/// What other apps of the phone do for this one, see MainActivity.kt.
class System {
  const System();

  static const _channel = MethodChannel('app.transi/system');

  /// Opens a page in the browser. False: there is none.
  Future<bool> open(String address) => _ask('open', address);

  /// Asks Android to install a new version of this app, and Android asks the traveller. False: the
  /// file is no newer version of this app, or somebody else has signed it.
  Future<bool> install(File apk) => _ask('install', apk.path);

  Future<bool> _ask(String what, String about) async {
    try {
      return await _channel.invokeMethod<bool>(what, about) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}
