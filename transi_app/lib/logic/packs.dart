import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path_provider/path_provider.dart';
import 'package:transit_core/transit_core.dart' show distance;

import 'data.dart';
import 'online.dart';

/// The data of the regions: what comes with the app, what was downloaded, and what can be.
/// They are made by server/build_region.py of the core.

/// The parts of a region. The first two belong together, the streets stand for themselves.
enum PackKind { pack, shapes, streets }

/// A file of a region. Its name holds its fingerprint: another content has another name.
class PackFile {
  const PackFile(this.name, this.size, this.sha256);

  factory PackFile.fromJson(Map<String, dynamic> j) {
    final name = j['name'] as String;
    // It becomes a file on the phone.
    if (!RegExp(r'^[a-z0-9][a-z0-9.-]*$').hasMatch(name)) throw FormatException('Not a name of a file: $name');
    return PackFile(name, j['size'] as int, j['sha256'] as String);
  }

  final String name, sha256;
  final int size;

  Map<String, Object> toJson() => {'name': name, 'size': size, 'sha256': sha256};
}

/// One region at one state of its data.
class RegionInfo {
  RegionInfo(
    this.id,
    this.name,
    this.prefixes,
    this.lat,
    this.lon,
    this.radius,
    this.box,
    this.from,
    this.until,
    this.files,
  );

  factory RegionInfo.fromJson(Map<String, dynamic> j) {
    final center = j['center'] as List<dynamic>, files = j['files'] as Map<String, dynamic>, id = j['id'] as String;
    if (!RegExp(r'^[a-z][a-z-]*$').hasMatch(id)) throw FormatException('Not a region: $id');
    return RegionInfo(
      id,
      j['name'] as String,
      [for (final p in j['prefixes'] as List<dynamic>? ?? const []) p as String],
      (center[0] as num).toDouble(),
      (center[1] as num).toDouble(),
      (j['radius'] as num? ?? 20).toDouble() * 1000,
      [for (final v in j['rail_box'] as List<dynamic>) (v as num).toDouble()],
      j['from'] as String,
      j['until'] as String,
      {for (final k in PackKind.values) k: PackFile.fromJson(files[k.name] as Map<String, dynamic>)},
    );
  }

  final String id, name;

  /// How stops of the city begin, as "Karlsruhe". On the screen that is left out.
  final List<String> prefixes;
  final double lat, lon;

  /// Metres around the middle in which the region has everything that stops there.
  final double radius;
  bool hasAll(double lat, double lon) => distance(lat, lon, this.lat, this.lon) < radius;

  /// South, west, north, east: in here the region has every train. Of the places farther away it
  /// knows only the trains that also come here.
  final List<double> box;

  /// First and last day of the timetable, as "2026-12-24".
  final String from, until;
  final Map<PackKind, PackFile> files;

  bool contains(double lat, double lon) => lat > box[0] && lon > box[1] && lat < box[2] && lon < box[3];

  int get size => files.values.fold(0, (a, f) => a + f.size);

  /// Whether this timetable reaches farther, or as far and was made later.
  bool isNewerThan(RegionInfo other) => (until, from).toString().compareTo((other.until, other.from).toString()) > 0;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'prefixes': prefixes,
    'center': [lat, lon],
    'radius': radius / 1000,
    'rail_box': box,
    'from': from,
    'until': until,
    'files': {for (final e in files.entries) e.key.name: e.value.toJson()},
  };
}

/// The regions that can be downloaded.
List<RegionInfo> readCatalog(String text) {
  final j = jsonDecode(text) as Map<String, dynamic>;
  // A later app may know more.
  if (j['format'] != 1) throw FormatException('Unknown catalog format ${j['format']}');
  return [for (final r in j['regions'] as List<dynamic>) RegionInfo.fromJson(r as Map<String, dynamic>)];
}

/// A region in memory, still packed.
typedef RegionBytes = ({RegionInfo info, Uint8List pack, Uint8List shapes, Uint8List streets});

/// Keeps the regions on the phone. A description, ID.json, is written after its files, so what it
/// names is complete. An update waits as ID.next.json until nobody follows a journey any more:
/// the numbers of trips change with every timetable.
class Packs {
  Packs(this.dir, {Future<Uint8List> Function(String name)? asset, this.fetch = download}) : _asset = asset ?? _bundled;

  static Future<Packs> open() async => Packs(Directory('${(await getApplicationSupportDirectory()).path}/regions'));

  /// Where the files of all regions lie, and catalog.json.
  static const source = 'https://github.com/UNTITLED-CAT/TRANSI/releases/download/data/';

  /// The region that comes with the app.
  static const builtIn = 'karlsruhe';

  final Directory dir;
  final Future<Uint8List> Function(String name) _asset;

  /// Null when the source does not answer. [progress] tells the bytes that have arrived.
  final Future<Uint8List?> Function(String name, {void Function(int bytes)? progress}) fetch;

  static Future<Uint8List> _bundled(String name) async =>
      (await rootBundle.load('packages/transit_core/assets/$name')).buffer.asUint8List();

  File _file(String name) => File('${dir.path}/$name');

  RegionInfo? _read(String name) {
    final file = _file(name);
    if (!file.existsSync()) return null;
    try {
      return RegionInfo.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>);
    } on Object {
      file.deleteSync();
      return null;
    }
  }

  void _write(String name, Map<String, Object> content) => _put(name, utf8.encode(jsonEncode(content)));

  void _put(String name, List<int> bytes) {
    dir.createSync(recursive: true);
    final part = _file('$name.part')..writeAsBytesSync(bytes, flush: true);
    part.renameSync(_file(name).path);
  }

  Future<RegionInfo> _own() async =>
      RegionInfo.fromJson(jsonDecode(utf8.decode(await _asset('$builtIn.json'))) as Map<String, dynamic>);

  /// The state of a region on this phone, or null. An app that was updated may bring newer data
  /// than those that were downloaded.
  Future<RegionInfo?> installed(String id) async {
    final got = _read('$id.json');
    if (id != builtIn) return got;
    final own = await _own();
    return got == null || own.isNewerThan(got) ? own : got;
  }

  /// All regions that are on the phone.
  Future<List<RegionInfo>> all() async {
    final ids = {
      builtIn,
      if (dir.existsSync())
        for (final f in dir.listSync())
          if (RegExp(r'([a-z-]+)\.json$').firstMatch(f.path) case final m? when !f.path.endsWith('.next.json')) m[1]!,
    };
    return [for (final id in ids) ?await installed(id)];
  }

  /// The update that waits, if there is one.
  RegionInfo? waiting(String id) => _read('$id.next.json');

  /// Reads a region for the start of the app. With [update] an update that waits is taken first.
  /// Whatever is wrong with the files, the region of the app itself is always there.
  Future<RegionBytes> load(String id, {bool update = false}) async {
    if (update) {
      if (waiting(id) case final next?) {
        _write('$id.json', next.toJson());
        _file('$id.next.json').deleteSync();
      }
      _sweep();
    }
    final info = await installed(id);
    try {
      if (info != null) return await _bytes(info);
    } on Object {
      final broken = _file('$id.json');
      if (broken.existsSync()) broken.deleteSync();
    }
    return _bytes(await installed(builtIn) ?? await _own());
  }

  Future<RegionBytes> _bytes(RegionInfo info) async {
    Future<Uint8List> file(PackKind kind) async {
      final f = info.files[kind]!, got = _file(f.name);
      if (got.existsSync() && got.lengthSync() == f.size) return got.readAsBytes();
      final own = await _own();
      if (own.files[kind]!.sha256 == f.sha256) return _asset('$builtIn.${kind.name}');
      throw FileSystemException('Missing', f.name);
    }

    return (
      info: info,
      pack: await file(PackKind.pack),
      shapes: await file(PackKind.shapes),
      streets: await file(PackKind.streets),
    );
  }

  /// Files that no region names any more.
  void _sweep() {
    if (!dir.existsSync()) return;
    final files = dir.listSync().whereType<File>().toList(), used = <String>{};
    String name(File f) => f.uri.pathSegments.last;
    for (final f in files) {
      if (name(f).endsWith('.json')) used.addAll([...?_read(name(f))?.files.values.map((x) => x.name)]);
    }
    for (final f in files) {
      if (!name(f).endsWith('.json') && !used.contains(name(f))) f.deleteSync();
    }
  }

  Future<List<RegionInfo>?> catalog() async {
    final body = await fetch('catalog.json');
    if (body == null) return null;
    try {
      return readCatalog(utf8.decode(body));
    } on Object {
      return null;
    }
  }

  /// The files of [info] that are not on the phone yet.
  Future<List<PackFile>> missing(RegionInfo info) async {
    final own = await _own();
    return [
      for (final MapEntry(key: kind, value: f) in info.files.entries)
        if (!(_file(f.name).existsSync() && _file(f.name).lengthSync() == f.size) &&
            own.files[kind]!.sha256 != f.sha256)
          f,
    ];
  }

  /// Downloads what is missing and checks it. With [later] the region is only put ready, for the
  /// next [load] with an update. False: it did not work, and nothing has changed.
  Future<bool> install(RegionInfo info, {bool later = false, void Function(double share)? progress}) async {
    final files = await missing(info), all = files.fold(0, (a, f) => a + f.size);
    var done = 0;
    for (final f in files) {
      final body = await fetch(f.name, progress: (n) => progress?.call((done + n) / all));
      if (body == null || body.length != f.size) return false;
      if (await _sum(body) != f.sha256) return false;
      _put(f.name, body);
      done += f.size;
    }
    try {
      final b = await _bytes(info);
      await _try(b.pack, b.shapes);
    } on Object {
      return false;
    }
    _write(later ? '${info.id}.next.json' : '${info.id}.json', info.toJson());
    return true;
  }

  // Outside of [install]: an isolate cannot be given what tells the progress to the screen.
  static Future<String> _sum(Uint8List body) => Isolate.run(() => sha256.convert(body).toString());

  static Future<void> _try(Uint8List pack, Uint8List shapes) => Isolate.run(() {
    RegionData.parse(pack, shapes);
  });

  void remove(String id) {
    for (final n in ['$id.json', '$id.next.json']) {
      if (_file(n).existsSync()) _file(n).deleteSync();
    }
    _sweep();
  }

  static Future<Uint8List?> download(String name, {void Function(int bytes)? progress, String from = source}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = Online.agent;
    try {
      final request = await client.getUrl(Uri.parse('$from$name'));
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) return null;
      final body = BytesBuilder(copy: false);
      await for (final part in response.timeout(const Duration(seconds: 30))) {
        body.add(part);
        progress?.call(body.length);
      }
      Online.received += body.length;
      return body.takeBytes();
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
