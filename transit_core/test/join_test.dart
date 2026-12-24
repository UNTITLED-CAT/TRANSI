import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

/// Karlsruhe and the cell of the timetable around Pforzheim, both real.
void main() {
  Uint8List unpack(List<int> b) => Uint8List.fromList(gzip.decode(b));
  Uint8List asset(String kind) => unpack(File('assets/karlsruhe.$kind').readAsBytesSync());
  final file = File('test/times/268-176-7f7a4837a0f4.times').readAsBytesSync();
  final base = Timetable.read(asset('pack')), baseShapes = Shapes.read(base, asset('shapes'));
  final cell = Timetable.read(unpack(Uint8List.sublistView(file, 0, 128035)));
  final cellShapes = Shapes.read(cell, unpack(Uint8List.sublistView(file, 128035)));
  final (whole, [stops]) = Timetable.join(base, [cell]);
  final shapes = Shapes.join(baseShapes, [cellShapes], [stops]);

  test('trips and stops of the region keep their numbers', () {
    expect(whole.stopIds.take(base.stopCount), base.stopIds);
    expect(whole.stopParent.take(base.stopCount), base.stopParent);
    expect(whole.tripIds.take(base.tripIds.length), base.tripIds);
    for (var t = 0; t < base.tripIds.length; t += 97) {
      final run = t << 6 | 5;
      expect(whole.patternOf(run).stops, base.patternOf(run).stops);
      expect(whole.startOf(run), base.startOf(run));
      expect(
        [for (var d = 0; d < base.days; d++) whole.runsOn(t, d)],
        [for (var d = 0; d < base.days; d++) base.runsOn(t, d)],
      );
    }
  });

  test('everything of the cell is there, and nothing twice', () {
    expect(whole.tripIds.toSet(), {...base.tripIds, ...cell.tripIds});
    expect(whole.tripIds.toSet(), hasLength(whole.tripIds.length));
    expect(whole.stopIds.toSet(), {...base.stopIds, ...cell.stopIds});
    expect(whole.stopIds.toSet(), hasLength(whole.stopIds.length));
    expect(whole.tripIds.length, greaterThan(base.tripIds.length + 5000));
    for (var t = 0; t < cell.tripIds.length; t += 53) {
      final now = whole.tripByIds[cell.tripIds[t]]!,
          a = plannedCalls(cell, t << 6 | 6),
          b = plannedCalls(whole, now << 6 | 6);
      expect([...b.$1, ...b.$2], [...a.$1, ...a.$2]);
      expect(whole.patternOf(now << 6).stops, [for (final s in cell.patternOf(t << 6).stops) stops[s]]);
      expect(whole.runsOn(now, 6), cell.runsOn(t, 6));
    }
    // Stations stay together: the same parent before, the same now.
    for (var s = 1; s < cell.stopCount; s++) {
      final same = cell.stopParent[s] == cell.stopParent[s - 1];
      expect(whole.stopParent[stops[s]] == whole.stopParent[stops[s - 1]], same);
    }
  });

  test('a bus in the other city is found, with its way and its colour', () {
    final index = PlaceIndex(whole), start = localTime(2026, 12, 28, 10, 0);
    final from = index.search('Karlsruhe Hbf').first, to = index.search('Pforzheim Wartberg').first;
    expect(
      PlaceIndex(base).search('Pforzheim Wartberg').any((p) => distance(p.lat, p.lon, to.lat, to.lon) < 300),
      isFalse,
    );
    final router = Router(Network.build(whole, start, start + 6 * 3600));
    final ways = router.search(from.endpoint(whole), to.endpoint(whole), start, start + 3600);
    expect(ways, isNotEmpty);
    final last = ways.first.rides.last, p = whole.patternOf(last.run);
    expect(last.mode, Mode.bus);
    expect(shapes.between(p.stops[last.alight - 1], p.stops[last.alight]), isNotNull);
  });

  test('two lines of one name keep their own colours', () {
    expect(baseShapes.colourOf('S6', operator: 'Albtal-Verkehrs-Gesellschaft'), 0x312362);
    expect(shapes.colourOf('S6', operator: 'Albtal-Verkehrs-Gesellschaft'), 0x312362);
    expect(shapes.colourOf('S6', operator: '800643 DB Regio AG S-Bahn Stuttgart'), 0x844c00);
  });
}
