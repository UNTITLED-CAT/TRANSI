import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/clock.dart' show dayOf;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/news.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/logic/words.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

const works = 'Karlsruhe: Bauarbeiten zwischen Weinbrennerplatz und Mathystraße';

void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 23, 18), today = dayOf(evening);
  final table = Phone.data.table, index = PlaceIndex(table);
  List<int> stops(String name) => index.places.firstWhere((p) => p.name == name).stops.toList();

  /// Trips of a line between two stops, as the feed would name them.
  List<String> tripsOf(String line) => [
    for (final (i, id) in table.tripIds.indexed)
      if (table.patternOf(i << 6).line.name == line) id,
  ].take(30).toList();

  Uint8List file(List<Map<String, Object>> news) =>
      Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode({'format': 1, 'made': evening, 'news': news}))));
  final body = file([
    {
      'title': works,
      'text': 'Die Strecke ist gesperrt.',
      'from': '2026-11-23',
      'to': '2027-03-08',
      'trips': tripsOf('5'),
    },
    {'title': 'Haltestelle Mathystraße verlegt', 'text': 'Um 50 Meter.', 'trips': tripsOf('5')},
    {
      'title': 'Nachts kein Halt',
      'text': '',
      'from': '2026-12-26',
      'stops': [table.stopIds[stops('Karlsruhe Hbf').first]],
    },
    {'title': 'Später', 'text': '', 'from': '2027-01-20', 'trips': tripsOf('5')},
    {'title': 'Vorbei', 'text': '', 'to': '2026-12-01', 'trips': tripsOf('5')},
    {
      'title': 'Anderswo',
      'text': '',
      'trips': ['no such trip'],
    },
  ]);

  test('a message is told where its lines stop, and one about a stop only there', () {
    final dir = Directory.systemTemp.createTempSync('news');
    addTearDown(() => dir.deleteSync(recursive: true));
    final news = News.of(dir);
    expect(news.take(body), isTrue);
    List<String> at(String stop) => [for (final n in news.at(table, stops(stop), today, today + 7)) n.title];
    final p = table.patternOf(table.tripByIds[tripsOf('5').first]! << 6);
    final along = {for (final s in p.stops) index.places.firstWhere((x) => x.stops.contains(s)).name};
    expect(along, contains('Karlsruhe Europaplatz'));
    expect(at('Karlsruhe Europaplatz'), [works]);
    expect(at('Karlsruhe Hbf'), ['Nachts kein Halt']);

    List<String> on(int board, int alight, int day) => [for (final n in news.on(table, p, board, alight, day)) n.title];
    expect(on(2, 6, today), [works]);
    expect(on(2, 6, dayOf(localTime(2027, 1, 21))), [works, 'Später']);

    // The next start of the app has them too, and a bad file does not take them away.
    expect(news.take(Uint8List.fromList([1, 2, 3])), isFalse);
    expect(News.of(dir).all, hasLength(6));
  });

  test('stops are found under the names that the operators use', () {
    final n = WorkNotice('Haltestellen Schillerplatz - Aspacher Brücke entfallen', 'Ersatz in der Kaiserstr.');
    expect(n.isOfStops, isTrue);
    expect(n.names('Backnang Schillerplatz'), isTrue);
    expect(n.names('Backnang Kaiserstraße'), isTrue);
    expect(n.names('Backnang Bahnhof'), isFalse);
    expect(WorkNotice('Hauptbahnhof - Vaihingen: Fahrplanänderungen', '').isOfStops, isFalse);
  });

  test('days are told as short as they can be', () {
    int day(int y, int m, int d) => DateTime.utc(y, m, d).millisecondsSinceEpoch ~/ 86400000;
    String tell(int? a, int? b) => noticeDays(WorkNotice('', '', from: a, to: b), evening);
    expect(tell(day(2026, 11, 23), day(2027, 3, 8)), 'с 23.11 по 08.03.2027');
    expect(tell(day(2026, 12, 23), day(2026, 12, 23)), 'сегодня');
    expect(tell(null, day(2026, 12, 31)), 'по 31.12');
    expect(tell(null, null), '');
  });

  testWidgets('a station tells of works in one line, and opens the words of the operator', (tester) async {
    final asked = <String>[];
    final s = await Phone.open(
      tester,
      evening,
      files: (name) {
        asked.add(name);
        return name == News.name ? body : null;
      },
    );
    expect(asked, contains(News.name));
    await s.tap('Найти станцию');
    await tester.enterText(find.byType(TextField), 'европаплац');
    await s.settle();
    await s.tap(find.textContaining('Europaplatz'));
    expect(find.text(works), findsNothing);
    await s.tap('Ремонт или изменение');
    await s.shot('90-news');
    expect(find.text('с 23.11 по 08.03.2027'), findsOneWidget);
    await s.tap(works);
    await s.shot('91-news-open');
    expect(find.text('Die Strecke ist gesperrt.'), findsOneWidget);
    await s.close();
  });

  testWidgets('without the internet nobody asks for them', (tester) async {
    final asked = <String>[];
    final s = await Phone.open(
      tester,
      evening,
      prepare: (store) => store.live = const LiveSettings(onMobile: LiveMode.timetable),
      files: (name) {
        asked.add(name);
        return null;
      },
    );
    expect(asked, isNot(contains(News.name)));
    await s.close();
  });

  testWidgets('a place gets a name of its own and is found by it', (tester) async {
    final s = await Phone.open(
      tester,
      evening,
      here: const PlaceRef('Моё место', 49.0062, 8.4037),
      prepare: (store) => store.stations = const [PlaceRef('Karlsruhe Europaplatz', 49.00991, 8.39431)],
    );
    Future<void> name(String text) async {
      await tester.enterText(find.byType(TextField), text);
      await s.tap('Готово');
    }

    await s.section('Поездки');
    await s.tap(find.byTooltip('Изменить: Europaplatz'));
    await s.tap('Подписать');
    await name('Работа');
    expect(s.model.titleOf(const PlaceRef('Karlsruhe Europaplatz', 49.00991, 8.39431)), 'Работа');

    await s.tap(find.byTooltip('Добавить место'));
    await s.tap('Моё место');
    await name('Дом');
    await s.see(find.text('Дом'));
    await s.shot('92-stars');
    expect(s.model.store.stations.last.isPoint, isTrue);
    final again = Store(s.model.store.file)..load();
    expect([for (final p in again.stations) p.label ?? p.name], ['Работа', 'Дом']);

    // A tap plans the way there, and the search knows both words.
    await s.tap('Дом');
    expect(find.text('Дом'), findsWidgets);
    await s.shot('93-to-star');
    await s.close();
  });
}
