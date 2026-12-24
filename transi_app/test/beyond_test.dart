import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/data_page.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/panels/home_panel.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/parts.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';
import 'packs_test.dart' show Source;

const freiburg = PlaceRef('Freiburg Hauptbahnhof', 47.9977, 7.8412);

/// Without a train to Karlsruhe.
const kiel = PlaceRef('Kiel, Rathaus', 54.3233, 10.1322);
const hbf = PlaceRef('Karlsruhe Hbf', 48.99328, 8.40113);

void main() {
  setUpAll(loadFonts);
  final answers = jsonDecode(File('../transit_core/test/beyond.json').readAsStringSync()) as Map<String, dynamic>;
  final asked = <String>[];
  Map<String, dynamic>? online(String path) {
    asked.add(path);
    if (path.contains('/geocode')) return {'list': answers['places']};
    if (path.contains('/plan')) return answers['plan'] as Map<String, dynamic>;
    if (path.contains('/stoptimes')) return answers['departures'] as Map<String, dynamic>;
    return null;
  }

  setUp(asked.clear);

  testWidgets('a way to another city: found online, looked at, saved', (tester) async {
    final s = await Phone.open(tester, localTime(2026, 12, 28, 13, 50), online: online, here: hbf);
    await s.section('Маршрут');
    await s.tap('Куда?');
    await tester.enterText(find.byType(TextField), 'freiburg hbf');
    await s.settle();
    await s.tap('Искать по всей Германии');
    expect(find.text('Hauptbahnhof Süd, München'), findsOneWidget);
    await s.shot('50-picker');
    // The keyboard takes the best one, and the phone knows that itself.
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await s.settle();
    await s.shot('51-far-ways');
    // RE2 and RB26 with a change came from the internet, RE7 stands in the timetable too.
    expect(find.textContaining('ещё и через интернет'), findsOneWidget);
    // The way with a change is made of both lines, with the sign of the change in between.
    final changing = find.byWidgetPredicate(
      (w) => w is Semantics && RegExp('RE2, .*пересадка.*, RB26').hasMatch(w.properties.label ?? ''),
    );
    expect(changing, findsOneWidget);
    expect(find.text('RE7'), findsAtLeastNWidgets(1));
    // The usual filter counts there too.
    expect(asked.last, allOf(contains('transitModes='), isNot(contains('HIGHSPEED'))));
    await s.tap(changing);
    expect(
      find.descendant(of: find.byType(JourneyPanel), matching: find.textContaining('путь')),
      findsAtLeastNWidgets(3),
    );
    expect(find.textContaining('Запас'), findsOneWidget);
    await s.shot('52-far-way');
    await s.swipeBack();
    // What the phone knows itself can be followed.
    await s.tap(find.text('RE7'));
    expect(find.text('Следить за поездкой'), findsOneWidget);
    await s.close();
  });

  testWidgets('a station of another city: departures from the internet', (tester) async {
    final s = await Phone.open(
      tester,
      localTime(2026, 12, 28, 18),
      online: online,
      prepare: (s) => s
        ..recent = const [freiburg]
        ..trips = const [SavedTrip(kiel, hbf)],
    );
    await s.tap('Найти станцию');
    await s.tap('Freiburg Hauptbahnhof');
    final panel = find.byType(StationPanel);
    expect(find.descendant(of: panel, matching: find.widgetWithText(LineChip, 'RB26')), findsAtLeastNWidgets(1));
    await s.shot('53-far-station');
    await s.section('Поездки');
    expect(find.descendant(of: find.byType(HomePanel), matching: find.text(farTrip)), findsOneWidget);
    expect(find.textContaining('рейсов нет'), findsNothing);
    await s.close();
  });

  testWidgets('a trip of which the region knows only some trains is looked for online', (tester) async {
    // Trains from Karlsruhe call at both, and those are not allowed.
    const basel = PlaceRef('Basel Bad Bf', 47.5674, 7.6070);
    final s = await Phone.open(
      tester,
      localTime(2026, 12, 28, 18),
      prepare: (s) => s
        ..filters = const Filters(without: {Mode.regional, Mode.longDistance})
        ..trips = const [SavedTrip(freiburg, basel)],
    );
    expect(s.model.covers(freiburg, basel), isTrue);
    expect(find.text('через интернет'), findsOneWidget);
    await s.section('Поездки');
    expect(find.text(farTrip), findsOneWidget);
    expect(find.textContaining('рейсов нет'), findsNothing);
    await s.close();
  });

  testWidgets('without an answer it is said why', (tester) async {
    final s = await Phone.open(tester, localTime(2026, 12, 28, 18), prepare: (s) => s.recent = const [hbf, kiel]);
    await s.section('Маршрут');
    await s.tap(find.text('Kiel, Rathaus'));
    await s.tap('Моё место');
    await s.tap('Karlsruhe Hbf');
    expect(find.textContaining('а он не ответил'), findsOneWidget);
    s.model.setLive(const LiveSettings(onMobile: LiveMode.timetable));
    await s.settle();
    expect(find.text('Сменить режим'), findsOneWidget);
    await s.close();
  });

  testWidgets('regions: what is there, what can be downloaded, and a new timetable', (tester) async {
    final source = Source()
      ..add('karlsruhe', 'Karlsruhe', '2027-02-14')
      ..add('stuttgart', 'Stuttgart', '2027-01-18');
    final s = await Phone.open(tester, localTime(2027, 1, 17, 18), files: source.call);
    expect(find.text('Расписание до пн, 18.01'), findsOneWidget);
    await s.shot('54-ending');
    await s.tap('Расписание до пн, 18.01');
    expect(find.byType(DataPage), findsOneWidget);
    await s.shot('55-regions');
    // Reading the files takes real time.
    Future<void> load(String button) async {
      await tester.runAsync(() async {
        await tester.tap(find.text(button));
        for (var i = 0; i < 200 && (i < 2 || s.model.downloading != null); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await s.settle();
    }

    await load('Загрузить');
    expect(find.text('Открыть'), findsOneWidget);
    await load('Обновить до вс, 14.02');
    expect(find.text('Включить сейчас'), findsOneWidget);
    await s.shot('56-regions-loaded');
    await s.tap('Открыть');
    expect(s.model.store.region, 'stuttgart');
    await s.close();
  });

  testWidgets('the letters of the express mode can be chosen', (tester) async {
    final s = await Phone.open(tester, localTime(2026, 12, 28, 18));
    await s.tap('Экспресс');
    await s.tap(find.byIcon(Icons.layers_outlined));
    await s.shot('57-letters');
    await s.tap('N S W O');
    expect(s.model.store.express.letters, CompassLetters.german);
    await s.close();
  });
}
