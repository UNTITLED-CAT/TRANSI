import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/follower.dart';
import 'package:transi/logic/online.dart';
import 'package:transi/logic/service.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/logic/words.dart';
import 'package:transi/ui/map_boards.dart';
import 'package:transi/ui/over_map.dart';
import 'package:transi/ui/panels/home_panel.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/panels/map_panel.dart';
import 'package:transi/ui/panels/run_panel.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/parts.dart';
import 'package:transi/ui/shell.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'fake_transitous.dart';
import 'phone.dart';

/// A service that runs already and knows something.
class _Running extends FollowService {
  _Running(this.known);
  final Follower known;

  @override
  Future<bool> get running async => true;

  @override
  Future<void> ask() async => onUpdate(known.pack());
}

void main() {
  setUpAll(loadFonts);
  final table = Phone.data.table, engine = Engine(Phone.data);

  test('long before a journey the phone may sleep, close to it not', () {
    final way = engine
        .search(Query(usualTrips.first.from, usualTrips.first.to, localTime(2026, 12, 29, 8), const Filters()))
        .first;
    final f = Follower(
      table,
      PlaceIndex(table),
      Online(get: (_) async => null),
      Followed(way, usualTrips.first.from, usualTrips.first.to, const Filters()),
    );
    final start = f.check(localTime(2026, 12, 28, 20))!.journey.departure;
    int? rest(int now) => f.restUntil(f.check(now)!, now);
    // Every three hours, once after midnight, and in time before the start.
    expect(rest(localTime(2026, 12, 28, 17)), localTime(2026, 12, 28, 20));
    expect(rest(localTime(2026, 12, 28, 22)), localTime(2026, 12, 29, 0) + 30);
    expect(rest(localTime(2026, 12, 29, 4)), start - 4500);
    expect(rest(start - 5000), isNull);
    expect(rest(start + 60), isNull);
  });
  const from = PlaceRef('Karlsruhe Mühlburger Tor', 49.0107, 8.3831), to = PlaceRef('Stuttgart Hbf', 48.785, 9.18292);
  const ebert = PlaceRef('Karlsruhe Ebertstraße', 48.99455, 8.39507);
  const near = PlaceRef('Моё место', 48.9932, 8.3930);
  final start = localTime(2026, 12, 28, 17, 44);
  const filters = Filters(deutschlandticket: true);
  // The tight way from the plan: S-Bahn to Durlach, there into the RE1.
  final ways = engine.search(Query(from, to, start, filters));
  final tight = ways.firstWhere((w) => w.transfers == 1 && w.spare < 120);
  final first = tight.rides[0], second = tight.rides[1];
  void saved(Store s) => s.trips = [const SavedTrip(from, to)];

  Finder text(String t) => find.textContaining(t, findRichText: true);
  Finder inside(Type panel, Finder what) => find.descendant(of: find.byType(panel), matching: what);
  MapShow shown(WidgetTester t) => t.widget<TransitMap>(find.byType(TransitMap)).show;
  final dot = find.descendant(of: find.byType(NavigationBar), matching: find.byType(Badge));

  Future<Phone> atJourney(WidgetTester tester, FakeTransitous net) async {
    final p = await Phone.open(tester, start, online: net.call, prepare: saved);
    await p.section('Маршрут');
    await p.tap('Stuttgart Hbf');
    final card = find.ancestor(
      of: find.textContaining('выезд ${clock(tight.departure)}'),
      matching: find.byType(WayCard),
    );
    await p.tap(card);
    return p;
  }

  testWidgets('a tight change is marked, with platforms and a way out', (tester) async {
    final p = await atJourney(tester, FakeTransitous(table, late: {first.run: 0, second.run: 0}));
    await p.shot('20-tight');
    expect(text('Впритык'), findsOneWidget);
    expect(text('путь'), findsAtLeastNWidgets(3));
    expect(text('вовремя, поезд 19'), findsOneWidget);
    await p.see(text('Не успеете'));
    await p.shot('21-tight-below');
    // The map shows the way of this journey and nothing else.
    expect(shown(tester).alone, isTrue);
    expect(shown(tester).runs, {first.run, second.run});
    await p.close();
  });

  testWidgets('following: a delay breaks the change, another way is taken', (tester) async {
    final late = {first.run: 0, second.run: 0};
    final p = await atJourney(tester, FakeTransitous(table, late: late, movedTrack: {second.run: '99'}));
    await p.see(find.textContaining('путь 99 вместо'));
    expect(dot, findsNothing);
    await p.tap('Следить за поездкой');
    expect(p.model.store.followed, isNotNull);
    expect(dot, findsWidgets);
    await p.shot('22-following');
    await p.see(find.text('Закончить слежение'));
    await p.shot('23-following-below');

    late[first.run] = 360;
    await tester.pump(const Duration(seconds: 61));
    await p.settle();
    await p.see(find.textContaining('Пересадка сорвётся'));
    await p.shot('24-broken');
    expect(find.textContaining('Пересадка сорвётся'), findsOneWidget);
    await p.tap('Ехать так');
    expect(find.textContaining('Пересадка сорвётся'), findsNothing);
    final now = p.model.store.followed!.journey;
    expect([for (final r in now.rides) r.run], isNot([for (final r in tight.rides) r.run]));
    expect(p.model.status!.risk, isNot(Risk.broken));
    await p.shot('25-new-way');
    await p.tap('Закончить слежение');
    expect(p.model.store.followed, isNull);
    expect(dot, findsNothing);
    // What is left of the section is the list of the trips.
    expect(find.byType(HomePanel), findsOneWidget);
    await p.close();
  });

  testWidgets('a journey under way is present in every section', (tester) async {
    final p = await atJourney(tester, FakeTransitous(table, late: {first.run: 0, second.run: 0}));
    await p.tap('Следить за поездкой');
    final ribbon = find.byType(JourneyPanel), bar = find.byType(JourneyBar);
    expect(ribbon, findsOneWidget);
    expect(bar, findsNothing);

    // The map shows its way among the other vehicles, and the bar the next step.
    await p.section('Карта');
    expect(find.text('Найти станцию'), findsOneWidget);
    expect(bar, findsOneWidget);
    expect(inside(JourneyBar, text(clock(first.from.departure))), findsOneWidget);
    expect(shown(tester).followed, isTrue);
    expect(shown(tester).alone, isFalse);
    await p.shot('26-map-following');
    final seen = tester.widget<TransitMap>(find.byType(TransitMap)).controller.camera.visibleBounds;
    expect(seen.contains(LatLng(first.from.lat, first.from.lon)), isTrue);
    expect(seen.contains(LatLng(second.to.lat, second.to.lon)), isTrue);

    // From the low panel of the map the ribbon opens as high as always.
    await p.section('Поездки');
    expect(ribbon, findsNothing);
    await p.tap(find.byType(FollowedCard));
    expect(tester.getTopLeft(ribbon).dy, lessThan(844 * .5));
    await p.section('Карта');
    expect(tester.getTopLeft(find.byType(MapPanel)).dy, greaterThan(844 * .6));

    // The ways that led here are still there, and say that this one is followed.
    await p.section('Маршрут');
    expect(find.byType(WayCard), findsAtLeastNWidgets(2));
    expect(bar, findsOneWidget);
    await p.shot('27-ways-following');
    await p.tap(find.byType(WayCard));
    await p.tap(bar);
    expect(inside(JourneyPanel, find.text('Закончить слежение')), findsOneWidget);

    // The list of the trips is one step back, and the section starts with it: the journey is a card there.
    await p.tap(find.byTooltip('Назад'));
    final card = find.byType(FollowedCard);
    expect(card, findsOneWidget);
    expect(bar, findsNothing);
    expect(find.text('Маршруты'), findsOneWidget);
    await p.shot('28-trips-following');
    await p.tap(card);
    expect(ribbon, findsOneWidget);
    await p.section('Карта');
    await p.section('Поездки');
    expect(ribbon, findsNothing);
    expect(card, findsOneWidget);
    await p.tap(card);
    await p.section('Поездки');
    expect(ribbon, findsNothing);
    await p.close();
  });

  testWidgets('from a station into a run, and followed to the stop where one gets off', (tester) async {
    final p = await Phone.open(tester, start, here: near, prepare: (s) => s.stations = [ebert]);
    await p.tap(inside(MapPanel, find.text('Ebertstraße')));
    await p.tap(inside(StationPanel, find.text('Daxlanden Waidweg')));
    expect(find.text('Нажмите на остановку, где выходите'), findsOneWidget);
    expect(inside(RunPanel, find.text('сесть здесь')), findsOneWidget);
    await p.tap(inside(RunPanel, find.text('Mühlburger Tor')));
    expect(find.text('выйти здесь'), findsOneWidget);
    await p.shot('29-run');
    await p.tap(find.textContaining('Следить до'));
    final ride = p.model.store.followed!.journey.rides.single;
    expect(shortOf(ride.from.name), 'Ebertstraße');
    expect(ride.line, '3');
    expect(find.byType(JourneyPanel), findsOneWidget);
    await p.shot('30-run-followed');
    await p.section('Карта');
    expect(find.text('Найти станцию'), findsOneWidget);
    expect(shown(tester).runs, {ride.run});
    await p.close();
  });

  testWidgets('a cancelled train is said plainly', (tester) async {
    final p = await atJourney(tester, FakeTransitous(table, late: {first.run: 0}, off: {second.run}));
    expect(find.text('RE1 в ${clock(second.from.departure)} отменён'), findsOneWidget);
    expect(find.text('Что можно сделать'), findsOneWidget);
    await p.shot('31-cancelled');
    await p.close();
  });

  testWidgets('without internet everything but live data works', (tester) async {
    final p = await Phone.open(tester, start, prepare: saved);
    await p.section('Поездки');
    await p.tap('Stuttgart Hbf');
    await p.tap(find.byType(WayCard));
    expect(find.textContaining('по расписанию'), findsWidgets);
    await p.tap('Следить за поездкой');
    await p.see(find.text('Закончить слежение'));
    await p.close();
  });

  testWidgets('a followed journey survives a restart', (tester) async {
    final p = await Phone.open(
      tester,
      start,
      online: FakeTransitous(table, late: {first.run: 60, second.run: 0}).call,
      prepare: (s) => s.followed = Followed(Journey.fromJson(tight.toJson()), from, to, filters),
    );
    expect(p.model.follower!.journey!.rides.first.run, first.run);
    expect(find.textContaining(clock(first.from.departure + 60)), findsWidgets);
    await p.section('Поездки');
    expect(find.byType(FollowedCard), findsOneWidget);
    await p.close();
  });

  testWidgets('an opened app knows at once what the service knows', (tester) async {
    final net = FakeTransitous(table, late: {first.run: 120, second.run: 0});
    final followed = Followed(Journey.fromJson(tight.toJson()), from, to, filters);
    final known = Follower(table, PlaceIndex(table), Online(get: (p) async => net.call(p)), followed);
    await known.refresh(start);
    final asked = <String>[];
    final p = await Phone.open(
      tester,
      start,
      online: (path) {
        asked.add(path);
        return null;
      },
      prepare: (s) => s.followed = followed,
      service: _Running(known),
    );
    expect(p.model.follower!.trips[first.run]?.live?.departure[first.board], 120);
    expect(asked.where((a) => a.contains('trip')), isEmpty);
    await p.close();
  });

  test('an urgent notice goes when its time is over', () {
    final s = Follower(table, PlaceIndex(table), Online(get: (_) async => null), Followed(tight, from, to, filters));
    int? until(NoticeKind kind, int now) => usefulUntil(kind, s.check(now)!, now);
    final leave = first.from.departure, change = first.to.arrival;
    expect(until(NoticeKind.leave, start), leave + 60);
    expect(until(NoticeKind.getOff, leave + 60), change + 60);
    expect(until(NoticeKind.track, change), second.from.departure + 60);
    expect(until(NoticeKind.broken, start), isNull);
  });

  testWidgets('express: the next four departures, without the name of the stop', (tester) async {
    final asked = <String>[];
    final all = FakeTransitous(table);
    final p = await Phone.open(
      tester,
      start,
      here: near,
      prepare: (s) => s.live = const LiveSettings(onMobile: LiveMode.full),
      online: (path) {
        asked.add(path);
        return all.call(path);
      },
    );
    await p.tap('Экспресс');
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    await p.settle();
    await p.shot('32-express');
    expect(p.model.store.mapBoards, isTrue);
    final cards = tester.widgetList<BoardCard>(find.byType(BoardCard)).toList();
    expect(cards.where((c) => c.rows.length == 4), hasLength(greaterThanOrEqualTo(4)));
    for (final c in cards) {
      expect(c.rows, hasLength(lessThanOrEqualTo(4)));
      expect(c.rows.every((r) => r.time < start + 3700), isTrue);
      final box = tester.getRect(find.byWidget(c));
      expect(find.descendant(of: find.byWidget(c), matching: find.text(shortName(c.place.name))), findsNothing);
      for (final other in cards) {
        if (other != c) expect(box.overlaps(tester.getRect(find.byWidget(other))), isFalse);
      }
    }
    // The stop beside the traveller comes first.
    final mine = cards.singleWhere((c) => c.place == ebert);
    expect(mine.rows, hasLength(4));

    // Without the delays of the region a few of them are asked for online, once a minute.
    expect(asked, hasLength(inInclusiveRange(1, 6)));
    await tester.pump(const Duration(seconds: 12));
    await p.settle();
    expect(asked, hasLength(lessThanOrEqualTo(12)));
    expect({for (final a in asked) a.split('&time').first}, hasLength(asked.length));

    // A touch opens the station.
    await p.tap(find.byWidgetPredicate((w) => w is BoardCard && w.place == ebert));
    expect(inside(StationPanel, find.text('Ebertstraße')), findsOneWidget);
    await p.shot('33-express-station');
    await p.tap('Экспресс');
    expect(find.byType(BoardCard), findsNothing);
    await p.close();
  });

  testWidgets('express: boards go with their stops and come and go in a glide', (tester) async {
    final p = await Phone.open(tester, start);
    final map = tester.widget<TransitMap>(find.byType(TransitMap)).controller;
    Map<PlaceRef, Offset> offsets() => {
      for (final c in tester.widgetList<BoardCard>(find.byType(BoardCard)))
        c.place:
            tester.getTopLeft(find.byWidget(c)) - map.camera.latLngToScreenOffset(LatLng(c.place.lat, c.place.lon)),
    };
    double seen(PlaceRef place) => tester
        .widget<Opacity>(
          find.ancestor(
            of: find.byWidgetPredicate((w) => w is BoardCard && w.place == place),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;

    await p.tap('Экспресс');
    await p.settle();
    expect(offsets(), isNotEmpty);
    expect(offsets().keys.map(seen), everyElement(1));

    // The map is dragged by a hand's breadth: from frame to frame no board jumps.
    var before = offsets();
    final states = <double>{};
    for (var i = 0; i < 40; i++) {
      final c = map.camera.center;
      if (i < 25) map.move(LatLng(c.latitude + .0004, c.longitude + .0004), map.camera.zoom);
      await tester.pump(const Duration(milliseconds: 16));
      final after = offsets();
      for (final MapEntry(key: place, value: o) in after.entries) {
        states.add(seen(place));
        if (before[place] case final b?) expect((o - b).distance, lessThan(25), reason: '$place');
      }
      // Whoever leaves was nearly gone before.
      expect(before.keys.where((x) => !after.containsKey(x)), hasLength(lessThan(8)));
      before = after;
    }
    expect(states.where((s) => s > 0 && s < 1), isNotEmpty);
    await p.settle();
    expect(offsets().keys.map(seen), everyElement(1));
    await p.close();
  });

  testWidgets('a station: platforms and delays join the timetable', (tester) async {
    final hbf = engine.index.search('хбф', lat: 49, lon: 8.4).first;
    final own = departures(table, hbf.stops, start, limit: 6);
    final p = await Phone.open(
      tester,
      start,
      online: FakeTransitous(table, late: {for (final d in own) d.run: 240}).call,
      prepare: (s) => s.stations = [PlaceRef.of(hbf)],
    );
    await p.tap(inside(MapPanel, find.text('Karlsruhe Hbf')));
    await p.shot('34-station-live');
    expect(inside(StationPanel, text('+4 мин')), findsAtLeastNWidgets(3));
    expect(inside(StationPanel, text('путь')), findsAtLeastNWidgets(5));
    await p.tap(inside(StationPanel, text('+4 мин')));
    await p.shot('35-run-live');
    expect(inside(RunPanel, text('+4 мин')), findsOneWidget);
    await p.close();
  });

  testWidgets('large letters and a narrow phone break nothing', (tester) async {
    final late = {first.run: 0, second.run: 0};
    final p = await Phone.open(
      tester,
      start,
      online: FakeTransitous(table, late: late).call,
      here: from,
      prepare: (s) {
        saved(s);
        s.stations = [ebert, from];
      },
      textScale: 1.6,
      size: const Size(320, 640),
    );
    await p.shot('40-large-map');
    await p.tap('Экспресс');
    await p.settle();
    await p.shot('41-large-express');
    await p.tap(inside(MapPanel, find.text('Ebertstraße')));
    await p.shot('42-large-station');
    await p.tap(inside(StationPanel, find.byType(LineChip)).last);
    await p.shot('43-large-run');
    await p.section('Маршрут');
    await p.shot('44-large-ways-empty');
    await p.tap('Stuttgart Hbf');
    await p.shot('45-large-ways');
    await p.see(find.text('Позже'));
    await p.tap(find.byType(WayCard));
    await p.shot('46-large-journey');
    await p.tap('Следить за поездкой');
    await p.shot('47-large-following');
    await p.see(find.text('Закончить слежение'));
    await p.shot('48-large-following-below');
    await p.section('Карта');
    await p.shot('49-large-map-following');
    await p.section('Маршрут');
    await p.tap(find.byKey(Shell.handle));
    await p.shot('49-large-ways-folded');
    await p.section('Поездки');
    await p.shot('50-large-trips');
    late[p.model.store.followed!.journey.rides.first.run] = 1500;
    await tester.pump(const Duration(seconds: 61));
    await p.settle();
    await p.section('Поездки');
    expect(p.model.status!.broken, isTrue);
    await p.shot('51-large-broken');
    await p.tap(find.byType(FollowedCard));
    await p.shot('51-large-broken-open');
    expect(tester.takeException(), isNull);
    await p.close();
  });
}

String shortOf(String name) => name.replaceFirst('Karlsruhe ', '');
