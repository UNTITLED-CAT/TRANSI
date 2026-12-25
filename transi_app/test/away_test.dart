import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/book_file.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/follower.dart';
import 'package:transi/logic/online.dart';
import 'package:transi/logic/service.dart';
import 'package:transi/logic/words.dart';
import 'package:transi/ui/panels/home_panel.dart';
import 'package:transi/ui/panels/far_run_panel.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

const spandau = PlaceRef('S Spandau Bhf (Berlin)', 52.5349, 13.1976);
const gruenau = PlaceRef('S Grünau (Berlin)', 52.4125, 13.574);

/// Berlin as the internet knows it: the RE2 to Ostkreuz, there with two minutes to spare into the
/// S8, and five ways on from there.
class Berlin {
  final _all = jsonDecode(File('../transit_core/test/berlin.json').readAsStringSync()) as Map<String, dynamic>;
  final asked = <String>[];
  bool silent = false;

  /// Minutes late by the beginning of the name of a line.
  Map<String, int> late = {};

  int count(String what) => asked.where((p) => p.contains(what)).length;

  Map<String, dynamic>? call(String path) {
    asked.add(path);
    if (silent) return null;
    final q = Uri.parse(path).queryParameters;
    if (path.contains('/trip?')) return _moved((_all['trips'] as Map<String, dynamic>)[q['tripId']]);
    if (!path.contains('/plan')) return null;
    return _moved(_all[q['fromPlace']!.startsWith('52.534') ? 'plan' : 'onward']);
  }

  /// A copy with the delays.
  Map<String, dynamic>? _moved(Object? answer) {
    if (answer == null) return null;
    final out = jsonDecode(jsonEncode(answer)) as Map<String, dynamic>;
    final legs = [
      ...?(out['legs'] as List<dynamic>?),
      for (final i in out['itineraries'] as List<dynamic>? ?? const [])
        ...(i as Map<String, dynamic>)['legs'] as List<dynamic>,
    ];
    for (final l in legs.cast<Map<String, dynamic>>()) {
      final m = late.entries.where((e) => '${l['displayName']}'.startsWith(e.key)).firstOrNull?.value;
      if (m == null) continue;
      l['realTime'] = true;
      for (final c in [l['from'], ...(l['intermediateStops'] as List<dynamic>? ?? const []), l['to']]) {
        for (final (real, planned) in [('arrival', 'scheduledArrival'), ('departure', 'scheduledDeparture')]) {
          final t = timeOf((c as Map<String, dynamic>)[planned]);
          if (t != null) c[real] = isoTime(t + m * 60);
        }
      }
    }
    return out;
  }
}

/// A service that has found more than the app.
class _Service extends FollowService {
  _Service(this.known, this.write);

  final Follower known;
  final void Function() write;
  bool isAsleep = true;

  @override
  Future<bool> get running async => true;

  @override
  Future<bool> start({bool ask = true}) async => true;

  @override
  Future<void> reload() async {}

  @override
  Future<void> ask() async {
    if (isAsleep) return;
    write();
    onUpdate(known.pack());
  }
}

void main() {
  setUpAll(loadFonts);
  int at(int hour, int minute) => localTime(2026, 12, 28, hour, minute);
  Finder text(String t) => find.textContaining(t, findRichText: true);
  void saved(Store s) => s.trips = [const SavedTrip(spandau, gruenau)];

  Future<Phone> atWay(WidgetTester tester, Berlin net) async {
    final p = await Phone.open(tester, at(10, 0), online: net.call, prepare: saved);
    await p.section('Маршрут');
    await p.tap(find.textContaining('Grünau'));
    await p.shot('a0-ways');
    await p.tap(find.byType(WayCard));
    return p;
  }

  testWidgets('a journey in another city is looked at like one at home', (tester) async {
    final net = Berlin(), p = await atWay(tester, net);
    expect(find.byType(JourneyPanel), findsOneWidget);
    expect(text('Впритык: запас 2 мин'), findsOneWidget);
    expect(text('поезд 18515'), findsOneWidget);
    await p.shot('a1-look');
    await p.see(text('Не успеете'));
    // The whole ride is on the map, along its rails.
    final show = tester.widget<TransitMap>(find.byType(TransitMap)).show;
    expect(show.ways(p.model).first.$2.length, greaterThan(show.journey!.rides.first.calls.length));
    await p.tap(find.byIcon(Icons.chevron_right));
    expect(find.byType(FarRunPanel), findsOneWidget);
    await p.close();
  });

  testWidgets('it is followed, and the way out is at hand without internet', (tester) async {
    final net = Berlin(), p = await atWay(tester, net);
    await p.tap('Следить за поездкой');
    final f = p.model.follower!, file = BookFile.of(p.model.store);
    expect([p.model.store.followed!.isFar, f.book!.trips.length], [true, greaterThan(6)]);
    expect(file.read()!.version, f.book!.version);
    expect(net.count('/plan'), inInclusiveRange(2, 4));

    // Half an hour later, in the RE2, which has ten minutes of delay. Then the internet is gone.
    net.late = {'RE2': 10};
    clock.now = () => at(10, 25);
    clock.exactNow = () => at(10, 25).toDouble();
    await p.model.follower!.refresh(clock.now());
    net.silent = true;
    await tester.pump(const Duration(seconds: 20));
    await p.settle();
    final s = p.model.status!;
    expect([s.stage, s.risk], [Stage.aboard, Risk.broken]);
    expect(s.options, isNotEmpty);
    final (title, _) = statusLine(p.model.follower!, s, clock.now());
    expect(title, isNotEmpty);
    await p.shot('a2-broken');
    expect(text('Что можно сделать'), findsOneWidget);
    await p.tap('Ехать так');
    expect(p.model.status!.broken, isFalse);
    expect(p.model.store.followed!.isFar, isTrue);
    await p.shot('a3-new-way');

    // The train itself is on the map, under a number that no other has.
    await p.section('Поездки');
    await p.tap(find.byType(FollowedCard));
    expect([for (final v in p.scene.shown) v.line.name], ['RE2']);

    await p.tap('Закончить слежение');
    expect([p.model.follower, file.file.existsSync()], [null, false]);
    await p.close();
  });

  testWidgets('after a restart without internet it goes on, and more comes from the service', (tester) async {
    final net = Berlin(), found = readPlan(net.call('/plan?fromPlace=52.534')!, 'a', 'b').single;
    final book = TripBook(found.way.departure)..addWay(found), way = book.bind(found)!;
    final followed = Followed(Journey.fromJson(way.toJson()), spandau, gruenau, const Filters(), isFar: true);
    final known = Follower.far(
      TripBook.fromJson(jsonDecode(book.encode()) as Map<String, dynamic>),
      Online(get: (p) async => net.call(p)),
      followed,
    );
    await known.refresh(at(10, 0));
    late Store store;
    final service = _Service(known, () => BookFile.of(store).write(known.book!, anew: true));
    final p = await Phone.open(
      tester,
      at(10, 0),
      prepare: (s) {
        store = s..followed = followed;
        BookFile.of(s).write(book, anew: true);
      },
      service: service,
    );
    expect(p.model.follower!.book!.trips, hasLength(2));
    expect(p.model.status!.changes.single.backup, isNull);
    service.isAsleep = false;
    await service.ask();
    await p.settle();
    expect(p.model.follower!.book!.version, known.book!.version);
    expect(p.model.status!.changes.single.backup, isNotNull);
    expect(p.model.follower!.fetched, known.fetched);
    await p.close();
  });

  test('without the book there is nothing to follow, and nothing breaks', () {
    final dir = Directory.systemTemp.createTempSync('book');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = BookFile(File('${dir.path}/journey.json'));
    expect(file.read(), isNull);
    file.file.writeAsStringSync('{"firstDay"');
    expect(file.read(), isNull);
    file.drop();
    expect(file.file.existsSync(), isFalse);
  });

  test('how often the internet is asked', () async {
    final net = Berlin(), found = readPlan(net.call('/plan?fromPlace=52.534')!, 'a', 'b').single;
    final book = TripBook(found.way.departure)..addWay(found);
    final f = Follower.far(
      book,
      Online(get: (p) async => net.call(p)),
      Followed(book.bind(found)!, spandau, gruenau, const Filters(), isFar: true),
    );
    // Five hours before: the ways on once, and no delays yet.
    net.asked.clear();
    for (var t = at(5, 0); t < at(6, 0); t += 180) {
      await f.refresh(t);
    }
    expect(net.count('/plan'), 2);
    expect(net.count('/trip'), 2);
    // The hour of the journey itself.
    net.asked.clear();
    var t = at(10, 0);
    while (t < at(11, 0)) {
      await f.refresh(t);
      t += f.pause(f.check(t)!, t);
    }
    expect(net.count('/plan'), lessThan(16));
    expect(net.count('/trip'), lessThan(170));
  });
}
