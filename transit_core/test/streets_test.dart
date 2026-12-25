import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

void main() {
  final file = File('assets/karlsruhe.streets');
  final streets = Streets.read(Uint8List.fromList(gzip.decode(file.readAsBytesSync())));
  final fine = streets.levels.last;

  /// Tiles around a place, and the place itself in tiles.
  (double, double, Iterable<StreetTile>) around(StreetLevel level, double lat, double lon) {
    final (x, y) = Streets.project(lat, lon);
    final n = math.pow(2, level.zoom);
    return (x * n, y * n, level.within(x * n - .02, y * n - .02, x * n + .02, y * n + .02));
  }

  /// Metres from a place to the nearest line of one of these kinds that has this name.
  double metresTo(String? name, double lat, double lon, List<StreetKind> kinds, {StreetLevel? level}) {
    final l = level ?? fine;
    final (px, py, tiles) = around(l, lat, lon);
    final metre = math.pow(2, l.zoom) / (40075016.7 * math.cos(lat * math.pi / 180));
    var best = double.infinity;
    for (final t in tiles) {
      for (final kind in kinds) {
        for (final deck in StreetDeck.values) {
          final s = t.shapes(kind, deck);
          for (var i = 0; i < (s?.length ?? 0); i++) {
            if (name != null && t.names[s!.names[i]] != name) continue;
            for (var k = s!.start(i); k + 3 < s.ends[i]; k += 2) {
              final ax = t.x + s.points[k] / l.units - px, ay = t.y + s.points[k + 1] / l.units - py;
              final bx = t.x + s.points[k + 2] / l.units - px, by = t.y + s.points[k + 3] / l.units - py;
              final dx = bx - ax, dy = by - ay, size = dx * dx + dy * dy;
              final along = size == 0 ? 0.0 : (-(ax * dx + ay * dy) / size).clamp(0.0, 1.0);
              final x = ax + along * dx, y = ay + along * dy;
              best = math.min(best, math.sqrt(x * x + y * y) / metre);
            }
          }
        }
      }
    }
    return best;
  }

  /// Whether a place lies in an area of this kind.
  bool inside(StreetKind kind, double lat, double lon, StreetLevel level) {
    final (px, py, tiles) = around(level, lat, lon);
    var turns = 0;
    for (final t in tiles) {
      final s = t.shapes(kind);
      final x = (px - t.x) * level.units, y = (py - t.y) * level.units;
      for (var i = 0; i < (s?.length ?? 0); i++) {
        final from = s!.start(i), to = s.ends[i];
        for (var k = from; k < to; k += 2) {
          final n = k + 2 < to ? k + 2 : from;
          final ax = s.points[k], ay = s.points[k + 1], bx = s.points[n], by = s.points[n + 1];
          if ((ay > y) == (by > y)) continue;
          if (x < ax + (y - ay) / (by - ay) * (bx - ax)) turns += by > ay ? 1 : -1;
        }
      }
    }
    return turns != 0;
  }

  const roads = [
    StreetKind.walk,
    StreetKind.street,
    StreetKind.tertiary,
    StreetKind.secondary,
    StreetKind.primary,
    StreetKind.trunk,
  ];

  test('tracks and stops that are closed for works stay on the map', () {
    expect(streets.closed.map((s) => s.name), containsAll(['Karlsruhe Lessingstraße', 'Karlsruhe Otto-Sachs-Straße']));
    for (final s in streets.closed) {
      expect(metresTo(null, s.lat, s.lon, [StreetKind.tramClosed]), lessThan(15), reason: s.name);
      expect(metresTo(null, s.lat, s.lon, [StreetKind.tram]), greaterThan(60), reason: s.name);
    }
  });

  test('known streets are where they belong', () {
    expect(metresTo('Ebertstraße', 48.9950, 8.3975, roads), lessThan(80));
    expect(metresTo('Kaiserstraße', 49.0098, 8.3990, roads), lessThan(80));
    expect(metresTo('Karl-Friedrich-Straße', 49.0066, 8.4037, roads), lessThan(80));
    expect(metresTo('Königstraße', 48.7802, 9.1785, roads), lessThan(150));
    expect(metresTo('Ebertstraße', 49.0098, 8.3990, roads), double.infinity);
  });

  test('tracks, water and woods are there at every grade of detail', () {
    for (final level in streets.levels) {
      expect(metresTo(null, 48.9935, 8.4020, [StreetKind.rail], level: level), lessThan(300));
      expect(inside(StreetKind.water, 49.0370, 8.3037, level), isTrue, reason: 'The Rhine at Maxau, ${level.zoom}');
      expect(inside(StreetKind.forest, 49.0400, 8.4200, level), isTrue, reason: 'Hardtwald, ${level.zoom}');
      expect(inside(StreetKind.water, 49.0400, 8.4200, level), isFalse);
    }
    expect(metresTo(null, 49.0098, 8.3990, [StreetKind.tram]), lessThan(80), reason: 'The tunnel below Kaiserstraße');
    expect(inside(StreetKind.building, 49.01365, 8.40440, fine), isTrue, reason: 'The palace');
  });

  test('places have their names, the important ones first', () {
    expect(streets.places.first.name, 'Stuttgart');
    final city = streets.places.singleWhere((p) => p.name == 'Karlsruhe');
    final (x, y) = Streets.project(49.007, 8.404);
    expect(city.kind, StreetPlaceKind.city);
    expect((city.x - x).abs() + (city.y - y).abs(), lessThan(1e-5));
    final names = {for (final p in streets.places) p.name};
    expect(names, containsAll(['Südweststadt', 'Durlach', 'Ettlingen', 'Bruchsal', 'Pforzheim', 'Marktplatz']));
  });

  test('all of it can be read and stays within its tiles and the region', () {
    final (west, north, east, south) = streets.area;
    for (final level in streets.levels) {
      final n = math.pow(2, level.zoom);
      for (final t in level.tiles) {
        expect(t.x, inInclusiveRange((west * n).floor() - 3, (east * n).ceil() + 3));
        expect(t.y, inInclusiveRange((north * n).floor() - 3, (south * n).ceil() + 3));
        for (final kind in StreetKind.values) {
          for (final deck in StreetDeck.values) {
            final s = t.shapes(kind, deck);
            if (s == null) continue;
            expect(s.ends.last, s.points.length);
            expect(s.names.every((i) => i < t.names.length), isTrue);
            for (var i = 0; i < s.points.length; i += 2) {
              final x = t.x + s.points[i] / level.units, y = t.y + s.points[i + 1] / level.units;
              if (x < t.west || x > t.east || y < t.north || y > t.south) fail('$kind leaves tile ${t.x} ${t.y}');
            }
          }
        }
      }
    }
  });

  test('the file stays small', () {
    expect(file.lengthSync(), lessThan(6.3e6));
    expect(streets.attribution, contains('OpenStreetMap'));
  });

  test('a map grows by pieces and gives them back', () {
    final own = Streets.read(Uint8List.fromList(gzip.decode(file.readAsBytesSync())));
    final all = File('test/map/267-175-c27abd41942e.map').readAsBytesSync();
    const sizes = [211971, 34930, 30693];
    var at = 0;
    final [mid, a, b] = [
      for (final n in sizes) Streets.read(Uint8List.fromList(gzip.decode(Uint8List.sublistView(all, at, at += n)))),
    ];
    final near = own.level(15)!, wide = own.level(11)!, tiles = near.tiles.length, places = own.places.length;
    bool has(int x, int y, int to) => near.has(x * 8, y * 8, to * 8, y * 8 + 8);
    expect(wide.has(267 * 4, 175 * 4, 268 * 4, 176 * 4), isFalse);
    expect((has(2139, 1406, 2140), near.has(17130, 11240, 17140, 11250)), (false, true));
    final told = <(double, double, double, double)>[];
    own.listeners.add((area, _) => told.add(area));
    [mid, a, b].forEach(own.add);
    expect(told, [mid.area, a.area, b.area]);
    expect(wide.has(267 * 4, 175 * 4, 268 * 4, 176 * 4), isTrue);
    // Both together, but nothing beyond.
    expect((has(2139, 1406, 2141), has(2138, 1406, 2141)), (true, false));
    expect(near.tiles.length, greaterThan(tiles + 50));
    expect(own.places.length, greaterThan(places));
    // The important ones first, also after more have come.
    final order = [for (final p in own.places) (p.kind.index, -p.people)];
    for (var i = 1; i < order.length; i++) {
      final (a, b) = (order[i - 1], order[i]);
      expect(a.$1 < b.$1 || a.$1 == b.$1 && a.$2 <= b.$2, isTrue);
    }
    expect(own.places.map((p) => p.name), containsAll(['Landau in der Pfalz', 'Karlsruhe']));
    // A tile knows the names of its own file.
    final names = [
      for (final t in b.level(15)!.tiles)
        for (final kind in StreetKind.values)
          for (final n in t.shapes(kind)?.names ?? const <int>[])
            if (n > 0) t.names[n],
    ];
    expect(names, isNotEmpty);
    [b, mid, a].forEach(own.remove);
    expect((near.tiles.length, own.places.length), (tiles, places));
    expect(wide.has(267 * 4, 175 * 4, 268 * 4, 176 * 4), isFalse);
  });
}
