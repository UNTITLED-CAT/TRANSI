import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

import 'mini.dart';

void main() {
  // Plan: line 1 from A at 08:00, change at B (arrive 08:10, leave 08:16), line X to D at 08:26.
  final t =
      (Mini({'A': (49, 8.40), 'B': (49, 8.45), 'C': (49, 8.50), 'D': (49, 8.55)})
            ..trip('one', '1', {'A': '08:00', 'B': '08:10', 'C': '08:20', 'D': '08:42'})
            ..trip('two', '1', {'A': '08:20', 'B': '08:30', 'C': '08:40', 'D': '09:02'})
            ..trip('x1', 'X', {'B': '08:16', 'D': '08:26'})
            ..trip('x2', 'X', {'B': '08:36', 'D': '08:46'})
            ..trip('y', 'Y', {'C': '08:23', 'D': '08:30'}))
          .build();
  final a = place(t, 'A'), d = place(t, 'D');
  final plan = Router(
    Network.build(t, at('07:50'), at('12:00')),
  ).search(a, d, at('08:00'), at('08:00')).firstWhere((j) => j.transfers == 1);

  Tracker tracker([TrackOptions o = const TrackOptions()]) => Tracker(t, a, d, o);
  LiveState live(String time, [Map<String, int?> late = const {}]) =>
      delays(t, at(time), {'one': 0, 'two': 0, 'x1': 0, 'x2': 0, 'y': 0, ...late});
  String show(Journey? j) =>
      j == null ? '-' : '${j.rides.map((r) => '${r.line}>${r.to.name}').join(' ')} ${clock(j.arrival)}';
  TrackStatus status(String time, Map<String, int?> late, {int? aboard, int? missed}) =>
      tracker().check(plan, at(time), live(time, late), aboard: aboard, missed: missed);

  test('the plan under test', () => expect(show(plan), '1>B X>D 08:26'));

  test('all on time: no worry, and a backup is ready for the change', () {
    final s = status('07:55', {});
    expect([s.stage, s.risk, clock(s.arrival)], [Stage.before, Risk.safe, '08:26']);
    expect(
      [s.changes.single.spare, show(s.changes.single.backup), s.options, s.faster],
      [300, 'X>D 08:46', isEmpty, null],
    );
  });

  test('a delay eats the spare time', () {
    expect(status('08:05', {'one': 2}).risk, Risk.safe);
    expect(status('08:05', {'one': 3}).risk, Risk.tight, reason: 'less than three minutes are left');
    expect(status('08:05', {'one': 6}).risk, Risk.broken);
    expect(status('08:05', {'one': 6, 'x1': 5}).risk, Risk.safe, reason: 'the next one is late too');
  });

  test('a lost change while on board: get off later or stay on', () {
    final s = status('08:07', {'one': 6});
    expect(s.stage, Stage.aboard);
    expect(s.options.map(show), ['1>B X>D 08:46', '1>D 08:48']);
    final t2 = status('08:07', {'one': 6, 'y': 5});
    expect(show(t2.options.first), '1>C Y>D 08:35', reason: 'one stop further there is a late Y');
  });

  test('any offered way can be followed in place of the plan', () {
    for (final way in status('08:07', {'one': 6, 'y': 5}).options) {
      final s = tracker().check(way, at('08:07'), live('08:07', {'one': 6, 'y': 5}));
      expect([s.stage, s.arrival, s.broken], [Stage.aboard, way.arrival, false], reason: show(way));
    }
  });

  test('a cancelled trip', () {
    final before = status('07:55', {'one': null});
    expect([before.stage, before.risk, show(before.options.first)], [Stage.before, Risk.broken, '1>B X>D 08:46']);
    final at2 = status('08:12', {'x1': null});
    expect([at2.stage, at2.current, at2.risk, show(at2.options.first)], [Stage.changing, 1, Risk.broken, 'X>D 08:46']);
  });

  test('a missed change stays missed until the traveller says otherwise', () {
    // One arrives at 08:17, after X left at 08:16, and disappears from the source later.
    final tr = tracker();
    expect(tr.check(plan, at('08:14'), live('08:14', {'one': 7})).broken, isTrue);
    final gone = LiveState(at('08:20'), {...live('08:20').runs}..remove(plan.rides.first.run));
    final s = tr.check(plan, at('08:20'), gone);
    expect([s.stage, s.current, s.broken, show(s.options.first)], [Stage.changing, 1, true, 'X>D 08:46']);
    final on = tr.check(plan, at('08:20'), gone, aboard: 1);
    expect([on.stage, on.risk, clock(on.arrival)], [Stage.aboard, Risk.safe, '08:26']);
  });

  test('the traveller can say that a trip was missed', () {
    final s = status('08:18', {}, missed: 1);
    expect([s.stage, s.broken, show(s.options.first)], [Stage.changing, true, 'X>D 08:46']);
    final first = status('08:03', {}, missed: 0);
    expect([first.stage, first.broken, show(first.options.first)], [Stage.before, true, '1>B X>D 08:46']);
  });

  test('a faster way is offered', () {
    // X is very late, so changing one stop later wins.
    final s = status('08:05', {'x1': 12});
    expect([s.risk, clock(s.arrival), show(s.faster)], [Risk.safe, '08:38', '1>C Y>D 08:30']);
  });

  test('filters hold for the other ways too', () {
    final s = tracker(
      const TrackOptions(search: SearchOptions(avoidLines: {'Y'})),
    ).check(plan, at('08:07'), live('08:07', {'one': 6, 'y': 5}));
    expect(s.options.map(show), ['1>B X>D 08:46', '1>D 08:48']);
  });

  test('old live data is not taken for live', () {
    final s = tracker().check(plan, at('08:11'), live('08:05', {'one': 3}));
    expect([s.hasLiveData, s.rides.first.live, s.rides.first.arrivalDelay], [false, false, 0]);
    final tr = tracker()..check(plan, at('08:05'), live('08:05', {'one': 3}));
    expect(
      tr.check(plan, at('08:11'), live('08:05', {'one': 3})).rides.first.arrivalDelay,
      180,
      reason: 'the last known delay is the better guess',
    );
  });

  test('the end', () {
    final s = status('08:26', {});
    expect([s.stage, s.risk], [Stage.finished, Risk.safe]);
  });

  group('notices', () {
    List<String> run(List<(String, Map<String, int?>)> steps) {
      final tr = tracker(), policy = NoticePolicy();
      return [
        for (final (time, late) in steps)
          for (final n in policy.decide(tr.check(plan, at(time), live(time, late))))
            '$time ${n.kind.name} ${n.ways.map(show).join(' | ')}'.trim(),
      ];
    }

    test('a quiet trip is quiet', () {
      expect(
        run([
          ('07:55', {}),
          ('08:01', {'one': 1}),
          ('08:08', {'one': 2}),
          ('08:17', {}),
          ('08:26', {}),
        ]),
        isEmpty,
      );
    });
    test('once per event, also when the delay swings', () {
      expect(
        run([
          ('08:01', {'one': 4}),
          ('08:02', {'one': 3}),
          ('08:03', {'one': 4}),
          ('08:04', {'one': 3}),
          ('08:07', {'one': 6}),
          ('08:08', {'one': 5}),
          ('08:09', {'one': 6}),
          ('08:10', {'one': 1}),
        ]),
        ['08:01 tight X>D 08:46', '08:07 broken 1>B X>D 08:46 | 1>D 08:48', '08:10 recovered'],
      );
    });
    test('a tight change that worked out needs no message', () {
      expect(
        run([
          ('08:01', {'one': 4}),
          ('08:17', {'one': 4}),
          ('08:20', {'one': 4}),
        ]),
        ['08:01 tight X>D 08:46'],
      );
    });
    test('live data stops and comes back', () {
      final tr = tracker(), policy = NoticePolicy();
      final out = <NoticeKind>[];
      for (final (now, data) in [('08:01', '08:01'), ('08:04', '08:01'), ('08:08', '08:01'), ('08:09', '08:09')]) {
        out.addAll(policy.decide(tr.check(plan, at(now), live(data))).map((n) => n.kind));
      }
      expect(out, [NoticeKind.timetableOnly, NoticeKind.liveAgain]);
    });
  });

  test('real trips: backups avoid the lost trip, and offered ways hold when followed', () {
    final t = karlsruhe(), ix = PlaceIndex(t), now = localTime(2026, 12, 28, 17, 30);
    Endpoint find(String q) => ix.search(q, lat: 49.0094, lon: 8.4044).first.endpoint(t);
    var changes = 0, followed = 0;
    for (final (from, to) in const [
      ('ebertstr', 'stuttgart'),
      ('mühlburger tor', 'durlach'),
      ('ettlingen', 'stuttgart'),
      ('knielingen', 'durlach turmberg'),
    ]) {
      final a = find(from), b = find(to);
      final net = Network.build(t, now, now + 6 * 3600);
      for (final way in Router(net).search(a, b, now, now + 3600)) {
        final calm = Tracker(t, a, b).check(way, now, LiveState(now, const {}));
        expect(calm.broken, isFalse);
        for (final c in calm.changes) {
          changes++;
          final lost = way.rides[c.index + 1].run;
          expect(c.backup?.rides.map((r) => r.run) ?? const <Run>[], isNot(contains(lost)));
        }
        // The first trip is half an hour late from now on: every way out must work by itself.
        final first = way.rides.first, n = first.calls.length, on = first.from.departure + 30;
        final late = Int32List(n)..fillRange(first.board + 1, n, 1800);
        final live = LiveState(on, {first.run: RunLive(late, Int32List.fromList(late), Uint8List(n))});
        final s = Tracker(t, a, b).check(way, on, live);
        expect(s.stage, Stage.aboard);
        for (final o in s.options) {
          followed++;
          final again = Tracker(t, a, b).check(o, on, live);
          expect([again.broken, again.arrival], [false, o.arrival], reason: '$from - $to ${clock(way.departure)}');
        }
      }
    }
    expect([changes > 5, followed > 5], [true, true]);
  });

  test('a saved journey survives a new timetable with other trip numbers', () {
    final saved = jsonEncode(plan.toJson());
    final next =
        (Mini({'A': (49, 8.40), 'B': (49.0001, 8.45), 'N': (49, 8.47), 'D': (49, 8.55)})
              ..trip('other', '1', {'A': '07:00', 'B': '07:10', 'D': '07:42'})
              ..trip('neu1', '1', {'A': '08:00', 'B': '08:10', 'N': '08:15', 'D': '08:42'})
              ..trip('neu2', 'X', {'B': '08:16', 'D': '08:26'}))
            .build();
    final back = Journey.fromJson(jsonDecode(saved) as Map<String, dynamic>).rebind(next)!;
    expect(back.rides.map((r) => r.tripId), ['neu1', 'neu2']);
    expect(show(back), show(plan));
    final without = (Mini({'A': (49, 8.40), 'B': (49, 8.45)})..trip('neu1', '1', {'A': '08:00', 'B': '08:10'})).build();
    expect(Journey.fromJson(jsonDecode(saved) as Map<String, dynamic>).rebind(without), isNull);
  });

  group('reminders', () {
    List<String> run(Map<String, Map<int, (String, String?)>> tracks, List<String> times) {
      final tr = tracker(), policy = NoticePolicy(), out = <String>[];
      final trips = {for (final r in plan.rides) r.run: OnlineTrip('', '', null, tracks[r.line] ?? const {})};
      for (final time in times) {
        for (final n in policy.decide(tr.check(plan, at(time), live(time)), now: at(time), trips: trips)) {
          out.add('$time ${n.kind.name} ${n.ride?.ride.line} ${n.platform}');
        }
      }
      return out;
    }

    test('set out and get off are said once each', () {
      final times = [
        for (var m = 0; m < 36; m++) '0${7 + (50 + m) ~/ 60}:${((50 + m) % 60).toString().padLeft(2, '0')}',
      ];
      expect(run({}, times), ['07:55 leave 1 null', '08:08 getOff 1 null', '08:24 getOff X null']);
    });

    test('a platform change is said once, and again when it changes once more', () {
      final tracks = <String, Map<int, (String, String?)>>{
        'X': {0: ('7', '3')},
        '1': {0: ('1', '1')},
      };
      expect(run(tracks, ['07:40', '07:41']), ['07:40 track X 7']);
      // An hour and more ahead it is too early.
      expect(run(tracks, ['06:50']), isEmpty);
      final tr = tracker(), policy = NoticePolicy();
      List<String?> told(String track) => [
        for (final n in policy.decide(
          tr.check(plan, at('07:40'), live('07:40')),
          now: at('07:40'),
          trips: {
            plan.rides[1].run: OnlineTrip('', '', null, {0: (track, '3')}),
          },
        ))
          n.platform,
      ];
      expect(
        [told('3'), told('7'), told('7'), told('8'), told('3')],
        [
          isEmpty,
          ['7'],
          isEmpty,
          ['8'],
          ['3'],
        ],
      );
    });
  });
}
