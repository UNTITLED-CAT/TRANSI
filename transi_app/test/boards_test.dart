import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/boards.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/map_boards.dart';
import 'package:transi/logic/words.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

void main() {
  const free = Rect.fromLTWH(0, 40, 390, 560);
  PlaceRef stop(int i) => PlaceRef('S$i', 49 + i * .01, 8);
  List<MapBoard> arrange(
    List<Offset> at, {
    Map<PlaceRef, int>? rows,
    List<Rect> busy = const [],
    Rect room = free,
    List<MapBoard> had = const [],
  }) => MapBoard.arrange(
    stops: [for (final (i, o) in at.indexed) (stop(i), o)],
    rows: rows ?? {for (var i = 0; i < at.length; i++) stop(i): 4},
    most: 24,
    free: room,
    busy: busy,
    scale: 1,
    had: {for (final b in had) b.place: b},
  );

  test('a board goes above, below or beside its stop, wherever there is room', () {
    BoardSide side(Offset at, {Rect room = free}) => arrange([at], room: room).single.side;
    expect(side(const Offset(195, 300)), BoardSide.above);
    expect(side(const Offset(195, 60)), BoardSide.below);
    // Low rooms: only beside it fits.
    const low = Rect.fromLTWH(0, 0, 500, 90);
    expect(side(const Offset(100, 45), room: low), BoardSide.right);
    expect(side(const Offset(440, 45), room: low), BoardSide.left);
  });

  test('without room for four departures two are left, and then only the stop', () {
    const small = Rect.fromLTWH(0, 0, 100, 100);
    expect(arrange([const Offset(50, 70)], room: small).single.rows, 2);
    expect(arrange([const Offset(50, 40)], room: const Rect.fromLTWH(0, 0, 100, 80)), isEmpty);
    // Nothing leaves from here now.
    expect(arrange([const Offset(195, 300)], rows: {stop(0): 0}), isEmpty);
    expect(arrange([const Offset(195, 300)], rows: {stop(0): 1}).single.rows, 1);
  });

  test('boards cover neither each other, nor their stops, nor what floats over the map', () {
    final at = [for (var i = 0; i < 24; i++) Offset(30 + i * 67 % 340, 70 + i * 131 % 500)];
    const busy = [Rect.fromLTWH(320, 0, 70, 150)];
    final boards = arrange(at, busy: busy);
    expect(boards.length, greaterThan(8));
    for (final (i, b) in boards.indexed) {
      expect(free.contains(b.box.topLeft) && free.contains(b.box.bottomRight - const Offset(.1, .1)), isTrue);
      expect(b.box.overlaps(busy.first), isFalse);
      for (final other in boards.skip(i + 1)) {
        expect(b.box.overlaps(other.box), isFalse);
      }
      for (final other in boards) {
        expect(b.box.contains(other.at), isFalse);
      }
    }
  });

  test('a letter says on which side of the world a line ends', () {
    final table = Phone.data.table, index = PlaceIndex(table);
    var all = 0, clashes = 0;
    for (final place in index.places.where((p) => p.calls >= 600)) {
      final directions = Directions.of(table, place.stops), ends = <String, Map<Compass, List<Offset>>>{};
      for (final s in place.stops) {
        for (final (p, i) in table.calls[s]) {
          final pattern = table.patterns[p];
          if (i == pattern.length - 1 || !pattern.canBoard(i)) continue;
          final next = pattern.stops[i + 1];
          ((ends[pattern.line.name] ??= {})[directions.side(pattern.line, pattern.headsign)!] ??= []).add(
            Offset(table.lon[next] - table.lon[s], table.lat[next] - table.lat[s]),
          );
        }
      }
      for (final sides in ends.values) {
        all++;
        if (sides.values.any((v) => v.any((a) => a.dx * v.first.dx + a.dy * v.first.dy < 0))) clashes++;
      }
    }
    // The next stop alone can lie askew: nearly all lines have a letter of its own for each way.
    expect(clashes / all, lessThan(.12), reason: '$clashes of $all');

    final europaplatz = index.search('Europaplatz', lat: 49, lon: 8.4).first;
    final directions = Directions.of(table, europaplatz.stops);
    Compass? of(String line, String headsign) {
      final p = table.patterns.firstWhere((p) => p.line.name == line && p.headsign.contains(headsign));
      return directions.side(p.line, p.headsign);
    }

    expect(of('1', 'Durlach'), Compass.east);
    expect(directions.side(table.patterns.first.line, 'nowhere'), isNull);
  });

  test('the letters of three languages', () {
    expect([for (final l in CompassLetters.values) l.all], ['С Ю З В', 'N S W O', 'N S W E']);
    final look = const ExpressLook().copyWith(letters: CompassLetters.german);
    expect(ExpressLook.fromJson(look.toJson()).letters, CompassLetters.german);
    expect(const ExpressLook().letters, CompassLetters.russian);
  });

  test('a board keeps its side when the map moves a little', () {
    final before = arrange([const Offset(195, 120)]).single;
    expect(before.side, BoardSide.below);
    expect(arrange([const Offset(195, 300)], had: [before]).single.side, BoardSide.below);
  });

  test('a town that a name says twice is said once', () {
    cityNames = ['Karlsruhe', 'KA'];
    expect(shortName('Pforzheim Zähringer Allee,Pforzheim'), 'Pforzheim Zähringer Allee');
    expect(shortName('Pforzheim Hbf'), 'Pforzheim Hbf');
    expect(shortName('Karlsruhe Hbf'), 'Karlsruhe Hbf');
    expect(shortName('Karlsruhe Hbf Vorplatz'), 'Karlsruhe Hbf Vorplatz');
    expect(shortName('Karlsruhe Bahnhofstraße'), 'Bahnhofstraße');
    expect(shortName('Christophallee,Pforzheim'), 'Christophallee,Pforzheim');
  });
}
