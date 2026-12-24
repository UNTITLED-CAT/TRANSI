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
}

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
  StreetTile._(this.level, this.x, this.y, this.west, this.north, this.east, this.south, this._bytes);

  final StreetLevel level;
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

  /// What the level covers, in tiles: (x0, y0, x1, y1), the last ones excluded. Empty: all.
  final List<(int, int, int, int)> areas;

  final _tiles = <int, StreetTile>{};
  var _reach = 0;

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

/// A street map of the region that needs no internet, made by server/build_streets.py.
class Streets {
  Streets._(this.attribution, this.area, this.levels, this.names, this.places, this.closed);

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
    return Streets._(
      head['attribution'] as String,
      (area[0], area[1], area[2], area[3]),
      levels,
      names,
      places,
      closed,
    );
  }

  /// Must be shown wherever the map is.
  final String attribution;

  /// Where the data end: west, north, east and south as shares of the world.
  final (double, double, double, double) area;

  /// From the coarsest to the finest.
  final List<StreetLevel> levels;
  final List<String> names;

  /// The important ones first.
  final List<StreetPlace> places;

  /// Stops that are closed for works.
  final List<ClosedStop> closed;

  /// A place on the map as shares of the world in Web Mercator.
  static (double, double) project(double lat, double lon) {
    final s = math.sin(lat * math.pi / 180);
    return (lon / 360 + .5, .5 - math.log((1 + s) / (1 - s)) / (4 * math.pi));
  }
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
