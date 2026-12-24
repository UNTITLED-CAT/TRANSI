import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

/// Answers of the source on an evening in Berlin, cut down to a few trips and stops.
void main() {
  final saved = jsonDecode(File('test/traffic.json').readAsStringSync()) as Map<String, dynamic>;
  int at(String time) => DateTime.parse('2026-12-24T$time:00Z').millisecondsSinceEpoch ~/ 1000;

  test('the parts of a trip become one run that moves along its way', () {
    final runs = readTraffic(saved['traffic'] as List<dynamic>), s46 = runs.singleWhere((r) => r.line.name == 'S46');
    expect(s46.stops.map((s) => s.name), [
      'S+U Tempelhof (Berlin)',
      'S Südkreuz Bhf (Berlin)',
      'S Schöneberg (Berlin)',
      'S+U Innsbrucker Platz (Berlin)',
    ]);
    expect(s46.line.mode, Mode.suburban);
    expect(s46.line.colour, 0xcd9c53);
    expect(s46.live, isTrue);
    final m = s46.motion(-7);
    expect(m.run, -7);
    expect(m.runsAt(at('18:58').toDouble()), isFalse);
    expect(m.metresAt(at('19:01').toDouble()), closeTo(s46.way.stops[1], 1));
    final half = m.metresAt(at('19:02').toDouble());
    expect(half, greaterThan(s46.way.stops[1]));
    expect(half, lessThan(s46.way.stops[2]));
  });

  test('a trip that two sources list is there once', () {
    final runs = readTraffic(saved['traffic'] as List<dynamic>);
    expect(runs.map((r) => r.line.name), unorderedEquals(['S46', 'RE1']));
  });

  test('where a trip leaves the map it is cut', () {
    final all = [
      for (final s in (saved['traffic'] as List<dynamic>).cast<Map<String, dynamic>>())
        if ((s['trips'] as List<dynamic>).first['displayName'] == 'S46' &&
            (s['from'] as Map<String, dynamic>)['name'] != 'S Südkreuz Bhf (Berlin)')
          s,
    ];
    expect(readTraffic(all).map((r) => (r.part, r.stops.length)), [(0, 2), (1, 2)]);
  });

  test('platforms and several names become one place', () {
    final places = readStops(saved['stops'] as List<dynamic>);
    final hbf = places.where((p) => p.name.contains('Haupt') || p.name.contains('Hbf')).toList();
    expect(hbf.single.name, 'S+U Berlin Hauptbahnhof');
    expect(hbf.single.modes, containsAll([Mode.tram, Mode.subway, Mode.suburban, Mode.longDistance]));
    expect(places.first, hbf.single);
    expect(places.last.name, 'Fichtestr. (Berlin)');
  });

  test('a line of points', () {
    expect(readPolyline('_p~iF~ps|U_ulLnnqC_mqNvxq`@'), [(38.5, -120.2), (40.7, -120.95), (43.252, -126.453)]);
  });

  test('a tile of the open map becomes a piece of ours', () {
    final packed = File('test/forest-14-8574-5640.pbf').readAsBytesSync();
    final piece = Streets.read(streetsOfTile(packed, 14, 8574, 5640));
    final level = piece.levels.single, tile = level.tiles.single;
    expect(level.zoom, 14);
    expect(level.covers, [(8574, 5640, 8575, 5641)]);
    expect(tile.has(StreetKind.forest), isTrue);
    expect(tile.has(StreetKind.track) || tile.has(StreetKind.footway), isTrue);
    for (final kind in StreetKind.values) {
      final shapes = tile.shapes(kind);
      if (shapes == null) continue;
      // Nothing reaches farther out than the source lets it.
      expect(shapes.points.every((v) => v > -600 && v < 4700), isTrue, reason: kind.name);
    }
    expect(() => streetsOfTile(Uint8List.fromList([1, 2, 3]), 14, 0, 0), throwsA(anything));
  });

  test('who saves data gets the largest tiles only from near by', () {
    expect([8.0, 11.0, 13.0, 14.5, 16.0].map(OpenTiles.gradeOf), [7, 10, 13, 14, 14]);
    expect([14.5, 16.0].map((z) => OpenTiles.gradeOf(z, thrifty: true)), [13, 14]);
  });

  test('what lies in Germany', () {
    const inside = {
      'Kehl': (48.573, 7.815),
      'Karlsruhe': (49.009, 8.404),
      'Aachen': (50.768, 6.09),
      'Görlitz': (51.147, 14.98),
      'Westerland': (54.907, 8.31),
      'Lindau': (47.545, 9.68),
    };
    const outside = {
      'Strasbourg': (48.584, 7.74),
      'Basel': (47.547, 7.59),
      'Salzburg': (47.813, 13.045),
      'Venlo': (51.364, 6.17),
      'Paris': (48.85, 2.35),
    };
    for (final MapEntry(:key, value: (lat, lon)) in inside.entries) {
      expect(isInGermany(lat, lon), isTrue, reason: key);
    }
    for (final MapEntry(:key, value: (lat, lon)) in outside.entries) {
      expect(isInGermany(lat, lon), isFalse, reason: key);
    }
  });
}
