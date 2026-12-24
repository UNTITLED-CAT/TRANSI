import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

void main() {
  Uint8List unpack(String name) => Uint8List.fromList(gzip.decode(File('assets/$name').readAsBytesSync()));
  final table = Timetable.read(unpack('karlsruhe.pack'));
  final shapes = Shapes.read(table, unpack('karlsruhe.shapes'));

  double metres(Iterable<Point> way) {
    var sum = 0.0;
    Point? last;
    for (final q in way) {
      if (last != null) sum += distance(last.$1, last.$2, q.$1, q.$2);
      last = q;
    }
    return sum;
  }

  bool inCity(int s) => table.lat[s] > 48.96 && table.lat[s] < 49.05 && table.lon[s] > 8.3 && table.lon[s] < 8.49;

  test('drawn ways halt beside their stops and make no detours', () {
    var drawn = 0, far = 0;
    for (final p in table.patterns) {
      for (var i = 0; i + 1 < p.length; i++) {
        final a = p.stops[i], b = p.stops[i + 1], way = shapes.between(a, b);
        if (way == null) continue;
        drawn++;
        final gap = [
          distance(way.first.$1, way.first.$2, table.lat[a], table.lon[a]),
          distance(way.last.$1, way.last.$2, table.lat[b], table.lon[b]),
        ].reduce(math.max);
        if (gap > 60) far++;
        // Out in the country some stops of the timetable stand far from their platform.
        if (inCity(a) && inCity(b)) expect(gap, lessThan(150), reason: '${table.stopNames[a]} - ${table.stopNames[b]}');
        // The line from Calw climbs out of the valley in a bend of 6 km for a distance of 1.6 km.
        expect(metres(way), lessThan(3.5 * distance(way.first.$1, way.first.$2, way.last.$1, way.last.$2) + 1000));
      }
    }
    expect(drawn, greaterThan(10000));
    expect(far / drawn, lessThan(.05));
  });

  test('in the city every tram and nearly every train has a way', () {
    final missing = <String>{};
    for (final p in table.patterns) {
      if (p.line.mode == Mode.bus) continue;
      for (var i = 0; i + 1 < p.length; i++) {
        final a = p.stops[i], b = p.stops[i + 1];
        if (!inCity(a) || !inCity(b) || a == b || shapes.between(a, b) != null) continue;
        expect(p.line.mode, isNot(Mode.tram), reason: '${table.stopNames[a]} - ${table.stopNames[b]}');
        missing.add('$a-$b');
      }
    }
    expect(missing.length, lessThanOrEqualTo(1));
  });

  test('from Mathystraße to the east the tram takes the bend of the track', () {
    // The track runs south of the straight line, which would cross the houses.
    var seen = 0;
    for (final p in table.patterns.where((p) => p.line.mode == Mode.tram)) {
      for (var i = 0; i + 1 < p.length; i++) {
        final a = p.stops[i], b = p.stops[i + 1];
        final both = '${table.stopNames[a]} ${table.stopNames[b]}';
        if (!both.contains('Mathystr') || (table.lon[b] - table.lon[a]).abs() < .003) continue;
        final way = shapes.between(a, b)!;
        seen++;
        final off = [
          for (final q in way)
            table.lat[a] + (q.$2 - table.lon[a]) / (table.lon[b] - table.lon[a]) * (table.lat[b] - table.lat[a]) - q.$1,
        ].reduce(math.max);
        expect(off * 111000, greaterThan(50), reason: both);
      }
    }
    expect(seen, greaterThan(0));
  });

  test('a way along a pattern joins its stretches', () {
    final p = table.patterns.firstWhere((p) => p.line.name == '2' && p.line.mode == Mode.tram && p.length > 10);
    final way = shapes.along(table, p, 2, 6);
    expect(way.first, shapes.between(p.stops[2], p.stops[3])!.first);
    expect(way.last, shapes.between(p.stops[5], p.stops[6])!.last);
    expect(way.length, greaterThan(5));
    expect(way.any((q) => q.$1 == 0), isFalse);
  });

  test('line colours are those of the operator', () {
    expect(shapes.colourOf('2'), 0x0069b9);
    expect(shapes.colourOf('S 1'), shapes.colourOf('S1'));
    expect(shapes.colourOf('no such line'), isNull);
  });
}
