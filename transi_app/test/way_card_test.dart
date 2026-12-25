import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Icons;
import 'package:transi/logic/clock.dart' as time;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/words.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

const day = 1798416000; // 28 December 2026, midnight UTC

/// A ride from minute [a] to minute [b].
Ride ride(String line, int a, int b) => Ride(-1, line, '', line, Mode.tram, '', 0, 1, [
  Call('A', 49, 8, day + a * 60, day + a * 60),
  Call('B', 49, 8, day + b * 60, day + b * 60),
]);

Walk walk(int minutes) => Walk(minutes * 60, 'B', 'C');

Journey way(int a, int b, List<Leg> legs) => Journey(legs, day + a * 60, day + b * 60);

void main() {
  setUpAll(loadFonts);
  const from = PlaceRef('Karlsruhe Mühlburger Tor', 49.0107, 8.3831), to = PlaceRef('Stuttgart Hbf', 48.785, 9.18292);
  const kirchfeld = PlaceRef('Neureut Kirchfeld Nord', 49.057912, 8.400008);
  const turmberg = PlaceRef('Durlach Turmberg', 48.9999675, 8.47832);
  final evening = localTime(2026, 12, 28, 17, 40);

  test('the parts of a journey', () {
    List<(Piece, int, bool)> of(Journey w) => [for (final p in partsOf(w)) (p.piece, p.seconds ~/ 60, p.walk)];
    expect(of(way(0, 60, [walk(3), ride('1', 3, 20), walk(2), ride('2', 25, 60)])), [
      (Piece.foot, 3, true),
      (Piece.ride, 17, false),
      (Piece.change, 5, true),
      (Piece.ride, 35, false),
    ], reason: 'five minutes, two of them on foot: three to spare');
    expect(of(way(0, 60, [walk(2), ride('1', 2, 20), walk(1), ride('2', 23, 58), walk(2)])), [
      (Piece.ride, 18, false),
      (Piece.tight, 3, false),
      (Piece.ride, 35, false),
    ], reason: 'a short walk at the ends is not shown, and one minute is no walk between rides');
    expect(of(way(0, 60, [ride('1', 0, 20), walk(2), ride('2', 37, 60)]))[1].$1, Piece.long);
    expect(of(way(0, 60, [ride('1', 0, 20), const Stay(600, 'B', 49, 8), ride('2', 40, 60)]))[1].$1, Piece.pause);
    expect(of(way(0, 12, [walk(12)])), [(Piece.foot, 12, true)]);
  });

  test('what the card says', () {
    (SpareNote, String) say(List<Leg> legs) => spareNote(way(0, 600, legs));
    expect(say([walk(9)]), (SpareNote.walk, 'Пешком'));
    expect(say([ride('1', 0, 20)]), (SpareNote.direct, 'Без пересадок'));
    expect(say([ride('1', 0, 20), walk(2), ride('2', 27, 60)]), (SpareNote.enough, 'Запас 5 мин'));
    expect(say([ride('1', 0, 20), walk(2), ride('2', 23, 60)]), (SpareNote.tight, 'Запас 1 мин'));
    expect(say([ride('1', 0, 20), walk(2), ride('2', 22, 60)]), (SpareNote.tight, 'Запаса нет'));
    final far = ride('3', 330, 400);
    expect(say([ride('1', 0, 20), walk(2), ride('2', 27, 60), walk(1), ride('3', 70, 90)]), (
      SpareNote.enough,
      'Запас от 5 мин',
    ));
    expect(say([ride('1', 0, 20), walk(2), ride('2', 27, 60), walk(1), far]), (SpareNote.wait, 'Ждать 4 ч 29 мин'));
    // What may fail matters more than a long wait.
    expect(say([ride('1', 0, 20), walk(2), ride('2', 23, 60), walk(1), far]), (SpareNote.tight, 'Запас 1 мин'));
    expect(say([ride('1', 0, 20), walk(2), ride('2', 23, 60), walk(1), ride('3', 62, 90)]), (
      SpareNote.tight,
      '2 пересадки впритык',
    ));
    // Both times without their seconds: 08:00:50 to 09:01:10.
    expect(lasting(day + 50, day + 3670), '1 ч 1 мин');
  });

  test('the strip is always full, and every number fits', () {
    final engine = Engine(Phone.data);
    var seen = 0;
    for (final (a, b) in [(from, to), (to, from), (kirchfeld, turmberg), (kirchfeld, to), (turmberg, kirchfeld)]) {
      for (final hour in [6, 12, 17, 23]) {
        for (final w in engine.search(Query(a, b, localTime(2026, 12, 28, hour, 10), const Filters()))) {
          for (final room in [258.0, 288.0, 330.0]) {
            final parts = partsOf(w), least = [for (final r in w.rides) r.line.length * 8.0 + 8];
            final free = room - 2 * (parts.length - 1), widths = widthsOf(parts, least, free);
            expect(widths.fold(0.0, (a, b) => a + b), closeTo(free, .01));
            for (final (i, p) in parts.indexed) {
              if (p.ride >= 0) expect(widths[i], greaterThan(least[p.ride] - .01));
              if (p.ride < 0) expect(widths[i], inInclusiveRange(21.99, free / 6 + .01));
            }
            seen++;
          }
        }
      }
    }
    expect(seen, greaterThan(150));
  });

  test('more numbers than room: they shrink together', () {
    final w = way(0, 100, [for (var i = 0; i < 9; i++) ride('Bus $i', i * 11, i * 11 + 6)]);
    final widths = widthsOf(partsOf(w), List.filled(9, 60), 280);
    expect(widths.fold(0.0, (a, b) => a + b), closeTo(280, .01));
    expect(widths.every((x) => x > 0), isTrue);
  });

  test('the clock starts now, or with the first way when that is far off', () {
    TimeScale of(int now) => TimeScale.of([
      way(67, 139, [ride('1', 67, 139)]),
    ], day + now * 60);
    expect([of(60).start, of(60).fromNow, of(60).end], [day + 3600, true, day + 8400]);
    expect([of(0).start, of(0).fromNow], [day + 65 * 60, false]);
    expect([of(70).start, of(70).fromNow], [day + 65 * 60, false], reason: 'the first has left');
    expect(of(60).marks.first, day + 90 * 60);
  });

  Future<Phone> atWays(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double textScale = 1,
    SavedTrip trip = const SavedTrip(from, to),
    int? at,
  }) async {
    final p = await Phone.open(
      tester,
      at ?? evening,
      size: size,
      textScale: textScale,
      prepare: (s) => s.trips = [trip],
    );
    await p.section('Маршрут');
    await p.tap(shortName(trip.to.name));
    return p;
  }

  for (final (width, scale) in [(390.0, 1.0), (360.0, 1.0), (320.0, 1.0), (320.0, 2.0)]) {
    testWidgets('every card is equally high: $width wide, type ×$scale', (tester) async {
      final heights = <double>{};
      for (final (i, trip) in const [SavedTrip(from, to), SavedTrip(kirchfeld, turmberg)].indexed) {
        final p = await atWays(tester, size: Size(width, 844), textScale: scale, trip: trip);
        expect(find.byType(WayCard), findsAtLeastNWidgets(2));
        heights.addAll([for (final e in find.byType(WayCard).evaluate()) e.size!.height]);
        // The whole panel, so that the picture shows the cards.
        await p.see(find.byType(WayCard).last);
        await p.shot('g2-$i-${width.round()}-$scale');
        await p.close();
      }
      expect(heights, hasLength(1));
      if (scale == 1) expect(heights.single, 120);
    });
  }

  testWidgets('the hours stay in sight, the countdown goes on, and the signs are explained', (tester) async {
    final p = await atWays(tester);
    final card = tester.widget<WayCard>(find.byType(WayCard).first).way;
    Finder left() => find.text(until(card.departure, time.now()));
    expect(left(), findsAny);
    await tester.pump(const Duration(seconds: 60));
    expect(left(), findsAny);

    final hour = find.descendant(of: find.byType(Flow), matching: find.text('19:00'));
    await p.see(find.byType(WayCard).last);
    final top = tester.getTopLeft(find.byType(WayCard).first).dy, shown = tester.getTopLeft(hour).dy;
    expect(shown, greaterThan(top), reason: 'the first card is scrolled away, the hours are not');
    expect(shown, greaterThan(0));
    await p.shot('g2-scrolled');

    await p.see(find.textContaining('| Легенда'));
    await p.shot('g2-below');
    await p.tap(find.textContaining('| Легенда'));
    expect(find.text('Пересадка впритык'), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsAny);
    await p.shot('g2-legend');
    expect(find.textContaining('Экономия трафика. '), findsOneWidget);
    await p.tap('Понятно');
    expect(find.text('HALF | Легенда'), findsOneWidget);
    p.model.setLive(p.model.store.live.copyWith(onMobile: LiveMode.timetable));
    await p.settle();
    await p.see(find.textContaining('| Легенда'));
    expect(find.text('OFFLINE | Легенда'), findsOneWidget);
    p.model.setLive(const LiveSettings());
    p.model
      ..connected = false
      ..region = const LiveState.none();
    await p.settle();
    expect(find.text('OFFLINE | Легенда'), findsOneWidget);
    p.model
      ..connected = true
      ..region = LiveState(time.now(), const {});
    p.model.setLive(const LiveSettings());
    await p.settle();
    await p.see(find.textContaining('| Легенда'));
    expect(find.text('LIVE | Легенда'), findsOneWidget);
    await p.shot('g2-live');
    expect(find.text('Пересадка впритык'), findsNothing);
    await p.close();
  });

  testWidgets('at night: a long wait, and tomorrow', (tester) async {
    final p = await atWays(tester, at: localTime(2026, 12, 28, 23), trip: const SavedTrip(from, to));
    await p.shot('g2-night');
    expect(find.textContaining('Ждать'), findsAny);
    await p.close();
  });
}
