import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:transit_core/transit_core.dart';

import 'clock.dart';
import 'online.dart';

/// A square of the map or of the timetable at the source: its file, and how large each part of it
/// is. See server/build_squares.py and build_times.py of the core.
class SquareFile {
  SquareFile._(this.name, this.parts) : _starts = _sums(parts);

  factory SquareFile.fromJson(Map<String, dynamic> j) {
    final name = j['name'] as String;
    if (!RegExp(r'^[a-z0-9-]+\.(map|times)$').hasMatch(name)) throw FormatException('Not a square: $name');
    return SquareFile._(name, [for (final n in j['parts'] as List<dynamic>) n as int]);
  }

  static List<int> _sums(List<int> parts) {
    var at = 0;
    return [for (final n in parts) (at += n) - n];
  }

  final String name;
  final List<int> parts, _starts;

  int start(int part) => _starts[part];
}

/// Which squares there are.
class SquareIndex {
  SquareIndex.read(String text) {
    final j = jsonDecode(text) as Map<String, dynamic>;
    if (j['format'] != 1) throw FormatException('Unknown map format ${j['format']}');
    far = SquareFile.fromJson(j['far'] as Map<String, dynamic>);
    for (final MapEntry(key: at, value: v) in (j['squares'] as Map<String, dynamic>).entries) {
      final [x, y] = at.split('-').map(int.parse).toList();
      squares[(x, y)] = SquareFile.fromJson(v as Map<String, dynamic>);
    }
  }

  late final SquareFile far;
  final squares = <(int, int), SquareFile>{};
}

/// A piece of the map that can be fetched by itself: tile [x], [y] of [zoom].
typedef _Piece = ({int zoom, int x, int y});

/// Fetches the map where somebody looks at it, and keeps it on the phone: what was seen once is
/// there without internet too. It lays the pieces into [streets].
class MapSquares {
  MapSquares(this.dir, this.streets, {this.fetch = download});

  static Future<MapSquares> open(Streets streets) async =>
      MapSquares(Directory('${(await getApplicationSupportDirectory()).path}/map'), streets);

  static const source = 'https://github.com/UNTITLED-CAT/TRANSI/releases/download/map/';

  /// Zooms of the pieces: all together, a whole square, and a part of one with every street.
  static const _far = 0, _mid = 9, _near = 12;

  /// So much of the map stays on the phone.
  static const limit = 300 << 20;

  /// Pieces in memory. A screen shows up to six of the small ones.
  static const _most = 90;

  final Directory dir;
  final Streets streets;

  /// Null when the source does not answer.
  final Future<Uint8List?> Function(String name, {int from, int? size}) fetch;

  /// Whether something may be fetched now.
  bool allowed = false;

  SquareIndex? _index;
  bool _opened = false, _gone = false;
  int _indexAt = 0, _indexTried = 0;

  /// In memory, the ones that were wanted least recently first. Null: there is nothing.
  final _here = <_Piece, Streets?>{};
  final _busy = <_Piece>{};
  final _failed = <_Piece, int>{};
  List<_Piece> _wanted = const [];
  Timer? _soon;
  (double, double, double, double, double)? _view;

  /// The map shows this part of the world at this zoom; the edges are shares of the world.
  void show(double zoom, double west, double north, double east, double south) {
    final view = (zoom, west, north, east, south);
    if (view == _view || _gone) return;
    _view = view;
    _soon ??= Timer(const Duration(milliseconds: 150), () {
      _soon = null;
      unawaited(_look());
    });
  }

  /// Looks again at what is missing, for instance when the network has changed.
  void retry() {
    _failed.clear();
    _indexTried = 0;
    unawaited(_look());
  }

  List<_Piece> _need(double zoom, double west, double north, double east, double south) {
    final out = <_Piece>[(zoom: _far, x: 0, y: 0)];
    void grid(int z) {
      final n = 1 << z, some = <_Piece>[];
      for (var y = (north * n).floor(); y <= (south * n).floor(); y++) {
        for (var x = (west * n).floor(); x <= (east * n).floor(); x++) {
          some.add((zoom: z, x: x, y: y));
        }
      }
      final mx = (west + east) / 2 * n - .5, my = (north + south) / 2 * n - .5;
      double way(_Piece p) => (p.x - mx) * (p.x - mx) + (p.y - my) * (p.y - my);
      out.addAll(some..sort((a, b) => way(a).compareTo(way(b))));
    }

    // A little before the map needs them.
    if (zoom >= 10) grid(_mid);
    if (zoom >= 12.7) grid(_near);
    return out;
  }

  /// Whether the map already has what can be seen of a piece, for instance from the file of the
  /// region.
  bool _has(_Piece p) {
    final (zoom, k) = p.zoom == _mid ? (11, 4) : (15, 8);
    final n = 1 << zoom;
    final (_, west, north, east, south) = _view!;
    return streets
            .level(zoom)
            ?.has(
              math.max(p.x * k, (west * n).floor()),
              math.max(p.y * k, (north * n).floor()),
              math.min((p.x + 1) * k, (east * n).floor() + 1),
              math.min((p.y + 1) * k, (south * n).floor() + 1),
            ) ??
        false;
  }

  /// The file with a piece, and which part of that. Null: there is none.
  (SquareFile, int)? _find(_Piece p) {
    final index = _index!;
    if (p.zoom == _far) return (index.far, 0);
    final up = p.zoom - _mid, square = index.squares[(p.x >> up, p.y >> up)];
    if (square == null) return null;
    final part = p.zoom == _mid ? 0 : 1 + (p.y & 7) * 8 + (p.x & 7);
    return part < square.parts.length && square.parts[part] > 0 ? (square, part) : null;
  }

  Future<void> _look() async {
    if (_gone || _view == null) return;
    if (!await _ready() || _gone) return;
    final (zoom, west, north, east, south) = _view!;
    _wanted = _need(zoom, west, north, east, south);
    for (final p in _wanted) {
      if (_here.containsKey(p)) {
        final had = _here.remove(p);
        _here[p] = had;
      }
    }
    _next();
  }

  /// Reads which squares there are, from the phone and once a day from the source.
  Future<bool> _ready() async {
    final file = File('${dir.path}/map.json');
    if (!_opened) {
      _opened = true;
      try {
        if (file.existsSync()) {
          _index = SquareIndex.read(file.readAsStringSync());
          _indexAt = file.lastModifiedSync().millisecondsSinceEpoch ~/ 1000;
        }
      } on Object {
        // It will be fetched again.
      }
      _tidy();
    }
    if (allowed && now() - _indexAt > 86400 && now() - _indexTried > 60) {
      _indexTried = now();
      final body = await fetch('map.json');
      if (body != null) {
        try {
          _index = SquareIndex.read(utf8.decode(body));
          _indexAt = now();
          _put('map.json', body);
        } on Object {
          // Made for a later app: what is on the phone stays in use.
        }
      }
    }
    return _index != null;
  }

  void _next() {
    for (final p in _wanted) {
      if (_busy.length >= 3) return;
      if (_here.containsKey(p) || _busy.contains(p)) continue;
      if (now() - (_failed[p] ?? -1 << 40) < 60) continue;
      final at = _find(p);
      if (at == null || p.zoom != _far && _has(p)) continue;
      _busy.add(p);
      unawaited(
        _load(p, at.$1, at.$2).whenComplete(() {
          _busy.remove(p);
          if (!_gone) _next();
        }),
      );
    }
  }

  static String _nameOf(_Piece p) => '${p.zoom}-${p.x}-${p.y}';

  Future<void> _load(_Piece p, SquareFile file, int part) async {
    final print = file.name.split('-').last.split('.').first, name = '${_nameOf(p)}.$print';
    var body = _read(name);
    if (body == null && allowed) {
      body = p.zoom == _far
          ? await fetch(file.name)
          : await fetch(file.name, from: file.start(part), size: file.parts[part]);
      if (body != null && !_gone) _put(name, body, instead: _nameOf(p));
    }
    // An older one is better than none.
    body ??= _older(p);
    if (_gone) return;
    if (body == null) {
      _failed[p] = now();
      return;
    }
    try {
      final parts = p.zoom == _far ? file.parts : [body.length];
      final pieces = [for (final raw in await _unpack(body, parts)) Streets.read(raw)];
      if (_gone) return;
      for (final s in pieces) {
        streets.add(s);
      }
      _here[p] = pieces.firstOrNull;
      _forget();
    } on Object {
      _failed[p] = now();
      final broken = File('${dir.path}/$name');
      if (broken.existsSync()) broken.deleteSync();
    }
  }

  static Future<List<Uint8List>> _unpack(Uint8List body, List<int> parts) => Isolate.run(() {
    var at = 0;
    return [
      for (final n in parts)
        if (Uint8List.sublistView(body, at, at += n) case final part when n > 0) Uint8List.fromList(gzip.decode(part)),
    ];
  });

  void _forget() {
    for (final p in _here.keys.toList()) {
      if (_here.length <= _most) return;
      if (p.zoom != _near || _wanted.contains(p)) continue;
      if (_here.remove(p) case final s?) streets.remove(s);
    }
  }

  // On the phone --------------------------------------------------------------------------

  Uint8List? _read(String name) {
    final file = File('${dir.path}/$name');
    if (!file.existsSync()) return null;
    // The time of a file says when it was used last.
    file.setLastModifiedSync(DateTime.now());
    return file.readAsBytesSync();
  }

  Uint8List? _older(_Piece p) {
    if (p.zoom == _far) return null; // its parts are not known any more
    final old = _files().where((f) => _isOf(f, _nameOf(p))).firstOrNull;
    return old?.readAsBytesSync();
  }

  static bool _isOf(File f, String piece) => f.uri.pathSegments.last.startsWith('$piece.');

  void _put(String name, Uint8List body, {String? instead}) {
    dir.createSync(recursive: true);
    if (instead != null) _files().where((f) => _isOf(f, instead)).forEach((f) => f.deleteSync());
    File('${dir.path}/$name.part')
      ..writeAsBytesSync(body)
      ..renameSync('${dir.path}/$name');
  }

  List<File> _files() => dir.existsSync() ? dir.listSync().whereType<File>().toList() : const [];

  /// Bytes on the phone.
  int get size => _files().fold(0, (a, f) => a + f.lengthSync());

  /// Takes away what was not looked at for the longest time.
  void _tidy() {
    var all = size;
    if (all <= limit) return;
    final files = _files().where((f) => !f.path.endsWith('map.json')).toList()
      ..sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for (final f in files) {
      if (all <= limit * .8) return;
      all -= f.lengthSync();
      f.deleteSync();
    }
  }

  /// Takes everything off the phone but what is on the screen.
  void clear() {
    for (final f in _files()) {
      if (!f.path.endsWith('map.json')) f.deleteSync();
    }
  }

  void dispose() {
    _gone = true;
    _soon?.cancel();
  }

  /// Reads [size] bytes of a file at the source, or all of it.
  static Future<Uint8List?> download(String name, {int from = 0, int? size, String source = source}) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false
      ..userAgent = Online.agent;
    try {
      final request = await client.getUrl(Uri.parse('$source$name'));
      if (size != null) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-${from + size - 1}');
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != (size == null ? 200 : 206)) return null;
      final body = BytesBuilder(copy: false);
      await response.forEach(body.add).timeout(const Duration(seconds: 60));
      Online.received += body.length;
      return size == null || body.length == size ? body.takeBytes() : null;
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }
}
