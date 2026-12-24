import 'dart:io';

import 'package:flutter_map/flutter_map.dart' show MapCamera;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/online.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/logic/usage.dart';
import 'package:transi/ui/panels/home_panel.dart';
import 'package:transi/ui/panels/map_panel.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 28, 17, 40);
  const home = PlaceRef('Моё место', 48.9932, 8.3930);

  Future<void> settings(Phone s) async {
    await s.section('Поездки');
    await s.tap(find.byTooltip('Настройки'));
  }

  testWidgets('a new phone starts with a welcome and without the trips of somebody else', (tester) async {
    final s = await Phone.open(
      tester,
      evening,
      prepare: (store) => store
        ..isNew = true
        ..trips = []
        ..filters = const Filters(),
    );
    await s.shot('70-welcome');
    expect(find.byType(MapPanel), findsNothing);
    await s.tap('У меня Deutschlandticket');
    await s.tap('Открыть карту');
    expect(find.byType(MapPanel), findsOneWidget);
    expect(find.byType(TripBar), findsNothing);
    expect((Store(s.model.store.file)..load(first: true)).isNew, isFalse);
    expect(s.model.filters.deutschlandticket, isTrue);
    await s.section('Поездки');
    await s.shot('71-no-trips');
    expect(find.textContaining('появится здесь'), findsOneWidget);
    await s.close();
  });

  test('only a phone without a file is new', () {
    final dir = Directory.systemTemp.createTempSync('store');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/state.json');
    expect((Store(file)..load(first: true)).isNew, isTrue);
    (Store(file)..load(first: true)).save();
    // It was closed before the welcome was read.
    expect((Store(file)..load(first: true)).isNew, isTrue);
    file.writeAsStringSync(file.readAsStringSync().replaceFirst('"isNew":true,', ''));
    expect((Store(file)..load(first: true)).isNew, isFalse);
  });

  testWidgets('the look of the vehicles and the express mode follow the settings', (tester) async {
    final s = await Phone.open(tester, evening);
    await settings(s);
    await s.shot('72-settings');
    await s.tap('Карта и транспорт');
    await s.shot('73-map-settings');
    expect(find.text('Как было'), findsNothing);
    await s.tap('Подробно');
    await tester.drag(find.byType(Slider).first, const Offset(-300, 0));
    await s.settle();
    expect(s.model.store.vehicles.length, .25);
    await s.shot('74-short-strips');
    await s.tap('Издалека');
    expect(s.model.store.vehicles.busesFrom, 13);
    await s.tap('Как было');
    expect(s.model.store.vehicles.toJson(), isEmpty);
    await s.swipeBack();

    await s.tap('Экспресс');
    await s.tap('Ближайшие рейсы у станций');
    await s.tap('6');
    await s.tap('N S W O');
    await s.shot('75-express-settings');
    expect((s.model.store.express.rows, s.model.store.express.letters), (6, CompassLetters.german));
    await s.swipeBack();
    expect(find.textContaining('рейсов в окне: 6, буквы N S W O'), findsOneWidget);
    await s.swipeBack();
    await s.section('Карта');
    await s.shot('76-six-rows');
    await s.close();
  });

  testWidgets('a slow walker sets out earlier, and the filters can be cleared without losing that', (tester) async {
    final s = await Phone.open(tester, evening, here: home);
    const goal = PlaceRef('Karlsruhe Ebertstraße', 48.99455, 8.39507);
    final usual = s.model.walkTo(goal)!;
    await settings(s);
    await s.tap('Маршрут');
    await s.tap('Медленный');
    await s.shot('77-route-settings');
    expect(s.model.walkTo(goal), (usual * 1.3).round());
    expect(s.model.filters.options.walkFactor, 1.3);
    await s.tap('Все фильтры поиска');
    await s.tap('Сбросить');
    expect((s.model.filters.pace, s.model.filters.count), (1.3, 0));
    await s.close();
  });

  testWidgets('what is told on a journey, and how often the city is fetched', (tester) async {
    final s = await Phone.open(tester, evening);
    await settings(s);
    await s.tap('Уведомления в поездке');
    await s.tap('За 10 мин');
    await s.tap('Есть путь быстрее');
    await s.shot('78-notices');
    final n = s.model.store.notices;
    expect((n.leaveAhead, n.tells(NoticeKind.faster), n.tells(NoticeKind.broken)), (600, false, true));
    await s.swipeBack();
    expect(find.textContaining('за 10 мин'), findsOneWidget);
    await s.tap('Живые данные');
    await s.tap('2 мин');
    await s.shot('79-live');
    expect(s.model.store.live.everyOnWifi, 120);
    expect(find.textContaining('Загружено в этом месяце'), findsOneWidget);
    await s.close();
  });

  testWidgets('the map opens where it was left, and in another region in its middle', (tester) async {
    MapCamera camera() => tester.widget<TransitMap>(find.byType(TransitMap)).controller.camera;
    var s = await Phone.open(tester, evening, prepare: (store) => store.camera = (49.0, 8.47, 15));
    expect((camera().center.latitude, camera().center.longitude, camera().zoom), (49.0, 8.47, 15));
    // A station moves the map, but it is not the place to come back to.
    await s.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'мюльбур тор');
    await s.settle();
    await s.tap(find.textContaining('Mühlburger Tor'));
    expect(camera().center.longitude, lessThan(8.44));
    s.model.pause();
    expect((Store(s.model.store.file)..load()).camera, (49.0, 8.47, 15));
    await s.close();
    // Places far from the region come to it, so the map may stand there too.
    s = await Phone.open(tester, evening, prepare: (store) => store.camera = (52.5, 13.4, 15));
    expect(camera().center.latitude, 52.5);
    await s.model.openRegion('berlin');
    expect((Store(s.model.store.file)..load()).camera, isNull);
    await s.close();
  });

  test('what is received is counted by month and by network', () {
    final dir = Directory.systemTemp.createTempSync('usage');
    addTearDown(() => dir.deleteSync(recursive: true));
    clock.now = () => localTime(2026, 12, 31, 12);
    final app = Usage.ofApp(dir), service = Usage.ofService(dir);
    Online.received += 1000;
    app.note(wifi: true);
    service.note(wifi: false);
    Online.received += 50;
    app.note(wifi: false);
    expect(Usage.total(dir), (wifi: 1000, mobile: 1050));
    clock.now = () => localTime(2027, 1, 2, 12);
    expect(Usage.total(dir), (wifi: 0, mobile: 0));
    Online.received += 7;
    app.note(wifi: true);
    expect(Usage.total(dir), (wifi: 7, mobile: 0));
  });
}
