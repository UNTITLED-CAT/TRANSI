import 'dart:convert';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

import 'mini.dart';

void main() {
  // Line 1 runs from A by B and C to D every 20 minutes, X from C to E every half an hour.
  final m = Mini({'A': (49, 8.40), 'B': (49, 8.45), 'C': (49, 8.50), 'D': (49, 8.55), 'E': (49.05, 8.50)});
  String at2(int min) => '${(min ~/ 60).toString().padLeft(2, '0')}:${(min % 60).toString().padLeft(2, '0')}';
  for (var k = 0; k < 12; k++) {
    final s = 8 * 60 + 20 * k;
    m.trip('one$k', '1', {'A': at2(s), 'B': at2(s + 10), 'C': at2(s + 20), 'D': at2(s + 30)});
  }
  for (var k = 0; k < 8; k++) {
    m.trip('x$k', 'X', {'C': at2(8 * 60 + 5 + 30 * k), 'E': at2(8 * 60 + 20 + 30 * k)});
  }
  final t = m.build();
  final [a, b, c, d, e] = [for (final n in 'ABCDE'.split('')) place(t, n)];
  const options = SearchOptions(calm: 0);
  final solver = ChainSolver(t, options);
  String show(Journey? j) => j == null
      ? '-'
      : j.rides
            .map((r) => '${r.line} ${clock(r.from.departure)} ${r.from.name}${r.to.name} ${clock(r.to.arrival)}')
            .join(', ');
  List<String> links(ChainPlan p) => [for (final l in p.links) show(l)];

  test('each link starts as soon as the pause before it is over', () {
    final p = solver.solve(Chain([a, b, c, e], at('08:00'), stays: [0, 1800, 0, 0]));
    expect(links(p), ['1 08:00 AB 08:10', '1 08:50 BC 09:00', 'X 09:05 CE 09:20']);
    expect([p.pauseAt(1), p.spareAt(1), p.spareAt(2), p.clash], [2400, 600, 240, null]);
    final w = p.whole!;
    expect([w.stays.single.place, w.stays.single.seconds, w.spare, w.picked], ['B', 1800, 240, false]);
    expect([clock(w.departure), clock(w.arrival)], ['08:00', '09:20']);
  });

  test('without a pause one stays on board', () {
    final p = solver.solve(Chain([a, b, d], at('08:00')));
    expect(p.isThrough(1), isTrue);
    expect(show(p.whole), '1 08:00 AD 08:30');
  });

  test('to be there in time, everything comes as late as it can', () {
    final p = solver.solve(Chain([a, b, c], at('10:00'), stays: [0, 900, 0], arrive: true));
    expect(links(p), ['1 09:20 AB 09:30', '1 09:50 BC 10:00']);
  });

  test('around a ride chosen by hand the rest comes close', () {
    final late = solver.choices(Chain([a, b, c, e], at('08:00')), 1, at('10:00'), at('10:20')).single;
    expect(show(late), '1 10:10 BC 10:20');
    final p = solver.solve(Chain([a, b, c, e], at('08:00'), stays: [0, 1200, 0, 0], pins: [null, late, null]));
    expect(links(p), ['1 09:40 AB 09:50', '1 10:10 BC 10:20', 'X 10:35 CE 10:50']);
    expect(p.whole!.picked, isTrue);
  });

  test('two chosen rides that do not fit are kept, and it is said where', () {
    final chain = Chain([a, b, c], at('08:00'));
    final first = solver.choices(chain, 0, at('09:00'), at('09:00')).single;
    final second = solver.choices(chain, 1, at('08:50'), at('08:50')).single;
    final p = solver.solve(Chain([a, b, c], at('08:00'), pins: [first, second]));
    expect([p.clash, p.pauseAt(1), p.whole], [1, -1200, null]);
  });

  test('where nothing runs any more the chain ends', () {
    final p = solver.solve(Chain([a, b, e], at('11:00'), stays: [0, 3600, 0]));
    expect(links(p), ['1 11:00 AB 11:10', '-']);
    expect([p.clash, p.whole], [null, null]);
  });

  group('followed', () {
    final whole = solver.solve(Chain([a, b, c, e], at('08:00'), stays: [0, 1800, 0, 0])).whole!;
    final plan = Journey.fromJson(jsonDecode(jsonEncode(whole.toJson())) as Map<String, dynamic>).rebind(t)!;
    final tracker = Tracker(t, a, e, const TrackOptions(search: options));
    TrackStatus status(String time, [Map<String, int?> late = const {}]) =>
        tracker.check(plan, at(time), delays(t, at(time), {'one0': 0, 'one2': 0, 'x2': 0, ...late}));

    test('the pause gives way first', () {
      expect(plan.stays.single.seconds, 1800);
      var s = status('08:05');
      expect([s.risk, s.changes.first.spare, s.changes.first.stays.length], [Risk.safe, 600, 1]);
      s = status('08:05', {'one0': 7});
      expect([s.risk, s.changes.first.spare], [Risk.safe, 180]);
      s = status('08:05', {'one0': 12});
      expect(s.risk, Risk.broken);
      // The pause is kept in the other way, which is the next train.
      expect(show(s.options.first), '1 08:00 AB 08:10, 1 09:10 BC 09:20, X 09:35 CE 09:50');
      expect(s.options.first.stays.single.place, 'B');
    });

    test('a way on is ready for the time after the pause', () {
      expect(show(status('08:05').changes.first.backup), '1 09:10 BC 09:20, X 09:35 CE 09:50');
    });

    test('it is told when to set out again', () {
      final policy = NoticePolicy(const TrackOptions(search: options));
      List<NoticeKind> kinds(String time) => [for (final n in policy.decide(status(time), now: at(time))) n.kind];
      expect(status('08:30').stage, Stage.changing);
      expect(
        [kinds('08:30'), kinds('08:46'), kinds('08:47')],
        [
          isEmpty,
          [NoticeKind.leave],
          isEmpty,
        ],
      );
    });

    test('a train that is gone does not take the pause again', () {
      final s = tracker.check(plan, at('08:55'), delays(t, at('08:55'), {'one2': 0}), missed: 1);
      expect([s.stage, s.risk], [Stage.changing, Risk.broken]);
      expect(show(s.options.first), '1 09:10 BC 09:20, X 09:35 CE 09:50');
    });
  });
}
