import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart' show TextField;
import 'package:transi/logic/app_model.dart';
import 'package:transi/logic/cells.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/ui/panels/run_panel.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/parts.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

/// The real cell of the timetable around Pforzheim.
const _source = '../transit_core/test/times', _cell = (536, 352);
const _name = '268-176-7f7a4837a0f4.times';
const pforzheim = PlaceRef('Pforzheim Hbf', 48.89385, 8.70316), hbf = PlaceRef('Karlsruhe Hbf', 48.99328, 8.40113);

void main() {
  setUpAll(loadFonts);
  final start = localTime(2026, 12, 28, 10), base = Phone.data.table;
  final asked = <String>[];
  Uint8List? Function(String name, Uint8List body) answer = (_, body) => body;
  setUp(() {
    asked.clear();
    answer = (_, body) => body;
    clock.now = () => start;
  });

  CellStore store(Directory dir, String source) => CellStore(
    dir,
    source,
    fetch: (name, {from = 0, size}) async {
      asked.add(size == null ? name : 'part $from $size');
      final file = File('$_source/$name');
      if (!file.existsSync()) return null;
      final all = file.readAsBytesSync();
      return answer(name, size == null ? all : Uint8List.sublistView(all, from, from + size));
    },
  );

  /// The joining happens in an isolate, outside of the time of the test.
  Future<void> wait(WidgetTester tester) async {
    for (var i = 0; i < 25; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('the map fetches the town that it shows, and the station has its buses', (tester) async {
    final p = await Phone.open(tester, start, streets: true, cells: store, prepare: (s) => s.trips = const []);
    final m = p.model;
    // Around the middle of the region nothing is missing.
    await wait(tester);
    expect(asked, isEmpty);
    final run = m.table.tripByIds.values.first << 6 | 5, line = m.table.patternOf(run).line.name;

    tester.widget<TransitMap>(find.byType(TransitMap)).controller.move(LatLng(pforzheim.lat, pforzheim.lon), 14.5);
    await wait(tester);
    expect(asked, ['times.json', 'part 0 259053']);
    expect(m.table.tripIds.length, greaterThan(base.tripIds.length + 5000));
    expect(m.table.patternOf(run).line.name, line);
    expect(m.knows(pforzheim), isTrue);
    await p.sharpen();
    await p.shot('70-pforzheim');
    await p.tap('Экспресс');
    await p.shot('71-pforzheim-express');

    await p.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'pforzheim leopoldplatz');
    await p.settle();
    await p.tap(find.textContaining('Leopoldplatz').first);
    expect(
      find.descendant(of: find.byType(StationPanel), matching: find.widgetWithText(LineChip, '602')),
      findsWidgets,
    );
    await p.shot('72-pforzheim-station');
    // Asked once is enough.
    expect(asked, hasLength(2));
    await p.close();
  });

  testWidgets('a trip on the screen stays the same while a town comes to it', (tester) async {
    final p = await Phone.open(tester, start, cells: store, prepare: (s) => s.trips = const []);
    await p.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'europaplatz');
    await p.settle();
    await p.tap(find.textContaining('Europaplatz').first);
    await p.tap(find.descendant(of: find.byType(StationPanel), matching: find.textContaining('Durlach')).first);
    String title() => tester.widget<RunPanel>(find.byType(RunPanel)).run.toString();
    final before = title(),
        names = p.model.table.patternOf(int.parse(before)).stops.map((s) => p.model.table.stopNames[s]);
    final shown = names.toList();
    await tester.runAsync(() => p.model.reach([_cell]));
    await p.settle();
    expect(p.model.table.stopCount, greaterThan(base.stopCount));
    expect(title(), before);
    expect([for (final s in p.model.table.patternOf(int.parse(before)).stops) p.model.table.stopNames[s]], shown);
    await p.close();
  });

  testWidgets('when there is too much, the app begins anew where the map stands', (tester) async {
    addTearDown(() => AppModel.mostTrips = 200000);
    var again = 0;
    final cell = (await tester.runAsync(() => File('$_source/$_name').readAsBytes()))!;
    final p = await Phone.open(
      tester,
      start,
      // The town has a neighbour here that is just like it.
      cells: (dir, source) {
        final s = store(dir, source), name = sha256.convert(utf8.encode(source)).toString().substring(0, 8);
        final kept = Uint8List(4 + cell.length)..setAll(4, cell);
        ByteData.sublistView(kept).setUint32(0, 128035);
        File('${dir.path}/537-352.$name')
          ..createSync(recursive: true)
          ..writeAsBytesSync(kept);
        return s;
      },
      prepare: (s) => s.trips = const [],
      reopen: () async => again++,
    );
    AppModel.mostTrips = base.tripIds.length + 1000;
    await tester.runAsync(() => p.model.reach([_cell]));
    await p.settle();
    // Where nobody built anything there is no reason to.
    await tester.runAsync(() => p.model.reach([(500, 352)]));
    expect(again, 0);
    await p.section('Маршрут');
    await tester.runAsync(() => p.model.reach([(537, 352)]));
    expect(again, 0, reason: 'something is open');
    await p.section('Карта');
    tester.widget<TransitMap>(find.byType(TransitMap)).controller.move(const LatLng(48.8, 8.9), 12);
    await tester.runAsync(() => p.model.reach([(537, 352)]));
    expect(again, 1);
    expect((Store(p.model.store.file)..load()).camera, (48.8, 8.9, 12));
    await p.close();
  });

  testWidgets('a trip that is made often starts there with everything', (tester) async {
    final p = await Phone.open(
      tester,
      start,
      cells: store,
      prepare: (s) => s.trips = const [SavedTrip(pforzheim, PlaceRef('Pforzheim Wartberg', 48.9085, 8.7068))],
    );
    await wait(tester);
    expect(asked, hasLength(2));
    expect(p.model.isInside(pforzheim, hbf), isTrue);
    await p.close();
  });

  test('kept on the phone, only for its own timetable, and never over the wrong network', () async {
    final dir = Directory.systemTemp.createTempSync('times');
    addTearDown(() => dir.deleteSync(recursive: true));
    final first = store(dir, base.source);
    expect(await first.load(_cell), isNull);
    expect(asked, isEmpty);
    first.allowed = true;
    // A cell without anything in it, and one in a square that nobody built.
    expect(await first.load((537, 352)), isNull);
    expect(await first.load((500, 352)), isNull);
    expect(asked, ['times.json']);
    final got = await first.load(_cell);
    expect((got!.pack.length, got.shapes.length), (128035, 131018));
    expect(first.size, greaterThan(250000));

    asked.clear();
    final again = await store(dir, base.source).load(_cell);
    expect(again!.pack, got.pack);
    // After an update of the region the old cells do not fit.
    expect(await (store(dir, 'later')..allowed = true).load(_cell), isNull);
    expect(asked, everyElement('times.json'));
    first.clear();
    expect(first.size, 0);
  });

  test('a followed journey in the town is there at once after a restart', () async {
    final dir = Directory.systemTemp.createTempSync('times');
    addTearDown(() => dir.deleteSync(recursive: true));
    final cells = store(dir, base.source)..allowed = true, cell = (await cells.load(_cell))!;
    final engine = Engine(Phone.data)..join([cell]);
    final to = PlaceRef.of(engine.index.search('Pforzheim Wartberg').first);
    final way = engine.search(Query(pforzheim, to, start, const Filters())).first;
    final followed = Followed(Journey.fromJson(way.toJson()), pforzheim, to, const Filters());
    expect(followed.journey.rebind(base), isNull);
    expect(AppModel.cellsOf(Phone.info, followed.journey), [_cell]);
    final found = await store(dir, base.source).following(followed, Phone.info, base);
    expect(followed.journey.rebind(Phone.data.join(found).table), isNotNull);
    // One that the region has itself needs nothing.
    final own = engine.search(Query(hbf, pforzheim, start, const Filters())).first;
    expect(await cells.following(Followed(own, hbf, pforzheim, const Filters()), Phone.info, base), isEmpty);
  });

  testWidgets('a damaged cell is thrown away and changes nothing', (tester) async {
    answer = (name, body) => name == _name ? Uint8List(body.length) : body;
    final p = await Phone.open(tester, start, cells: store, prepare: (s) => s.trips = const []);
    await tester.runAsync(() => p.model.reach([_cell]));
    expect(p.model.table, same(base));
    expect(p.model.cells!.size, 0);
    await p.close();
  });
}
