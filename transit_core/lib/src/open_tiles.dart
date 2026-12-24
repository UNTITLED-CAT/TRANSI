import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'streets.dart';

/// The street map of the whole world as others offer it: Mapbox vector tiles in the scheme of
/// OpenMapTiles. They stand in where there is no map of our own. [streetsOfTile] turns such a tile
/// into a piece of the map that [Streets.read] understands.
class OpenTiles {
  /// The zooms of the tiles that are used, each with the zoom of the map from which it is.
  static const grades = [(7, 0.0), (10, 9.4), (13, 12.0), (14, 14.4)];

  /// The tiles for a map at this zoom. The finest ones have up to 600 KB each. Who is [thrifty] gets
  /// them only so near that a screen needs one or two.
  static int gradeOf(double zoom, {bool thrifty = false}) =>
      grades.lastWhere((g) => zoom >= (thrifty && g.$1 == 14 ? 15.4 : g.$2)).$1;

  /// Has to be shown wherever these tiles are.
  static const attribution = 'OpenFreeMap © OpenMapTiles';
}

/// Units along the side of a tile.
const _units = 4096;

/// Makes a piece of the map out of an unpacked vector tile.
Uint8List streetsOfTile(Uint8List tile, int zoom, int x, int y) {
  final groups = <int, List<(int, List<int>)>>{}, names = <String, int>{'': 0};
  final places = <(StreetPlaceKind, String, int, int, int)>[];
  int number(String name) => names[name] ??= names.length;
  void add(StreetKind kind, StreetDeck deck, String name, List<int> points) =>
      (groups[kind.id | deck.index << 6] ??= []).add((kind.named ? number(name) : 0, points));

  final top = _Fields(tile);
  while (top.next()) {
    if (top.field != 3) continue;
    final layer = _Layer(top.bytes);
    final scale = _units / layer.extent;
    for (final f in layer.features) {
      final area = f.type == 3;
      if (layer.name == 'place') {
        final kind = _placeOf(f['class']), name = f.name;
        final [px, py, ...] = [
          ...f.lines(scale).firstOrNull ?? const [0, 0],
        ];
        if (kind == null || name.isEmpty || px < 0 || py < 0 || px >= _units || py >= _units) continue;
        // Ranks go from 1 for the largest. The numbers only put the places in order.
        final rank = f['rank'] is int ? f['rank']! as int : 20;
        places.add((kind, name, math.pow(1.5, math.max(0, 24 - rank)).round(), px, py));
        continue;
      }
      final what = _kindOf(layer.name, f, area: area, zoom: zoom);
      if (what == null) continue;
      final (kind, deck) = what;
      final name = kind.named ? f.name : '';
      for (final p in f.lines(scale)) {
        if (p.length >= (area ? 6 : 4)) add(kind, deck, name, p);
      }
    }
  }
  return _write(groups, names.keys.skip(1).toList(), places, names, zoom, x, y);
}

StreetPlaceKind? _placeOf(Object? kind) => switch (kind) {
  'city' => StreetPlaceKind.city,
  'town' => StreetPlaceKind.town,
  'village' => StreetPlaceKind.village,
  'hamlet' => StreetPlaceKind.hamlet,
  'suburb' => StreetPlaceKind.district,
  'quarter' || 'neighbourhood' => StreetPlaceKind.quarter,
  _ => null,
};

(StreetKind, StreetDeck)? _kindOf(String layer, _Feature f, {required bool area, required int zoom}) {
  final kind = f['class'], more = f['subclass'];
  (StreetKind, StreetDeck)? ground(StreetKind? k) => k == null ? null : (k, StreetDeck.ground);
  final deck = switch (f['brunnel']) {
    'bridge' => StreetDeck.bridge,
    'tunnel' => StreetDeck.tunnel,
    _ => StreetDeck.ground,
  };
  switch (layer) {
    case 'water' when area:
      return deck == StreetDeck.tunnel ? null : ground(StreetKind.water);
    case 'waterway' when !area:
      return deck == StreetDeck.tunnel
          ? null
          : ground(kind == 'river' || kind == 'canal' ? StreetKind.river : StreetKind.stream);
    case 'landcover' when area:
      return ground(switch (kind) {
        'wood' => StreetKind.forest,
        'grass' => StreetKind.green,
        _ => null,
      });
    case 'landuse' when area:
      return ground(switch (kind) {
        'cemetery' ||
        'pitch' ||
        'park' ||
        'stadium' ||
        'zoo' ||
        'playground' ||
        'track' ||
        'garden' => StreetKind.green,
        'military' || 'quarry' || 'dam' => null,
        _ => StreetKind.built,
      });
    case 'building' when area:
      return ground(StreetKind.building);
    case 'transportation' when area:
      return switch (more) {
        'platform' => ground(StreetKind.platform),
        _ when kind == 'path' || kind == 'pier' => ground(StreetKind.plaza),
        _ => null,
      };
    case 'transportation' || 'transportation_name' when !area:
      final street = _streetOf(kind, more, ramp: f['ramp'] == 1, side: f['service'] != null);
      if (street == null) return null;
      if (layer == 'transportation_name') return street.named ? ground(street) : null;
      // Ways in stations and car parks lead nobody through the town.
      final small = street == StreetKind.footway || street == StreetKind.service;
      return deck == StreetDeck.tunnel && small ? null : (street, deck);
    default:
      return null;
  }
}

StreetKind? _streetOf(Object? kind, Object? more, {required bool ramp, required bool side}) => switch (kind) {
  'motorway' || 'trunk' when ramp => StreetKind.link,
  'motorway' => StreetKind.motorway,
  'trunk' => StreetKind.trunk,
  'primary' => StreetKind.primary,
  'secondary' => StreetKind.secondary,
  'tertiary' => StreetKind.tertiary,
  'minor' => StreetKind.street,
  'service' => side ? StreetKind.drive : StreetKind.service,
  'track' => StreetKind.track,
  'path' when more == 'pedestrian' => StreetKind.walk,
  'path' when more != 'platform' => StreetKind.footway,
  'rail' => side ? StreetKind.railAll : StreetKind.rail,
  'transit' when more == 'tram' || more == 'light_rail' => StreetKind.tram,
  'transit' when more == 'subway' => StreetKind.rail,
  _ => null,
};

// Reading -----------------------------------------------------------------------------------

/// The fields of a protocol buffer, one after the other.
class _Fields {
  _Fields(this._all) : _data = ByteData.sublistView(_all);

  final Uint8List _all;
  final ByteData _data;
  int _at = 0, field = 0, value = 0;
  Uint8List bytes = Uint8List(0);
  double real = 0;

  int varint() {
    var v = 0, shift = 0;
    while (true) {
      final b = _all[_at++];
      v |= (b & 127) << shift;
      if (b < 128) return v;
      shift += 7;
    }
  }

  bool get more => _at < _all.length;

  bool next() {
    if (!more) return false;
    final tag = varint();
    field = tag >> 3;
    switch (tag & 7) {
      case 0:
        value = varint();
      case 1:
        real = _data.getFloat64(_at, Endian.little);
        _at += 8;
      case 2:
        final size = varint();
        bytes = Uint8List.sublistView(_all, _at, _at += size);
      case 5:
        real = _data.getFloat32(_at, Endian.little);
        _at += 4;
      default:
        throw const FormatException('Not a vector tile');
    }
    return true;
  }
}

class _Layer {
  _Layer(Uint8List bytes) {
    final f = _Fields(bytes);
    while (f.next()) {
      switch (f.field) {
        case 1:
          name = utf8.decode(f.bytes);
        case 2:
          features.add(_Feature(this, f.bytes));
        case 3:
          keys.add(utf8.decode(f.bytes));
        case 4:
          values.add(_value(f.bytes));
        case 5:
          extent = f.value;
      }
    }
  }

  static Object? _value(Uint8List bytes) {
    final f = _Fields(bytes);
    return !f.next()
        ? null
        : switch (f.field) {
            1 => utf8.decode(f.bytes),
            2 || 3 => f.real,
            6 => _signed(f.value),
            _ => f.value,
          };
  }

  String name = '';
  int extent = 4096;
  final keys = <String>[], values = <Object?>[], features = <_Feature>[];
}

int _signed(int v) => v.isEven ? v >> 1 : -(v >> 1) - 1;

class _Feature {
  _Feature(this._layer, Uint8List bytes) {
    final f = _Fields(bytes);
    while (f.next()) {
      switch (f.field) {
        case 2:
          _tags = f.bytes;
        case 3:
          type = f.value;
        case 4:
          _geometry = f.bytes;
      }
    }
  }

  final _Layer _layer;
  Uint8List _tags = Uint8List(0), _geometry = Uint8List(0);

  /// 1 for points, 2 for lines, 3 for areas.
  int type = 0;

  Object? operator [](String key) {
    final r = _Fields(_tags);
    while (r.more) {
      final k = r.varint(), v = r.varint();
      if (_layer.keys[k] == key) return _layer.values[v];
    }
    return null;
  }

  String get name => (this['name'] ?? this['name:latin'] ?? '') as String;

  /// The lines or rings, each as x and y in turn.
  Iterable<List<int>> lines(double scale) sync* {
    final r = _Fields(_geometry);
    var x = 0, y = 0, out = <int>[];
    while (r.more) {
      final command = r.varint(), what = command & 7;
      if (what == 7) continue;
      for (var n = command >> 3; n > 0; n--) {
        x += _signed(r.varint());
        y += _signed(r.varint());
        if (what == 1 && out.isNotEmpty) {
          yield out;
          out = [];
        }
        out
          ..add((x * scale).round())
          ..add((y * scale).round());
      }
    }
    if (out.isNotEmpty) yield out;
  }
}

// Writing, see server/build_streets.py -------------------------------------------------------

class _Out {
  final bytes = BytesBuilder();

  void number(int v) {
    while (v > 127) {
      bytes.addByte(v & 127 | 128);
      v >>= 7;
    }
    bytes.addByte(v);
  }

  void signed(int v) => number(v >= 0 ? v << 1 : (-v << 1) - 1);

  void text(String s) {
    final b = utf8.encode(s);
    number(b.length);
    bytes.add(b);
  }
}

Uint8List _write(
  Map<int, List<(int, List<int>)>> groups,
  List<String> texts,
  List<(StreetPlaceKind, String, int, int, int)> places,
  Map<String, int> names,
  int zoom,
  int x,
  int y,
) {
  for (final p in places) {
    if (names[p.$2] != null) continue;
    names[p.$2] = names.length;
    texts.add(p.$2);
  }
  final body = _Out(), n = 1 << zoom;
  var west = 0, north = 0, east = _units, south = _units;
  for (final kind in groups.keys.toList()..sort()) {
    final named = kind & 63 >= 8 && kind & 63 < 32, g = _Out()..number(groups[kind]!.length);
    var fx = 0, fy = 0;
    for (final (name, points) in groups[kind]!) {
      if (named) g.number(name);
      g.number(points.length ~/ 2);
      var px = fx, py = fy;
      for (var i = 0; i < points.length; i += 2) {
        final qx = points[i], qy = points[i + 1];
        g
          ..signed(qx - px)
          ..signed(qy - py);
        (px, py) = (qx, qy);
        if (i == 0) (fx, fy) = (qx, qy);
        west = math.min(west, qx);
        east = math.max(east, qx);
        north = math.min(north, qy);
        south = math.max(south, qy);
      }
    }
    final shapes = g.bytes.takeBytes();
    body
      ..number(kind)
      ..number(shapes.length)
      ..bytes.add(shapes);
  }
  final content = body.bytes.takeBytes(), out = _Out();
  out
    ..text(
      jsonEncode({
        'format': 1,
        'attribution': OpenTiles.attribution,
        'units': _units,
        'area': [x / n, y / n, (x + 1) / n, (y + 1) / n],
        'levels': [
          {
            'tiles': zoom,
            'from': OpenTiles.grades.firstWhere((g) => g.$1 == zoom, orElse: () => (zoom, zoom.toDouble())).$2,
            'areas': [
              [x, y, x + 1, y + 1],
            ],
          },
        ],
      }),
    )
    ..text(texts.join('\n'))
    ..number(places.length);
  for (final (kind, name, people, px, py) in places) {
    out
      ..number(kind.index)
      ..number(names[name]!)
      ..number(people ~/ 100)
      ..number(x * _units + px)
      ..number(y * _units + py);
  }
  int sixteenths(int units) => (units * 16 / _units).ceil();
  out
    ..number(1)
    ..signed(x)
    ..signed(y)
    ..number(sixteenths(-west))
    ..number(sixteenths(-north))
    ..number(sixteenths(east - _units))
    ..number(sixteenths(south - _units))
    ..number(content.length)
    ..bytes.add(content);
  return out.bytes.takeBytes();
}
