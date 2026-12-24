import 'dart:convert';
import 'dart:io';

import 'data.dart';

/// What the traveller was already told about the journey that is followed. The service may be started
/// anew at any time, by an update or by the system, and must not say it all again.
class ToldFile {
  ToldFile(this.file);

  /// Beside the store.
  factory ToldFile.of(Store store) => ToldFile(File('${store.file.parent.path}/told.json'));

  final File file;
  String? _last;

  /// Null when nothing is known of the journey [way].
  Map<String, dynamic>? read(String way) {
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return j['way'] == way ? j : null;
    } on Object {
      return null;
    }
  }

  void write(String way, Map<String, Object> told) {
    final text = jsonEncode({'way': way, ...told});
    if (text == _last) return;
    File('${file.path}.part')
      ..writeAsStringSync(text, flush: true)
      ..renameSync(file.path);
    _last = text;
  }

  void drop() {
    _last = null;
    if (file.existsSync()) file.deleteSync();
  }
}
