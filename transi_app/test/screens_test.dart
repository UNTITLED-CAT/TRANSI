import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show Distance, LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/filters_sheet.dart';
import 'package:transi/ui/map_boards.dart';
import 'package:transi/ui/map_layers.dart';
import 'package:transi/ui/over_map.dart';
import 'package:transi/ui/panels/home_panel.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/panels/map_panel.dart';
import 'package:transi/ui/panels/run_panel.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/panels/ways_panel.dart';
import 'package:transi/ui/parts.dart';
import 'package:transi/ui/shell.dart';
import 'package:transi/ui/tiles.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

const ebert = PlaceRef('Karlsruhe Ebertstraße', 48.99455, 8.39507);

/// A few minutes on foot from there.
const home = PlaceRef('Моё место', 48.9932, 8.3930);

void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 28, 17, 40);
  MapController map(WidgetTester t) => t.widget<TransitMap>(find.byType(TransitMap)).controller;
  final star = find.descendant(of: find.byType(MapPanel), matching: find.text('Ebertstraße'));
  Finder line(String l) => find.descendant(of: find.byType(StationPanel), matching: find.widgetWithText(LineChip, l));

  testWidgets('the map: a line to find a station, and the nearest usual trip', (tester) async {
    final s = await Phone.open(tester, evening, here: home, prepare: (x) => x.tripBar = TripBarMode.always);
    await s.shot('01-map');
    expect(find.text('Найти станцию'), findsOneWidget);
    // From Ebertstraße: that is where the traveller is.
    expect(find.descendant(of: find.byType(TripBar), matching: find.text('Mühlburger Tor')), findsOneWidget);
    expect(find.textContaining('выйти через', findRichText: true), findsOneWidget);
    // The panel can be pulled up although little stands in it, and the express mode takes it down.
    final field = find.text('Найти станцию'), low = tester.getTopLeft(field).dy;
    await tester.drag(field, const Offset(0, -200));
    await s.settle();
    expect(tester.getTopLeft(field).dy, lessThan(low - 150));
    await s.tap('Экспресс');
    expect(tester.getTopLeft(field).dy, low);
    await s.tap('Экспресс');

    await s.tap(find.byType(TripBar));
    expect(find.byType(WayCard), findsAtLeastNWidgets(2));
    expect(find.text('Ebertstraße'), findsOneWidget);
    await s.close();
  });

  testWidgets('the stations with a star are out of sight until the panel is opened', (tester) async {
    final s = await Phone.open(tester, evening, here: home, prepare: (x) => x.stations = const [ebert]);
    final menu = tester.getTopLeft(find.byType(NavigationBar)).dy, handle = find.byKey(Shell.handle);
    expect(tester.getTopLeft(star).dy, greaterThanOrEqualTo(menu));
    await s.shot('17-map-low');
    await s.tap(handle);
    expect(tester.getBottomLeft(star).dy, lessThan(menu));
    await s.shot('18-map-open');
    await s.tap(handle);
    expect(tester.getTopLeft(star).dy, greaterThanOrEqualTo(menu));
    // The way back from a station leads to the map as it is usually.
    await s.tap(handle);
    await s.tap(star);
    expect(find.byType(StationPanel), findsOneWidget);
    await s.tap(find.byTooltip('Назад').first);
    expect(tester.getTopLeft(star).dy, greaterThanOrEqualTo(menu));
    await s.close();
  });

  testWidgets('a trip is kept from the list, and with the star also from the present place', (tester) async {
    final s = await Phone.open(tester, evening, here: home, prepare: (x) => x.trips = const []);
    Future<void> choose(String name) async {
      await tester.enterText(find.byType(TextField), name);
      await s.settle();
      await s.tap(find.byType(ListTile));
    }

    await s.section('Поездки');
    await s.tap(find.byTooltip('Добавить маршрут'));
    // The same panel as in the section of the ways.
    expect(find.text('Новый маршрут'), findsOneWidget);
    await s.tap(find.text('Откуда?').last);
    await choose('Ebertstr');
    await s.shot('19-trip-new');
    await s.tap('Куда?');
    await choose('Durlacher Tor');
    await s.shot('19-trip-chosen');
    await s.tap('Добавить в избранное');
    expect(find.text('Мои поездки'), findsOneWidget);
    expect(s.model.titleOf(s.model.store.trips.single.from), 'Ebertstraße');
    expect(find.textContaining('Durlacher Tor'), findsWidgets);
    await s.shot('19-trips-added');

    await s.section('Маршрут');
    await s.tap('Куда?');
    await choose('Mühlburger Tor');
    // With the goal first nobody takes the present place for the start.
    expect(find.text('Откуда?').hitTestable(), findsOneWidget);
    expect(find.text('Моё место'), findsNothing);
    expect(find.byType(WayCard), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await s.shot('19-open-start');
    await s.tap('От моего места');
    expect(find.text('Моё место'), findsOneWidget);
    await s.tap(find.byTooltip('Добавить в мои поездки'));
    expect(s.model.titleOf(s.model.store.trips.last.to), 'Mühlburger Tor');
    expect(s.model.store.trips.last.from.name, isNot(home.name));
    expect(find.textContaining('Сохранено: '), findsOneWidget);
    await s.tap(find.byTooltip('Убрать из моих поездок'));
    expect(s.model.store.trips, hasLength(1));
    await s.close();
  });

  testWidgets('the nearest trip stands on the map only for those who ask for it', (tester) async {
    final s = await Phone.open(tester, evening, here: home), bar = find.byType(TripBar);
    expect(s.model.store.trips, isNotEmpty);
    expect(bar, findsNothing);
    s.model.setTripBar(TripBarMode.once);
    await s.settle();
    expect(bar, findsOneWidget);
    expect((Store(s.model.store.file)..load()).tripBar, TripBarMode.once);
    await s.section('Поездки');
    await s.section('Карта');
    expect(bar, findsNothing);
    s.model.setTripBar(TripBarMode.always);
    await s.settle();
    expect(bar, findsOneWidget);
    await s.section('Поездки');
    await s.section('Карта');
    expect(bar, findsOneWidget);
    await s.tap(find.byTooltip('Скрыть поездку'));
    expect(bar, findsNothing);
    s.model.setTripBar(TripBarMode.never);
    await s.settle();
    expect(bar, findsNothing);
    // What the versions before have left there on their own does not count.
    final file = s.model.store.file, kept = file.readAsStringSync();
    file.writeAsStringSync(kept.replaceFirst('{', '{"tripBar":"once",'));
    expect((Store(file)..load()).tripBar, TripBarMode.never);
    await s.close();
  });

  testWidgets('a station is found by a misspelt Cyrillic name and stands in the middle of the free map', (
    tester,
  ) async {
    final s = await Phone.open(tester, evening);
    await s.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'мюльбур тор');
    await s.settle();
    await s.shot('02-picker');
    await s.tap(find.textContaining('Mühlburger Tor'));
    expect(find.descendant(of: find.byType(StationPanel), matching: find.text('Mühlburger Tor')), findsOneWidget);
    await s.shot('03-station');
    final camera = map(tester).camera, at = camera.latLngToScreenOffset(const LatLng(49.0107, 8.3831));
    final free = tester.getTopLeft(find.byType(StationPanel)).dy;
    expect(camera.zoom, greaterThanOrEqualTo(15));
    expect(at.dx, closeTo(195, 12));
    expect(at.dy, closeTo((30 + free) / 2, 25));
    await s.close();
  });

  testWidgets('a station: its lines can be chosen, a star keeps it on the map', (tester) async {
    final s = await Phone.open(tester, evening, here: home, prepare: (s) => s.recent = [ebert]);
    await s.tap('Найти станцию');
    await s.tap('Karlsruhe Ebertstraße');
    expect(find.textContaining('идти'), findsOneWidget);
    expect(line('2'), findsAtLeastNWidgets(2));
    expect(line('3'), findsAtLeastNWidgets(2));
    await s.tap(line('3').first);
    expect(line('2'), findsOneWidget); // only the switch itself is left
    expect(line('3'), findsAtLeastNWidgets(2));
    await s.shot('04-station-line');
    await s.tap('Все');
    expect(line('2'), findsAtLeastNWidgets(2));

    await s.tap(find.byTooltip('Добавить в избранное'));
    expect(s.model.store.stations, [ebert]);
    await s.swipeBack();
    expect(find.byType(StationPanel), findsNothing);
    await s.shot('05-map-star');
    // The same from the map itself.
    await s.tap(find.descendant(of: find.byType(StopsLayer), matching: find.text('Ebertstraße')));
    await s.tap(find.byTooltip('Убрать из избранного'));
    expect(s.model.store.stations, isEmpty);
    await s.close();
  });

  testWidgets('the two ways back: the arrow goes to what was chosen before, the phone lets go of all', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.camera = (49.0, 8.42, 13));
    LatLng middle() => map(tester).camera.center;
    void look(double lat, double lon) => map(tester).move(LatLng(lat, lon), map(tester).camera.zoom);
    Finder station(String name) => find.descendant(of: find.byType(StationPanel), matching: find.text(name));
    Future<void> touch(PlaceRef p) async {
      look(p.lat, p.lon);
      await s.settle();
      tester.widget<TransitMap>(find.byType(TransitMap)).onStop!(p);
      await s.settle();
    }

    final start = middle();
    await s.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'мюльбур тор');
    await s.settle();
    await s.tap(find.textContaining('Mühlburger Tor'));
    final first = middle();
    // Two more from the map, which was moved to find them.
    await touch(ebert);
    await touch(const PlaceRef('Karlsruhe Marktplatz', 49.0094, 8.4040));
    expect(station('Marktplatz'), findsOneWidget);
    final arrow = find.byTooltip('Назад');
    await s.tap(arrow);
    expect(station('Ebertstraße'), findsOneWidget);
    expect(middle().longitude, closeTo(ebert.lon, .001));
    await s.tap(arrow);
    expect(station('Mühlburger Tor'), findsOneWidget);
    expect(const Distance()(middle(), first), lessThan(60));

    // Forward again, the map is moved, then the button of the phone.
    await touch(ebert);
    look(49.02, 8.37);
    await s.settle();
    final here = middle();
    await s.swipeBack();
    expect(find.byType(StationPanel), findsNothing);
    expect(find.text('Найти станцию'), findsOneWidget);
    expect(middle(), here);
    expect(here, isNot(start));
    await s.close();
  });

  testWidgets('it takes two to leave the app', (tester) async {
    final s = await Phone.open(tester, evening);
    final left = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') left.add(call.method);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    var at = evening.toDouble();
    clock.exactNow = () => at;
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Нажмите «Назад» ещё раз, чтобы выйти'), findsOneWidget);
    await s.shot('16-leave');
    at += 5;
    await tester.binding.handlePopRoute();
    expect(left, isEmpty);
    at += 1;
    await tester.binding.handlePopRoute();
    expect(left, hasLength(1));
    // From another section it leads to the map first.
    await s.section('Поездки');
    at += 1;
    await tester.binding.handlePopRoute();
    await s.settle();
    expect(find.text('Найти станцию'), findsOneWidget);
    expect(left, hasLength(1));
    await s.close();
  });

  testWidgets('from a station into the section of the ways, with and without the present place', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    await s.tap(star);
    await s.tap('Поехать сюда');
    await s.shot('06-lost');
    // The phone does not say where it is: that is told, and another start can be chosen.
    expect(find.textContaining('Телефон не сообщил'), findsOneWidget);
    Phone.here = const PlaceRef('Моё место', 49.0107, 8.3831);
    await s.tap('Попробовать ещё раз');
    expect(find.text('Моё место'), findsOneWidget);
    expect(find.byType(WayCard), findsAtLeastNWidgets(1));

    // The station still stands where it was.
    await s.section('Карта');
    expect(find.byType(StationPanel), findsOneWidget);
    await s.tap('Поехать отсюда');
    expect(find.text('Куда?'), findsOneWidget);
    expect(find.descendant(of: find.byType(WaysPanel), matching: find.text('Ebertstraße')), findsOneWidget);
    await s.shot('06-ways-from-station');
    await s.tap('Stuttgart Hbf');
    expect(find.byType(WayCard), findsAtLeastNWidgets(1));
    await s.close();
  });

  testWidgets('ways: the start offers the usual ones, back and swap work', (tester) async {
    const durlach = PlaceRef('Karlsruhe-Durlach', 49.00214, 8.46266);
    final s = await Phone.open(tester, evening, prepare: (s) => s.recent = [durlach, ebert]);
    await s.section('Маршрут');
    await s.shot('07-ways-empty');
    expect(find.text('Недавние места'), findsOneWidget);
    expect(find.text('Мои поездки'), findsOneWidget);
    expect(find.byTooltip('Назад'), findsNothing);
    await s.tap('Stuttgart Hbf');
    await s.shot('08-ways');
    expect(find.byType(WayCard), findsAtLeastNWidgets(2));
    // The Deutschlandticket is on from the start: no ICE.
    expect(find.descendant(of: find.byType(WayCard), matching: find.textContaining('ICE')), findsNothing);
    double y(String t) => tester.getTopLeft(find.text(t)).dy;
    expect(y('Karlsruhe Hbf'), lessThan(y('Stuttgart Hbf')));
    await s.tap(find.byTooltip('Поменять местами'));
    expect(y('Stuttgart Hbf'), lessThan(y('Karlsruhe Hbf')));
    expect(find.byType(WayCard), findsAtLeastNWidgets(1));
    // From a place to itself there is nothing to look for, not even a ride away and back.
    await s.tap(find.text('Karlsruhe Hbf').last);
    await tester.enterText(find.byType(TextField), 'Stuttgart Hbf');
    await s.settle();
    await s.tap(find.byType(ListTile).first);
    expect(find.textContaining('одно и то же место'), findsOneWidget);
    expect(find.byType(WayCard), findsNothing);
    await s.shot('08-same');
    await s.tap(find.byTooltip('Назад'));
    expect(find.text('Куда?'), findsOneWidget);
    await s.close();
  });

  testWidgets('the panel of the ways folds up to its fields, and stays so until something is asked', (tester) async {
    final s = await Phone.open(tester, evening, here: home), handle = find.byKey(Shell.handle);
    final menu = tester.getTopLeft(find.byType(NavigationBar)).dy;
    double top(Finder f) => tester.getTopLeft(f).dy;
    void folded(Finder below) {
      final row = tester.getBottomLeft(find.byTooltip('Фильтры: 1')).dy;
      expect(row, inInclusiveRange(menu - 20, menu));
      expect(top(below), greaterThanOrEqualTo(menu));
      expect(find.byTooltip('Слои карты'), findsOneWidget);
      expect(find.byType(AgePill), findsNothing);
    }

    // It opens with the map above it.
    await s.section('Маршрут');
    expect(top(handle), inInclusiveRange(menu * .25, menu * .55));
    await s.tap(handle);
    folded(find.text('Мои поездки'));
    await s.shot('07-ways-folded');
    await s.section('Карта');
    expect(top(handle), greaterThan(menu - 100));
    await s.section('Маршрут');
    folded(find.text('Мои поездки'));

    await tester.drag(handle, const Offset(0, -500));
    await s.settle();
    await s.tap('Stuttgart Hbf');
    expect(top(find.byType(WayCard).first), lessThan(menu));
    // Pulled down by hand it stops there too.
    await tester.drag(handle, const Offset(0, 700));
    await s.settle();
    folded(find.byType(WayCard).first);
    await s.shot('08-ways-folded');
    await s.tap(find.byTooltip('Поменять местами'));
    expect(top(find.byType(WayCard).first), lessThan(menu));
    await s.close();
  });

  testWidgets('filters change the ways at once, and what they cost is said', (tester) async {
    final s = await Phone.open(tester, evening);
    await s.section('Маршрут');
    await s.tap('Stuttgart Hbf');
    final ice = find.descendant(of: find.byType(WayCard), matching: find.textContaining('ICE'));
    expect(find.textContaining('без Deutschlandticket', findRichText: true), findsOneWidget);
    expect(find.textContaining('Фильтр стоит вам', findRichText: true), findsOneWidget);
    await s.see(find.text('Показать'));
    await s.shot('09-price');
    await s.tap('Показать');
    expect(s.model.filters.count, 0);
    expect(ice, findsWidgets);
    expect(find.text('Показать'), findsNothing);

    await s.tap(find.byTooltip('Фильтры'));
    await s.shot('10-filters');
    await s.tap('DTICKET');
    expect(s.model.filters.options.avoid, {Mode.longDistance});
    // The trains that the ticket rules out take it away when they are asked for.
    await s.tap('ICE и IC');
    expect(s.model.filters.count, 0);
    await s.tap('DTICKET');
    // One kind of transport always stays.
    for (final name in ['ЛРТ', 'Автобус', 'RE и RB', 'Остальное']) {
      await s.tap(find.descendant(of: find.byType(ModeTiles), matching: find.text(name)));
    }
    expect(ModeGroup.values.where(s.model.filters.uses), [ModeGroup.rest]);
    await s.tap('Сбросить');
    expect(s.model.filters.count, 0);
    await s.tap('DTICKET');
    await s.tap('+5');
    await s.tap('15');
    expect(s.model.filters.options.maxWalk, 900);
    await s.shot('10-filters-on');
    await s.swipeBack();
    expect(find.byType(FiltersSheet), findsNothing);
    expect(find.byTooltip('Фильтры: 3'), findsOneWidget);
    expect(ice, findsNothing);
    await s.close();
  });

  testWidgets('every section keeps what stands in it', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    await s.tap(star);
    await s.tap(line('3').first);
    map(tester).move(const LatLng(48.9990, 8.3900), 16);
    await s.section('Маршрут');
    await s.tap('Stuttgart Hbf');
    await s.tap(find.byType(WayCard).at(1));
    final title = tester.widget<Text>(find.textContaining('На месте в').first).data!;
    final seen = map(tester).camera;

    // The map stays where it is, whatever stands over it.
    await s.section('Карта');
    expect(find.byType(StationPanel), findsOneWidget);
    expect(line('2'), findsOneWidget); // the choice of the line is still there
    expect(map(tester).camera.center, seen.center);
    expect(map(tester).camera.zoom, seen.zoom);

    await s.section('Маршрут');
    expect(find.byType(JourneyPanel), findsOneWidget);
    expect(find.text(title), findsOneWidget);
    // Once more: back to the start of the section.
    await s.section('Маршрут');
    expect(find.text('Куда?'), findsOneWidget);
    await s.section('Карта');
    await s.section('Карта');
    expect(find.text('Найти станцию'), findsOneWidget);
    await s.close();
  });

  testWidgets('a station is named without a star, and found by both names', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    await s.tap(star);
    await s.tap(find.byTooltip('Убрать из избранного'));
    await s.tap(find.byTooltip('Своё название'));
    await tester.enterText(find.byType(TextField), 'Дача');
    await s.tap('Готово');
    expect(s.model.titleOf(ebert), 'Дача');
    expect(s.model.isStarred(ebert), isFalse);
    final original = s.model.store.names.single.name;

    await s.section('Маршрут');
    await s.tap('Куда?');
    for (final typed in ['дач', original]) {
      await tester.enterText(find.byType(TextField), typed);
      await s.settle();
      expect(find.widgetWithText(ListTile, 'Дача'), findsOneWidget);
    }
    await s.tap(find.widgetWithText(ListTile, 'Дача'));
    expect(find.text('Дача'), findsOneWidget);

    // A star takes the name along, and leaves it when it goes.
    s.model.toggleStar(ebert);
    expect(s.model.store.stations.single.label, 'Дача');
    expect(s.model.store.names, isEmpty);
    s.model.toggleStar(ebert);
    expect(s.model.titleOf(ebert), 'Дача');
    await s.close();
  });

  testWidgets('ways: the calendar beside the filters sets the time', (tester) async {
    final s = await Phone.open(tester, evening);
    await s.section('Маршрут');
    await s.tap('Stuttgart Hbf');
    expect(find.byIcon(Icons.extension_outlined), findsNothing);
    await s.tap(find.byTooltip('Дата и время'));
    await s.tap('Прибытие');
    await s.tap('Показать варианты');
    expect(find.textContaining(RegExp(r'^к \d\d:\d\d$')), findsOneWidget);
    await s.tap(find.byTooltip('Дата и время'));
    await s.tap('Ехать сейчас');
    expect(find.textContaining(RegExp(r'^к \d\d:\d\d$')), findsNothing);
    await s.close();
  });

  testWidgets('what stands on the map comes and goes softly', (tester) async {
    final s = await Phone.open(tester, evening);
    double seen(Type of) {
      final fade = find.ancestor(of: find.byType(of), matching: find.byType(FadeTransition));
      return fade.evaluate().isEmpty ? 0 : tester.widget<FadeTransition>(fade.first).opacity.value;
    }

    for (final to in [Section.route, Section.map, Section.trips, Section.map]) {
      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(to.title)));
      await tester.pump();
      final way = <(double, double)>[];
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        way.add((seen(ExpressPill), seen(AgePill)));
      }
      final end = to == Section.map ? 1.0 : 0.0;
      expect(way.last, (end, end), reason: 'to $to');
      expect(way.where((w) => w.$1 > 0 && w.$1 < 1).length, greaterThan(10), reason: 'to $to');
      expect(way.where((w) => w.$2 > 0 && w.$2 < 1).length, greaterThan(10), reason: 'to $to');
    }
    await s.close();
  });

  testWidgets('from section to section the panel glides, and the map stays', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    final camera = tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!.camera;
    double edge(Section of) =>
        tester.getTopLeft(find.descendant(of: find.byKey(ValueKey(of)), matching: find.byKey(Shell.handle))).dy;
    Future<void> touch(Section to) =>
        tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(to.title)));
    double pill() => tester.getBottomLeft(find.byType(ExpressPill)).dy;
    final heights = {Section.map: edge(Section.map)}, over = heights[Section.map]! - pill();
    var last = Section.map;
    for (final to in [Section.route, Section.trips, Section.map, Section.trips, Section.route, Section.map]) {
      final from = edge(last);
      await touch(to);
      await tester.pump();
      expect(edge(to), closeTo(from, .01), reason: 'from $last to $to: the first picture');
      final way = <double>[from];
      for (var i = 0; i < 25; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        way.add(edge(to));
        if (to == Section.map) expect(edge(to) - pill(), closeTo(over, .01));
        // Both panels have one edge.
        if (find.byKey(Shell.handle).evaluate().length > 1) expect(edge(last), closeTo(edge(to), .01));
      }
      final end = way.last, steps = [for (var i = 1; i < way.length; i++) (way[i] - way[i - 1]) * (end - from).sign];
      expect(steps.every((d) => d >= -.01), isTrue, reason: 'there and not back');
      expect(steps.every((d) => d <= (end - from).abs() * .3 + .01), isTrue, reason: 'without a leap');
      expect(find.byKey(Shell.handle), findsOneWidget);
      await s.settle();
      expect(edge(to), closeTo(end, .01));
      expect(heights.putIfAbsent(to, () => end), closeTo(end, .01));
      last = to;
    }
    expect(heights[Section.trips], heights[Section.route]);
    expect(tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!.camera, camera);

    // Another touch on the way goes on from where the panel is.
    await touch(Section.trips);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 80));
    final there = edge(Section.trips);
    expect(there, inExclusiveRange(heights[Section.trips]!, heights[Section.map]!));
    await touch(Section.map);
    await tester.pump();
    expect(edge(Section.map), closeTo(there, .01));
    await s.settle();
    expect(edge(Section.map), closeTo(heights[Section.map]!, .01));

    // The map that was pulled up goes from there, and is low again the next time.
    await tester.drag(find.byKey(Shell.handle), const Offset(0, -400));
    await s.settle();
    final high = edge(Section.map);
    await touch(Section.route);
    await tester.pump();
    expect(edge(Section.route), closeTo(high, .01));
    await s.settle();
    await touch(Section.map);
    await s.settle();
    expect(edge(Section.map), closeTo(heights[Section.map]!, .01));
    await s.close();
  });

  testWidgets('a station with a star is a card with its next departures', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    await tester.drag(find.byKey(Shell.handle), const Offset(0, -500));
    await s.settle();
    final card = find.ancestor(of: star, matching: find.byType(InkWell));
    expect(tester.getSize(card.first).width, greaterThan(tester.getSize(find.byType(MapPanel)).width - 4));
    expect(find.descendant(of: card.first, matching: find.byType(BoardLine)), findsNWidgets(4));
    await s.shot('01-cards');
    await s.close();
  });

  testWidgets('the way back stays inside the section, then leads to the map', (tester) async {
    final s = await Phone.open(tester, evening, prepare: (s) => s.stations = [ebert]);
    await s.tap(star);
    await s.section('Поездки');
    await s.shot('11-trips');
    expect(find.text('Мои поездки'), findsOneWidget);
    expect(find.text('Места'), findsOneWidget);
    // The next ride of every trip.
    expect(find.descendant(of: find.byType(HomePanel), matching: find.byType(LineChip)), findsAtLeastNWidgets(4));
    await s.tap(find.descendant(of: find.byType(HomePanel), matching: find.text('Stuttgart Hbf')));
    await s.tap(find.byType(WayCard));
    expect(find.text('Следить за поездкой'), findsOneWidget);
    await s.shot('12-journey');
    await s.tap(find.byTooltip('Назад'));
    expect(find.byType(WayCard), findsAtLeastNWidgets(2));
    await s.swipeBack();
    expect(find.text('Мои поездки'), findsOneWidget);
    await s.swipeBack();
    // The station was left open there.
    expect(find.byType(StationPanel), findsOneWidget);
    await s.swipeBack();
    expect(find.text('Найти станцию'), findsOneWidget);
    await s.close();
  });

  testWidgets('vehicles: a touch opens the run, and they can be taken off the map', (tester) async {
    final s = await Phone.open(tester, evening);
    int vehicles() => s.scene.shown.length;
    expect(vehicles(), greaterThan(5));
    await s.tapVehicle('5');
    expect(find.byType(RunPanel), findsOneWidget);
    expect(vehicles(), 1);
    await s.shot('14-run-from-map');
    // The stops behind take one line until they are asked for.
    final rows = find.byType(CallRow).evaluate().length;
    await s.tap(find.textContaining('Раньше ещё'));
    expect(find.byType(CallRow).evaluate().length, greaterThan(rows));
    await s.tap(find.byTooltip('Назад'));
    expect(vehicles(), greaterThan(5));

    await s.tap(find.byTooltip('Слои карты'));
    await s.shot('13-layers');
    Set<Mode> modes() => {for (final v in s.scene.shown) v.line.mode};
    expect(modes(), containsAll([Mode.tram, Mode.suburban]));
    await s.tap('ЛРТ');
    expect(modes().intersection(ModeGroup.city.modes), isEmpty);
    await s.tap('DTICKET');
    expect((s.model.store.shows(Mode.longDistance), s.model.store.shows(Mode.regional)), (false, true));
    await s.shot('13-layers-no-trams');
    await s.tap('Скрыть весь');
    expect(vehicles(), 0);
    await s.tap('Показать весь');
    expect(Mode.values.every(s.model.store.shows), isTrue);
    expect(vehicles(), greaterThan(5));
    await s.tap('Без живых данных');
    expect(vehicles(), 0);
    expect(s.model.store.hidden, {MapLayer.unsure});
    await s.close();
  });
}
