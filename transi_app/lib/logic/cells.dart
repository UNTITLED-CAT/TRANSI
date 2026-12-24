import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:transit_core/transit_core.dart';

import 'app_model.dart';
import 'clock.dart';
import 'data.dart';
import 'packs.dart';
import 'squares.dart';

/// A cell of the timetable: a tile of zoom 10, about 25 km a side. It has every trip that stops in
/// it. See server/build_times.py of the core.
typedef Cell = (int x, int y);

/// A cell in memory, still packed.
typedef CellBytes = ({Cell at, Uint8List pack, Uint8List shapes});

/// The cell in which a place lies.
Cell cellAt(double lat, double lon) {
  final (x, y) = Streets.project(lat, lon);
  return ((x * 1024).floor(), (y * 1024).floor());
}

/// Which cells there are, for one timetable.
class CellIndex {
  CellIndex.read(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    if (j['format'] != 1) throw FormatException('Unknown format of cells ${j['format']}');
    source = j['source'] as String;
    for (final MapEntry(key: at, value: v) in (j['squares'] as Map<String, dynamic>).entries) {
      final [x, y] = at.split('-').map(int.parse).toList();
      squares[(x, y)] = SquareFile.fromJson(v as Map<String, dynamic>);
    }
  }

  /// The timetable that all cells come from, as [Timetable.source].
  late final String source;
  final squares = <(int, int), SquareFile>{};

  /// The file with a cell and the first of its two parts. Null: there is none.
  (SquareFile, int)? find(Cell c) {
    final file = squares[(c.$1 >> 1, c.$2 >> 1)], part = ((c.$2 & 1) * 2 + (c.$1 & 1)) * 2;
    return file != null && part + 1 < file.parts.length && file.parts[part] > 0 ? (file, part) : null;
  }
}

/// Fetches the timetable around the region cell by cell and keeps it on the phone. Only cells of the
/// very timetable of the region fit to it.
class CellStore {
  CellStore(this.dir, String source, {this.fetch = _download})
    : _source = source,
      _feed = sha256.convert(utf8.encode(source)).toString().substring(0, 8);

  static Future<CellStore> open(String source) async =>
      CellStore(Directory('${(await getApplicationSupportDirectory()).path}/times'), source);

  static Future<Uint8List?> _download(String name, {int from = 0, int? size}) =>
      MapSquares.download(name, from: from, size: size, source: Packs.source);

  /// So much of the timetable stays on the phone.
  static const limit = 60 << 20;

  final Directory dir;
  final String _source, _feed;

  /// Null when the source does not answer.
  final Future<Uint8List?> Function(String name, {int from, int? size}) fetch;

  /// Whether something may be fetched now.
  bool allowed = false;

  CellIndex? _index;
  bool _opened = false;
  int _indexAt = 0, _indexTried = 0;
  final _failed = <Cell, int>{};

  File _file(Cell c) => File('${dir.path}/${c.$1}-${c.$2}.$_feed');

  /// Tries at once what did not work before, for instance when the network has changed.
  void retry() {
    _failed.clear();
    _indexTried = 0;
  }

  /// Reads a cell from the phone, or from the source. Null when there is none, or not now.
  Future<CellBytes?> load(Cell c) async {
    final file = _file(c);
    if (file.existsSync()) {
      // The time of a file says when it was used last.
      file.setLastModifiedSync(DateTime.now());
      return _split(c, await file.readAsBytes());
    }
    if (!allowed || now() - (_failed[c] ?? -1 << 40) < 60) return null;
    if (!await _ready()) return null;
    final at = _index!.find(c);
    // The region waits for its update, or the cells do.
    if (at == null || _index!.source != _source) return null;
    final (square, part) = at;
    final pack = square.parts[part], shapes = square.parts[part + 1];
    final body = await fetch(square.name, from: square.start(part), size: pack + shapes);
    if (body == null) {
      _failed[c] = now();
      return null;
    }
    final kept = Uint8List(4 + body.length)..setAll(4, body);
    ByteData.sublistView(kept).setUint32(0, pack);
    _put(file, kept);
    _tidy();
    return _split(c, kept);
  }

  /// Whether [load] would find something for this cell, now or in a moment.
  Future<bool> has(Cell c) async =>
      _file(c).existsSync() ||
      allowed &&
          now() - (_failed[c] ?? -1 << 40) >= 60 &&
          await _ready() &&
          _index!.source == _source &&
          _index!.find(c) != null;

  /// The cells that a followed journey needs beside the region. They are on the phone since it was
  /// found, so this needs no internet.
  Future<List<CellBytes>> following(Followed? f, RegionInfo info, Timetable region) async {
    if (f == null || f.isFar || f.journey.rebind(region) != null) return const [];
    return (await Future.wait({...AppModel.cellsOf(info, f.journey)}.map(load))).nonNulls.toList();
  }

  static CellBytes _split(Cell c, Uint8List kept) {
    final pack = 4 + ByteData.sublistView(kept).getUint32(0);
    return (at: c, pack: Uint8List.sublistView(kept, 4, pack), shapes: Uint8List.sublistView(kept, pack));
  }

  Future<void>? _asking;

  /// Reads which cells there are, from the phone and once a day from the source.
  Future<bool> _ready() async {
    final file = File('${dir.path}/times.json');
    if (!_opened) {
      _opened = true;
      try {
        if (file.existsSync()) {
          _index = CellIndex.read(file.readAsStringSync());
          _indexAt = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
        }
      } on Object {
        // It will be fetched again.
      }
    }
    final old = now() - _indexAt > 86400 || _index?.source != _source && now() - _indexAt > 3600;
    if (old && now() - _indexTried > 60) {
      _indexTried = now();
      _asking = () async {
        final body = await fetch('times.json');
        if (body == null) return;
        try {
          _index = CellIndex.read(utf8.decode(body));
          _indexAt = now();
          _put(file, body);
        } on Object {
          // Made for a later app: what is on the phone stays in use.
        }
      }();
    }
    await _asking;
    return _index != null;
  }

  void _put(File file, Uint8List body) {
    dir.createSync(recursive: true);
    File('${file.path}.part')
      ..writeAsBytesSync(body, flush: true)
      ..renameSync(file.path);
  }

  List<File> _files() => dir.existsSync()
      ? [
          for (final f in dir.listSync().whereType<File>())
            if (!f.path.endsWith('times.json')) f,
        ]
      : const [];

  /// Bytes on the phone.
  int get size => _files().fold(0, (a, f) => a + f.lengthSync());

  /// Takes away what was not used for the longest time. Cells of older timetables go first.
  void _tidy() {
    var all = size;
    if (all <= limit) return;
    int order(File f) => (f.path.endsWith('.$_feed') ? 1 << 50 : 0) + f.lastModifiedSync().millisecondsSinceEpoch;
    for (final f in _files()..sort((a, b) => order(a).compareTo(order(b)))) {
      if (all <= limit * .8) return;
      all -= f.lengthSync();
      f.deleteSync();
    }
  }

  void drop(Cell c) {
    _failed[c] = now();
    if (_file(c).existsSync()) _file(c).deleteSync();
  }

  void clear() {
    for (final f in _files()) {
      f.deleteSync();
    }
  }
}

/// The cells that a part of the map touches. The edges are shares of the world, as in [Streets.project].
List<Cell> cellsIn(double west, double north, double east, double south) => [
  for (var y = (north * 1024).floor(); y <= (south * 1024).floor(); y++)
    for (var x = (west * 1024).floor(); x <= (east * 1024).floor(); x++) (x, y),
];

/// Points on the straight line between two places, about ten kilometres apart, with both ends.
List<(double, double)> between(double lat1, double lon1, double lat2, double lon2) {
  final steps = math.max(1, (distance(lat1, lon1, lat2, lon2) / 10000).ceil());
  return [for (var i = 0; i <= steps; i++) (lat1 + (lat2 - lat1) * i / steps, lon1 + (lon2 - lon1) * i / steps)];
}
