import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

import 'packs.dart';
import 'system.dart';

/// The version of this app, as in pubspec.yaml.
const appVersion = '0.16.5';

/// A version that can be downloaded.
class Release {
  const Release(this.version, this.file, this.notes);

  factory Release.fromJson(Map<String, dynamic> j) {
    if (j['format'] != 1) throw FormatException('Unknown format ${j['format']}');
    final version = j['version'] as String;
    _numbers(version);
    return Release(version, PackFile.fromJson(j['file'] as Map<String, dynamic>), [
      for (final n in j['notes'] as List<dynamic>) n as String,
    ]);
  }

  final String version;
  final PackFile file;

  /// What is new, in a few lines.
  final List<String> notes;

  static List<int> _numbers(String version) => [for (final n in version.split('.')) int.parse(n)];

  bool isNewerThan(String other) {
    final a = _numbers(version), b = _numbers(other);
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i] != b[i]) return a[i] > b[i];
    }
    return a.length > b.length;
  }
}

enum UpdateState { idle, loading, noAnswer, refused, handed }

/// Looks for a newer version of the app and hands it to Android.
class Updates {
  Updates(this.note, {this.folder, this.fetch = _download, this.system = const System(), bool? isOffered})
    : isOffered = isOffered ?? Abi.current() == Abi.androidArm64 {
    if (note.existsSync()) _read(note.readAsBytesSync());
  }

  /// Beside the store.
  factory Updates.of(Directory dir) => Updates(File('${dir.path}/latest.json'));

  /// The branch "apk" of the repository holds the latest version and latest.json about it.
  static const source = 'https://raw.githubusercontent.com/UNTITLED-CAT/TRANSI/apk/';

  static Future<Uint8List?> _download(String name, {void Function(int bytes)? progress}) =>
      Packs.download(name, progress: progress, from: source);

  /// What the source said last: it is asked only once a day.
  final File note;

  /// Null when the source does not answer.
  final Future<Uint8List?> Function(String name, {void Function(int bytes)? progress}) fetch;
  final System system;

  /// Where the file waits for the installer. Null: in the cache of the app.
  final Directory? folder;

  /// The source has the app for the usual phones only.
  final bool isOffered;

  /// A newer version, once it was found.
  Release? next;
  UpdateState state = UpdateState.idle;
  double progress = 0;

  /// False without an answer.
  Future<bool> check() async {
    if (!isOffered) return true;
    final body = await fetch('latest.json');
    if (body == null || !_read(body)) return false;
    note
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(body);
    if (next == null) await _clear();
    return true;
  }

  bool _read(Uint8List body) {
    try {
      final found = Release.fromJson(jsonDecode(utf8.decode(body)) as Map<String, dynamic>);
      next = found.isNewerThan(appVersion) ? found : null;
      return true;
    } on Object {
      return false;
    }
  }

  Future<Directory> _folder() async => folder ?? Directory('${(await getTemporaryDirectory()).path}/updates');

  Future<void> _clear() async {
    final dir = await _folder();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  /// Downloads [next], unless it lies there from the last time, and asks Android to install it.
  Future<void> install({required void Function() onChange}) async {
    final release = next;
    if (release == null || state == UpdateState.loading) return;
    void set(UpdateState s) {
      state = s;
      onChange();
    }

    progress = 0;
    set(UpdateState.loading);
    final file = File('${(await _folder()).path}/${release.file.name}');
    if (!file.existsSync() || await _sum(file) != release.file.sha256) {
      await _clear();
      final body = await fetch(
        release.file.name,
        progress: (bytes) {
          final share = bytes / release.file.size;
          if ((share * 100).floor() == (progress * 100).floor()) return;
          progress = share.clamp(0, 1);
          onChange();
        },
      );
      if (body == null) return set(UpdateState.noAnswer);
      file.parent.createSync(recursive: true);
      file.writeAsBytesSync(body, flush: true);
      if (await _sum(file) != release.file.sha256) {
        await _clear();
        return set(UpdateState.refused);
      }
    }
    set(await system.install(file) ? UpdateState.handed : UpdateState.refused);
  }

  static Future<String> _sum(File file) {
    final path = file.path;
    return Isolate.run(() => sha256.convert(File(path).readAsBytesSync()).toString());
  }
}
