import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/over_map.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transit_core/transit_core.dart';

import 'fake_transitous.dart';
import 'phone.dart';

/// Vehicles on the map: they move steadily, stay there, and can all be told apart.
void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 28, 17, 40), table = Phone.data.table;
  const phone = Size(411, 914);

  Future<void> look(Phone s, double lat, double lon, double zoom) async {
    s.tester.widget<TransitMap>(find.byType(TransitMap)).controller.move(LatLng(lat, lon), zoom);
    await s.settle();
  }

  testWidgets('nothing jumps while time goes by', (tester) async {
    final s = await Phone.open(tester, evening, size: phone);
    await look(s, 49.0085, 8.404, 15);
    Map<Run, Offset> places() => {
      for (final v in s.scene.shown)
        if (v.strip.length > 1) v.run: Offset.lerp(v.strip.first, v.strip.last, .5)!,
    };
    // 3.13 metres a point, and at most 30 metres a second.
    var last = places();
    expect(last.length, greaterThan(15));
    for (var i = 0; i < 150; i++) {
      await tester.pump(const Duration(milliseconds: 500));
      final now = places();
      for (final e in now.entries) {
        if (last[e.key] case final was?) expect((e.value - was).distance, lessThan(9), reason: '${e.key} at $i');
      }
      last = now;
    }
    await s.close();
  });

  testWidgets('coming closer takes nothing away', (tester) async {
    final s = await Phone.open(tester, evening, size: phone);
    await look(s, 49.0092, 8.4020, 14.5);
    final far = {for (final v in s.scene.shown) v.run: v};
    for (final zoom in const [16.0, 17.0, 18.0]) {
      await look(s, 49.0092, 8.4020, zoom);
      final near = {for (final v in s.scene.shown) v.run};
      // Whoever has a part of the strip on the screen is there.
      final state = LiveState(0, const {});
      for (final run in far.keys) {
        final v = locate(table, run, evening, live: state, shape: _shape(run));
        if (v == null) continue;
        final camera = tester.widget<TransitMap>(find.byType(TransitMap)).controller.camera;
        final inside = v.strip.any(
          (p) => (Offset.zero & phone).deflate(60).contains(camera.latLngToScreenOffset(LatLng(p.$1, p.$2))),
        );
        if (inside) expect(near, contains(run), reason: '${v.line.name} at zoom $zoom');
      }
    }
    await s.close();
  });

  testWidgets('vehicles on one track stand side by side, and their numbers do not hide each other', (tester) async {
    final s = await Phone.open(tester, evening, size: phone);
    var all = 0, numbered = 0;
    for (final (name, lat, lon, zoom) in const [
      ('v1-centre', 49.0085, 8.4000, 14.0),
      ('v2-kaiserstrasse', 49.0092, 8.4040, 15.0),
      ('v3-hbf', 48.9945, 8.4000, 15.5),
      ('v4-europaplatz', 49.0099, 8.3945, 16.5),
      ('v5-durlach', 49.0020, 8.4600, 14.5),
    ]) {
      await look(s, lat, lon, zoom);
      await s.shot(name);
      final free = Rect.fromLTRB(0, 0, phone.width, phone.height * .6);
      final seen = [
        for (final v in s.scene.shown)
          if (v.strip.any(free.deflate(20).contains)) v,
      ];
      final numbers = [for (final v in seen) ?v.number];
      all += seen.length;
      numbered += numbers.length;
      for (final (i, a) in numbers.indexed) {
        for (final b in numbers.skip(i + 1)) {
          expect(a.deflate(1).overlaps(b.deflate(1)), isFalse, reason: name);
        }
      }
    }
    debugPrint('$numbered of $all vehicles have their number');
    expect(numbered / all, greaterThan(.95));
    await s.close();
  });

  testWidgets('new delays let a vehicle slide along its way', (tester) async {
    final s = await Phone.open(tester, evening, size: phone);
    await look(s, 49.0085, 8.404, 14);
    Offset at(Run r) {
      final v = s.scene.shown.firstWhere((v) => v.run == r);
      return Offset.lerp(v.strip.first, v.strip.last, .5)!;
    }

    final v = s.scene.shown.firstWhere((v) => v.line.name == '2' && v.strip.length > 1), run = v.run;
    final n = table.patternOf(run).length, late = Int32List(n)..fillRange(0, n, 120);
    final before = at(run);
    s.model
      ..region = LiveState(evening, {run: RunLive(late, late, Uint8List(n))})
      ..setMapBoards(false);
    var last = before, most = 0.0;
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final now = at(run);
      most = math.max(most, (now - last).distance);
      last = now;
    }
    expect((last - before).distance, greaterThan(40));
    expect(most, lessThan((last - before).distance * .2));
    expect(s.scene.shown.firstWhere((v) => v.run == run).live, isTrue);
    await s.close();
  });

  test('the station and its forecourt have departures of their own', () {
    final e = Engine(Phone.data), index = e.index;
    Set<Run> board(String name) {
      final p = index.places.firstWhere((p) => p.name == name);
      return {for (final d in e.board(PlaceRef.of(p), evening)) d.run};
    }

    final trains = board('Karlsruhe Hbf'), trams = board('KA Hauptbahnhof (Vorplatz)');
    expect(trains, hasLength(greaterThan(20)));
    expect(trams, hasLength(greaterThan(20)));
    expect(trains.intersection(trams), isEmpty);
    // As start of a journey the station still has everything around it.
    final hbf = index.places.firstWhere((p) => p.name == 'Karlsruhe Hbf');
    expect(PlaceRef.of(hbf).endpoint(index).stops.length, greaterThan(hbf.stops.length));
  });

  testWidgets('a stop that is closed for works stays on the map and says so', (tester) async {
    final s = await Phone.open(tester, evening, size: phone, streets: true, ratio: 2.625);
    await look(s, 49.0025, 8.3850, 15.3);
    await s.sharpen();
    await s.shot('v6-closed');
    await s.tap('Lessingstraße');
    expect(find.text('Остановка закрыта на время ремонта'), findsOneWidget);
    expect(find.descendant(of: find.byType(StationPanel), matching: find.byType(ListTile)), findsNWidgets(3));
    await s.shot('v7-closed-station');
    await s.close();
  });

  testWidgets('saving asks for what is open and for a few boards, the timetable alone for nothing', (tester) async {
    final net = FakeTransitous(table);
    final s = await Phone.open(tester, evening, size: phone, online: net.call);
    expect(s.model.liveMode, LiveMode.saving);
    await s.tap('Экспресс');
    await tester.pump(const Duration(seconds: 30));
    await s.settle();
    expect(net.asked, hasLength(inInclusiveRange(1, 12)));
    await s.tap('Экспресс');
    net.asked.clear();
    await s.tap(find.byType(AgePill));
    await s.shot('v8-live');
    expect(find.text('Обновить весь город сейчас, до 4,3 МБ'), findsOneWidget);
    await tester.tapAt(const Offset(200, 60));
    await s.settle();
    await look(s, 48.9945, 8.3951, 16);
    await s.tap(find.text('Ebertstraße').last);
    expect(net.asked, hasLength(1));

    s.model.setLive(const LiveSettings(onMobile: LiveMode.timetable));
    await tester.pump(const Duration(seconds: 130));
    await s.settle();
    expect(net.asked, hasLength(1));
    await s.close();
  });

  testWidgets('the age of the delays goes on with the clock', (tester) async {
    final s = await Phone.open(
      tester,
      evening,
      size: phone,
      delays: {0: RunLive(Int32List(9), Int32List(9), Uint8List(9))},
    );
    Finder pill(RegExp text) => find.descendant(of: find.byType(AgePill), matching: find.textContaining(text));
    expect(pill(RegExp(r'^\d+с$')), findsOneWidget);
    await s.shot('v9-pill');
    // One more digit: the pill grows step by step, and between them it keeps its width.
    double width() => tester.getSize(find.descendant(of: find.byType(AgePill), matching: find.byType(Material))).width;
    final short = width(), seen = <double>{};
    for (var i = 0; i < 100 && pill(RegExp(r'^1\dс$')).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      seen.add(width());
    }
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      seen.add(width());
    }
    final long = width();
    expect(long, greaterThan(short));
    expect(seen.where((w) => w > short && w < long), isNotEmpty);
    await tester.pump(const Duration(seconds: 14));
    await s.settle();
    expect(pill(RegExp(r'^2\dс$')), findsOneWidget);
    expect(width(), closeTo(long, .1));
    await tester.pump(const Duration(seconds: 60));
    await s.settle();
    expect(pill(RegExp(r'^1м$')), findsOneWidget);
    await s.close();
  });
}

List<Point>? Function(int) _shape(Run run) {
  final p = Phone.data.table.patternOf(run);
  return (i) => Phone.data.shapes.between(p.stops[i], p.stops[i + 1]);
}
