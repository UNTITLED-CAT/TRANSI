import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transi/logic/book_file.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/keeper.dart';
import 'package:transi/logic/online.dart';
import 'package:transi/logic/plans.dart';
import 'package:transit_core/transit_core.dart';
import 'package:watch/watch.dart';

import 'fake_transitous.dart';
import 'phone.dart';

/// The notifications and the alarm of a phone, without a phone.
class _Watch extends Watch {
  final standing = <int, Note>{}, rung = <Note>[];
  int? alarm;
  bool isHeld = false;

  @override
  Future<void> hold(bool on) async => isHeld = on;
  @override
  Future<bool> wakeAt(int? time) async {
    alarm = time;
    return true;
  }

  @override
  Future<void> show(Note n) async {
    standing[n.id] = n;
    if (n.rings) rung.add(n);
  }

  @override
  Future<void> cancel(int id) async => standing.remove(id);

  Note get line => standing[Keeper.line]!;
}

void main() {
  final table = Phone.data.table, engine = Engine(Phone.data), usual = usualTrips[1];
  // Monday, 28 December, and at home on the evening before.
  final sunday = localTime(2026, 12, 27, 21), eight = localTime(2026, 12, 28, 8), monday = clock.dayOf(eight);
  final plan = Plan(1, usual.from, usual.to, 8 * 60, const {1, 2, 3, 4, 5}, arrive: true);
  final way = plan.choose(monday, engine.search(plan.query(monday, const Filters(deutschlandticket: true))))!;

  late int time;
  late _Watch watch;
  late Store store;
  late Map<Run, int> late_;
  late Set<Run> off;
  var stops = 0;

  setUp(() {
    clock.now = () => time;
    time = sunday;
    watch = _Watch();
    stops = 0;
    (late_, off) = ({}, {});
    final dir = Directory.systemTemp.createTempSync('keeper');
    addTearDown(() => dir.deleteSync(recursive: true));
    store = Store(File('${dir.path}/state.json'))..filters = const Filters(deutschlandticket: true);
  });

  /// The service as Android starts it: anew each time, with what lies on the phone.
  Future<Keeper> start({Map<String, dynamic>? Function(String path)? online}) async {
    store.save();
    final k = Keeper(
      store,
      Phone.info,
      Phone.data,
      null,
      Online(
        get: (p) async => (online ?? FakeTransitous(table, late: late_, off: off).call)(p),
      ),
      watch: watch,
      allowed: () async => true,
      tell: (_) {},
      stop: () async => stops++,
    );
    await k.load(read: false);
    await k.look();
    return k;
  }

  Future<void> run(Keeper k, int until) async {
    for (final end = until; time < end && stops == 0; time += 15) {
      await k.look();
    }
  }

  test('a plan finds its next day and the way that fits', () {
    expect(plan.next(sunday), monday);
    expect(plan.next(eight + 60), monday + 1);
    expect(plan.copyWith(done: monday).next(sunday), monday + 1);
    expect(plan.copyWith(isOn: false).next(sunday), isNull);
    expect(plan.next(localTime(2026, 12, 25, 12)), monday, reason: 'Friday at noon');
    expect(plan.timeOn(clock.dayOf(localTime(2026, 7, 1, 12))), localTime(2026, 7, 1, 8));
    expect(way.arrival, inInclusiveRange(eight - 900, eight));
    final first = plan.copyWith(arrive: false);
    final leaves = first.choose(monday, engine.search(first.query(monday, const Filters())))!;
    expect(leaves.departure, greaterThanOrEqualTo(eight - 60));
    expect(Plan.fromJson(first.copyWith(takes: 900, full: true).toJson()).toJson(), {
      ...first.toJson(),
      'takes': 900,
      'full': true,
    });
  });

  test('the phone sleeps until an hour before, then follows, and stays silent when all is well', () async {
    store.plans = [plan];
    await start();
    expect((stops, watch.alarm, store.followed), (1, way.departure - 3600, null));

    time = watch.alarm!;
    stops = 0;
    for (final r in way.rides) {
      late_[r.run] = 0;
    }
    final k = await start();
    expect(store.followed!.journey.departure, way.departure);
    expect((store.followed!.by, store.followed!.isQuiet, store.plans.single.done), (eight, true, monday));
    expect(watch.line.buttons, [('stop', 'Сегодня не еду')]);
    expect(watch.line.title, contains('${way.rides.first.line} в ${_clock(way.rides.first.from.departure)}'));
    expect(watch.line.until, inInclusiveRange(way.departure, way.rides.first.from.departure));
    // The bar has the whole way, and all of it still lies ahead.
    expect(watch.line.parts.fold(0, (a, p) => a + p.$1), closeTo(way.arrival - way.departure, 60));
    expect(watch.line.at, 0);
    expect(watch.isHeld, isTrue);

    await run(k, way.arrival - 60);
    expect(watch.line.at, greaterThan(0));
    expect(watch.line.buttons, [('stop', 'Закончить')]);
    await run(k, way.arrival + 1800);
    expect(watch.rung, isEmpty);
    expect((stops, Store(store.file).followed), (1, null));
    // The next one is on Tuesday.
    expect(watch.alarm, way.departure - 3600 + 86400);
  });

  test('one that is told in full reminds of setting out and getting off', () async {
    store.plans = [plan.copyWith(full: true)];
    time = way.departure - 3600;
    final k = await start();
    await run(k, way.arrival + 1800);
    expect([for (final n in watch.rung) n.title.split(' ').first], ['Выходите', 'Скоро']);
  });

  test('a service that starts anew does not say it all again', () async {
    store.plans = [plan.copyWith(full: true)];
    time = way.departure - 3600;
    late_[way.rides.last.run] = 900;
    var k = await start();
    for (; time < way.arrival + 1800 && stops == 0; time += 60) {
      // Android ends it without a word.
      k = await start();
      await k.look();
    }
    expect([for (final n in watch.rung) n.title.split(' ').first], ['К', 'Выходите', 'Скоро']);
    // Of the next journey nothing was told yet.
    expect(File('${store.file.parent.path}/told.json').existsSync(), isFalse);
  });

  test('a cancelled ride rings, and its button takes the other way', () async {
    store.plans = [plan];
    time = way.departure - 3600;
    off.add(way.rides.first.run);
    late_[way.rides.first.run] = 0;
    final k = await start();
    final note = watch.rung.single;
    final (id, name) = note.buttons.single;
    expect(
      (note.title, name),
      ('${way.rides.first.line} в ${_clock(way.departure + way.walkTo(0))} отменён', 'Ехать запасным путём'),
    );
    expect(watch.line.buttons.first, (id, name));

    await k.press(id);
    final next = Store(store.file)..load();
    expect(next.followed!.journey.rides.first.run, isNot(way.rides.first.run));
    expect(next.followed!.plan, plan.id);
    // What was told is settled.
    expect(watch.standing.keys, [Keeper.line]);
    expect(watch.line.buttons.single.$1, 'stop');
  });

  test('a delay that makes the traveller late for the time that was set rings', () async {
    store.plans = [plan];
    time = way.departure - 3600;
    late_[way.rides.last.run] = 900;
    final k = await start();
    expect(watch.rung.single.title, startsWith('К 08:00 не успеть'));
    expect(watch.rung.single.text, startsWith('Успеть можно так'));
    time += 300;
    await k.look();
    expect(watch.rung, hasLength(1));
  });

  test('a day off: the button ends it, and the next day comes', () async {
    store.plans = [plan];
    time = way.departure - 3600;
    final k = await start();
    await k.press('stop');
    expect((stops, watch.alarm), (1, way.departure - 3600 + 86400));
    expect((Store(store.file)..load()).followed, isNull);
  });

  test('a trip of today goes before a journey of tomorrow, which waits', () async {
    final far = usualTrips.first;
    final tomorrow = engine.search(Query(far.from, far.to, eight + 86400, const Filters())).first;
    store
      ..followed = Followed(tomorrow, far.from, far.to, const Filters())
      ..plans = [plan];
    var k = await start();
    // It is followed already, so the service stays, but the phone may sleep.
    expect((stops, watch.isHeld), (0, false));
    expect(watch.alarm, lessThanOrEqualTo(way.departure - 3600));
    time = way.departure - 3600;
    await k.look();
    expect(store.followed!.plan, 1);
    expect(store.later.single.journey.departure, tomorrow.departure);

    await run(k, way.arrival + 1800);
    expect((stops, store.followed), (1, null));
    expect(watch.alarm, way.departure - 3600 + 86400);
    // On Tuesday both start about the same time: the first one wins, the other is not lost before.
    time = tomorrow.departure - 3600;
    stops = 0;
    store.plans = const [];
    k = await start();
    expect(store.followed!.journey.departure, tomorrow.departure);
    expect(store.later, isEmpty);
  });

  test('nothing is lost while the internet does not answer', () async {
    // Between two other cities, where the phone has no timetable.
    const a = PlaceRef('Leipzig Hbf', 51.3455, 12.3821), b = PlaceRef('Halle Hbf', 51.4776, 11.9872);
    store.plans = [
      Plan(2, a, b, 8 * 60, const {1}),
    ];
    time = eight - 3600;
    final k = await start(online: (_) => null);
    expect((stops, store.followed, store.plans.single.done), (0, null, 0));
    await run(k, eight + 500);
    expect(stops, 0);
    await run(k, eight + 1500);
    // Too late now: next week again.
    expect(stops, 1);
    expect(watch.alarm, eight + 7 * 86400 - 3600);
  });

  test('a book waits beside the one that is open', () {
    final books = BookFile.of(store), f = Followed(way, usual.from, usual.to, const Filters(), isFar: true);
    books.write(TripBook(way.departure), anew: true);
    books.moveTo(books.later(f));
    expect(books.read(), isNull);
    books.later(f).moveTo(books);
    expect(books.read(), isNotNull);
  });
}

String _clock(int t) {
  final d = DateTime.fromMillisecondsSinceEpoch((t + localOffset(t)) * 1000, isUtc: true);
  return '${'${d.hour}'.padLeft(2, '0')}:${'${d.minute}'.padLeft(2, '0')}';
}
