import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// What a shape of the street map is. The numbers are those of server/build_streets.py.
enum StreetKind {
  built(0),
  forest(1),
  green(2),
  water(3),
  plaza(4),
  building(5),
  platform(6),
  stream(8, named: true),
  river(9, named: true),
  drive(16, named: true),
  track(17, named: true),
  footway(18, named: true),
  service(19, named: true),
  walk(20, named: true),
  street(21, named: true),
  tertiary(22, named: true),
  secondary(23, named: true),
  primary(24, named: true),
  trunk(25, named: true),
  motorway(26, named: true),
  link(27, named: true),

  /// Tracks of trains with passengers and long ones are [rail], sidings of some length
  /// [railMore], and [railAll] are the others. Each is one piece from switch to switch. Trams have all their tracks in [tram], and those that are closed
  /// for works in [tramClosed].
  rail(32),
  railMore(33),
  railAll(34),
  tram(35),
  tramClosed(36);

  const StreetKind(this.id, {this.named = false});

  final int id;
  final bool named;

  bool get isArea => id < 8;
}

/// Where a line runs: a bridge lies over everything else, a tunnel below.
enum StreetDeck { ground, bridge, tunnel }

enum StreetPlaceKind { city, town, village, hamlet, district, quarter, square }

/// A name on the map. [x] and [y] are shares of the world in Web Mercator.
class StreetPlace {
  const StreetPlace(this.kind, this.name, this.people, this.x, this.y);

  final StreetPlaceKind kind;
  final String name;
  final int people;
  final double x, y;

  /// The same place in another piece of the map has the same.
  _PlaceKey get _key => (kind, name, (x * 8192).round(), (y * 8192).round());
}

typedef _PlaceKey = (StreetPlaceKind, String, int, int);

/// A stop that is closed for works. The timetable does not know it any more.
class ClosedStop {
  const ClosedStop(this.name, this.lat, this.lon, this.note);

  final String name;
  final double lat, lon;

  /// What the mappers wrote about it, in the language of the place. May be empty.
  final String note;
}

/// Lines, or rings of areas, of one kind in one tile.
class StreetShapes {
  const StreetShapes(this.points, this.ends, this.names);

  /// x and y in turn, in units from the corner of the tile.
  final Float32List points;

  /// For each line the index in [points] after its last number.
  final Uint32List ends;

  /// For each line the number of its name, 0 for none. Empty for kinds without names.
  final Uint32List names;

  int get length => ends.length;
  int start(int i) => i == 0 ? 0 : ends[i - 1];
}

/// A square of the map. Its content is unpacked only when somebody asks for a kind.
class StreetTile {
  StreetTile._(this.level, this.names, this.x, this.y, this.west, this.north, this.east, this.south, this._bytes);

  final StreetLevel level;

  /// What the numbers in [StreetShapes.names] mean.
  final List<String> names;
  final int x, y;

  /// How far the content reaches, in tiles from the origin of the world.
  final double west, north, east, south;
  final Uint8List _bytes;

  late final Map<int, (int, int)> _groups = () {
    final out = <int, (int, int)>{}, r = _Reader(_bytes);
    while (r.at < _bytes.length) {
      final kind = r.next(), size = r.next();
      out[kind] = (r.at, r.at + size);
      r.at += size;
    }
    return out;
  }();

  bool has(StreetKind kind, [StreetDeck deck = StreetDeck.ground]) => _groups.containsKey(kind.id | deck.index << 6);

  StreetShapes? shapes(StreetKind kind, [StreetDeck deck = StreetDeck.ground]) {
    final group = _groups[kind.id | deck.index << 6];
    if (group == null) return null;
    final r = _Reader(_bytes, group.$1), n = r.next();
    final ends = Uint32List(n), names = Uint32List(kind.named ? n : 0);
    // A number takes a byte at least.
    final points = Float32List(group.$2 - r.at);
    var size = 0, fx = 0, fy = 0;
    for (var i = 0; i < n; i++) {
      if (kind.named) names[i] = r.next();
      var x = fx, y = fy;
      for (var k = 0, count = r.next(); k < count; k++) {
        points[size++] = (x += r.signed()).toDouble();
        points[size++] = (y += r.signed()).toDouble();
        if (k == 0) (fx, fy) = (x, y);
      }
      ends[i] = size;
    }
    return StreetShapes(Float32List.sublistView(points, 0, size), ends, names);
  }
}

/// The map at one grade of detail.
class StreetLevel {
  StreetLevel._(this.zoom, this.from, this.units, this.areas);

  /// Zoom of the tiles, and the zoom of the map from which this level is meant to be used.
  final int zoom;
  final double from;

  /// Units along the side of a tile.
  final int units;

  /// What the file says that the level covers, in tiles: (x0, y0, x1, y1), the last ones
  /// excluded. Empty: all that the map has.
  final List<(int, int, int, int)> areas;

  /// Where every tile is complete, also those that came with other pieces.
  final covers = <(int, int, int, int)>[];

  final _tiles = <int, StreetTile>{};

  /// Tiles at the rim of one file that gave way to the complete ones of another.
  final _under = <int, StreetTile>{};
  var _reach = 0;

  /// Whether all tiles from (x0, y0) up to but without (x1, y1) are there.
  bool has(int x0, int y0, int x1, int y1) {
    var rest = [(x0, y0, x1, y1)];
    for (final (a, b, c, d) in covers) {
      if (rest.isEmpty) break;
      rest = [
        for (final (l, t, r, u) in rest)
          if (a >= r || c <= l || b >= u || d <= t)
            (l, t, r, u)
          else ...[
            if (t < b) (l, t, r, b),
            if (d < u) (l, d, r, u),
            if (l < a) (l, math.max(t, b), a, math.min(u, d)),
            if (c < r) (c, math.max(t, b), r, math.min(u, d)),
          ],
      ];
    }
    return rest.isEmpty;
  }

  bool _isWhole(StreetTile t) => covers.any((c) => t.x >= c.$1 && t.y >= c.$2 && t.x < c.$3 && t.y < c.$4);

  void _add(StreetLevel piece) {
    for (final MapEntry(key: at, value: t) in piece._tiles.entries) {
      final had = _tiles[at];
      if (had != null && _isWhole(had)) continue;
      if (had != null) _under[at] = had;
      _tiles[at] = t;
    }
    covers.addAll(piece.covers);
    _reach = math.max(_reach, piece._reach);
  }

  void _remove(StreetLevel piece) {
    piece.covers.forEach(covers.remove);
    for (final MapEntry(key: at, value: t) in piece._tiles.entries) {
      if (!identical(_tiles[at], t)) continue;
      final under = _under.remove(at);
      under == null ? _tiles.remove(at) : _tiles[at] = under;
    }
  }

  Iterable<StreetTile> get tiles => _tiles.values;

  /// Tiles with content between these edges, given in tiles from the origin of the world.
  Iterable<StreetTile> within(double x0, double y0, double x1, double y1) sync* {
    for (var y = y0.floor() - _reach; y <= y1.floor() + _reach; y++) {
      for (var x = x0.floor() - _reach; x <= x1.floor() + _reach; x++) {
        final t = _tiles[x << 20 | y];
        if (t != null && t.west < x1 && t.east > x0 && t.north < y1 && t.south > y0) yield t;
      }
    }
  }
}

/// A street map that needs no internet, made by server/build_streets.py. It can grow by pieces
/// from server/build_squares.py, which are such maps too.
class Streets {
  Streets._(this.attribution, this.area, this.levels, this._places, this._closed);

  factory Streets.read(Uint8List unpacked) {
    final r = _Reader(unpacked);
    final head = jsonDecode(r.text()) as Map<String, dynamic>;
    if (head['format'] != 1) throw FormatException('Unknown streets format ${head['format']}');
    final names = ['', ...r.text().split('\n')], units = head['units'] as int;
    final levels = [
      for (final v in (head['levels'] as List<dynamic>).cast<Map<String, dynamic>>())
        StreetLevel._(v['tiles'] as int, (v['from'] as num).toDouble(), units, [
          for (final a in (v['areas'] as List<dynamic>).cast<List<dynamic>>())
            (a[0] as int, a[1] as int, a[2] as int, a[3] as int),
        ]),
    ];
    final world = math.pow(2, levels.last.zoom) * units;
    final places = [
      for (var n = r.next(); n > 0; n--)
        StreetPlace(
          StreetPlaceKind.values[r.next()],
          names[r.next()],
          r.next() * 100,
          r.next() / world,
          r.next() / world,
        ),
    ];
    for (final level in levels) {
      final rows = <(int, int, List<int>, int)>[];
      var x = 0, y = 0;
      for (var n = r.next(); n > 0; n--) {
        x += r.signed();
        y += r.signed();
        rows.add((x, y, [for (var i = 0; i < 4; i++) r.next()], r.next()));
      }
      for (final (x, y, over, size) in rows) {
        level._tiles[x << 20 | y] = StreetTile._(
          level,
          names,
          x,
          y,
          x - over[0] / 16,
          y - over[1] / 16,
          x + 1 + over[2] / 16,
          y + 1 + over[3] / 16,
          Uint8List.sublistView(unpacked, r.at, r.at += size),
        );
        level._reach = math.max(level._reach, (over.reduce(math.max) / 16).ceil());
      }
    }
    if (r.at != unpacked.length) throw const FormatException('The streets have extra bytes at their end');
    final area = [for (final v in head['area'] as List<dynamic>) (v as num).toDouble()];
    final closed = [
      for (final s in (head['closed'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>())
        ClosedStop(
          s['name'] as String,
          (s['lat'] as num).toDouble(),
          (s['lon'] as num).toDouble(),
          s['note'] as String,
        ),
    ];
    places.sort(_order);
    // Near its edges the map fades, so it is not complete there.
    final rim = (area[2] - area[0]) * fading;
    for (final level in levels) {
      final n = 1 << level.zoom;
      int up(double v) => ((v + rim) * n).ceil();
      int down(double v) => ((v - rim) * n).floor();
      level.covers.addAll(
        level.areas.isEmpty ? [(up(area[0]), up(area[1]), down(area[2]), down(area[3]))] : level.areas,
      );
      level.covers.removeWhere((c) => c.$1 >= c.$3 || c.$2 >= c.$4);
    }
    return Streets._(head['attribution'] as String, (area[0], area[1], area[2], area[3]), levels, places, closed);
  }

  /// The share of its width over which a map becomes empty ground at each of its edges.
  static const fading = .035;

  /// Must be shown wherever the map is.
  final String attribution;

  /// Where the data of the file itself end: west, north, east and south as shares of the world.
  final (double, double, double, double) area;

  /// From the coarsest to the finest.
  final List<StreetLevel> levels;
  final List<StreetPlace> _places;
  final List<ClosedStop> _closed;
  final _pieces = <Streets>{};

  /// Told of every part of the map that changed, as [area] is given, and of the zooms of the levels
  /// that have more there now. Without zooms something was taken away.
  final listeners = <void Function((double, double, double, double) area, Set<int>? zooms)>[];

  /// The important ones first.
  late List<StreetPlace> places = _places;

  /// How many times each of the [places] is in the file and in the pieces: a city is in the pieces of
  /// several zooms.
  late final _times = _count(_places);

  static Map<_PlaceKey, int> _count(List<StreetPlace> places) {
    final out = <_PlaceKey, int>{};
    for (final p in places) {
      out.update(p._key, (n) => n + 1, ifAbsent: () => 1);
    }
    return out;
  }

  static int _order(StreetPlace a, StreetPlace b) {
    final kinds = a.kind.index - b.kind.index;
    return kinds != 0 ? kinds : b.people - a.people;
  }

  /// Stops that are closed for works.
  late List<ClosedStop> closed = _closed;

  /// Lays more of the map beside what is there, or finer over coarser.
  void add(Streets piece) {
    if (!_pieces.add(piece)) return;
    final zooms = {for (final p in piece.levels) p.zoom};
    for (final p in piece.levels) {
      var own = levels.where((l) => l.zoom == p.zoom).firstOrNull;
      if (own == null) {
        // Not a level of the file, so it is no ground to fall back on: see [StreetLevel.areas].
        own = StreetLevel._(p.zoom, p.from, p.units, p.areas);
        levels
          ..add(own)
          ..sort((a, b) => a.zoom - b.zoom);
      }
      own._add(p);
    }
    _addPlaces(piece._places);
    _changed(piece, zooms);
  }

  /// The level with tiles of this zoom, if there is one.
  StreetLevel? level(int zoom) => levels.where((l) => l.zoom == zoom).firstOrNull;

  void remove(Streets piece) {
    if (!_pieces.remove(piece)) return;
    for (final p in piece.levels) {
      levels.firstWhere((l) => l.zoom == p.zoom)._remove(p);
    }
    _removePlaces(piece._places);
    _changed(piece, null);
  }

  /// Puts new places among the others. Both lists are in order already: to sort all of them for
  /// every piece would hold up the screen, there are tens of thousands.
  void _addPlaces(List<StreetPlace> more) {
    final fresh = <StreetPlace>[];
    for (final p in more) {
      final n = _times[p._key] ?? 0;
      _times[p._key] = n + 1;
      if (n == 0) fresh.add(p);
    }
    if (fresh.isEmpty) return;
    final had = places, out = <StreetPlace>[];
    var i = 0;
    for (final p in fresh) {
      while (i < had.length && _order(had[i], p) <= 0) {
        out.add(had[i++]);
      }
      out.add(p);
    }
    places = out..addAll(had.skip(i));
  }

  void _removePlaces(List<StreetPlace> less) {
    final gone = <_PlaceKey>{};
    for (final p in less) {
      final n = _times[p._key]!;
      n > 1 ? _times[p._key] = n - 1 : _times.remove(p._key);
      if (n == 1) gone.add(p._key);
    }
    if (gone.isEmpty) return;
    places = [
      for (final p in places)
        if (!gone.contains(p._key)) p,
    ];
  }

  void _changed(Streets piece, Set<int>? zooms) {
    if (piece._closed.isNotEmpty) {
      final seen = <(String, int, int)>{};
      closed = [
        for (final s in [..._closed, for (final p in _pieces) ...p._closed])
          if (seen.add((s.name, (s.lat * 1e4).round(), (s.lon * 1e4).round()))) s,
      ];
    }
    for (final tell in [...listeners]) {
      tell(piece.area, zooms);
    }
  }

  /// A place on the map as shares of the world in Web Mercator.
  static (double, double) project(double lat, double lon) {
    final s = math.sin(lat * math.pi / 180);
    return (lon / 360 + .5, .5 - math.log((1 + s) / (1 - s)) / (4 * math.pi));
  }

  /// Latitude and longitude of what [project] gave.
  static (double, double) unproject(double x, double y) =>
      ((2 * math.atan(math.exp((1 - 2 * y) * math.pi)) - math.pi / 2) * 180 / math.pi, (x - .5) * 360);
}

class _Reader {
  _Reader(this.bytes, [this.at = 0]);

  final Uint8List bytes;
  int at;

  int next() {
    var v = 0, shift = 0;
    while (true) {
      final x = bytes[at++];
      v |= (x & 127) << shift;
      if (x < 128) return v;
      shift += 7;
    }
  }

  int signed() {
    final v = next();
    return v.isEven ? v >> 1 : -(v >> 1) - 1;
  }

  String text() {
    final size = next();
    return utf8.decode(Uint8List.sublistView(bytes, at, at += size));
  }
}
