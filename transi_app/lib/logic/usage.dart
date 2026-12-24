import 'dart:convert';
import 'dart:io';

import 'clock.dart';
import 'online.dart';

/// How much was received this month over Wi-Fi and over mobile data. The app and the service
/// that follows a journey run apart from each other, so each writes a file of its own.
class Usage {
  Usage(this.file) : _month = _name() {
    if (_read(file) case (final wifi, final mobile)) {
      _wifi = wifi;
      _mobile = mobile;
    }
  }

  factory Usage.ofApp(Directory dir) => Usage(File('${dir.path}/usage.json'));
  factory Usage.ofService(Directory dir) => Usage(File('${dir.path}/usage-follow.json'));

  final File file;
  String _month;
  int _wifi = 0, _mobile = 0, _seen = Online.received;

  static String _name() {
    final d = DateTime.fromMillisecondsSinceEpoch(now() * 1000);
    return '${d.year}-${d.month}';
  }

  /// Puts down what came since the last time.
  void note({required bool wifi}) {
    final more = Online.received - _seen, month = _name();
    if (month != _month) {
      _month = month;
      _wifi = _mobile = 0;
    }
    if (more <= 0) return;
    _seen = Online.received;
    wifi ? _wifi += more : _mobile += more;
    file
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(jsonEncode({'month': _month, 'wifi': _wifi, 'mobile': _mobile}));
  }

  /// Bytes of this month, those of the service included.
  static ({int wifi, int mobile}) total(Directory dir) {
    final parts = [
      for (final u in [Usage.ofApp(dir), Usage.ofService(dir)]) (u._wifi, u._mobile),
    ];
    return (wifi: parts.fold(0, (a, p) => a + p.$1), mobile: parts.fold(0, (a, p) => a + p.$2));
  }

  /// Null when there is nothing for this month.
  static (int, int)? _read(File file) {
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return j['month'] == _name() ? (j['wifi'] as int, j['mobile'] as int) : null;
    } on Object {
      return null;
    }
  }
}
