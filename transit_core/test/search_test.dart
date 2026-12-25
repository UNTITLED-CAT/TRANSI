import 'dart:math';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

import 'mini.dart';

/// Earliest arrival at the goal by going through every single hop in order of time. Slow and
/// simple on purpose, and it shares no code with [Router].
int earliest(Timetable t, List<List<int>> hops, Endpoint a, Endpoint b, int from, int rides) {
  final n = t.stopCount;
  final ready = [for (var k = 0; k <= rides; k++) Int64List(n)..fillRange(0, n, 1 << 40)];
  final aboard = [for (var k = 0; k <= rides; k++) <int>{}];
  a.stops.forEach((s, walk) => ready[0][s] = from + walk);
  var best = 1 << 40;
  for (final [dep, arr, s, o, run, flags] in hops) {
    if (dep < from) continue;
    if (dep > best) break;
    for (var k = 1; k <= rides; k++) {
      if (flags & 1 == 1 && ready[k - 1][s] <= dep) aboard[k].add(run);
      if (flags & 2 == 0 || !aboard[k].contains(run)) continue;
      final walk = b.stops[o];
      if (walk != null) best = min(best, arr + walk);
      ready[k][o] = min(ready[k][o], arr + 60);
      for (final (f, w) in t.footpaths[o]) {
        ready[k][f] = min(ready[k][f], arr + w);
      }
    }
  }
  return best;
}

/// Hops between neighbouring stops: departure, arrival, from, to, run, flags (1 may board, 2 may alight).
List<List<int>> hopsOf(Timetable t, int from, int until, LiveState live) {
  final out = <List<int>>[];
  for (var trip = 0; trip < t.tripIds.length; trip++) {
    for (var day = 0; day < t.days; day++) {
      if (!t.runsOn(trip, day)) continue;
      final run = trip << 6 | day, l = live[run];
      if (l != null && l.cancelled) continue;
      final (arr, dep) = plannedCalls(t, run);
      if (dep.first > until + 7200 || arr.last < from - 7200) continue;
      final p = t.patternOf(run);
      for (var i = 0; i + 1 < p.length; i++) {
        final d = dep[i] + (l?.departure[i] ?? 0), a = arr[i + 1] + (l?.arrival[i + 1] ?? 0);
        final on = p.canBoard(i) && l?.skipped[i] != 1, off = p.canAlight(i + 1) && l?.skipped[i + 1] != 1;
        out.add([d, a, p.stops[i], p.stops[i + 1], run, (on ? 1 : 0) | (off ? 2 : 0)]);
      }
    }
  }
  // Hops of one run stay in order when several fall on the same second.
  final index = {for (var i = 0; i < out.length; i++) out[i]: i};
  return out..sort((a, b) => a[0] != b[0] ? a[0] - b[0] : index[a]! - index[b]!);
}

void main() {
  group('small timetable', () {
    final mini = Mini({'A': (49, 8.40), 'B': (49, 8.45), 'C': (49, 8.50), 'D': (49, 8.55)})
      ..trip('slow1', '1', {'A': '08:00', 'B': '08:10', 'C': '08:20', 'D': '08:40'})
      ..trip('slow2', '1', {'A': '08:20', 'B': '08:30', 'C': '08:40', 'D': '09:00'})
      ..trip('fast', 'X', {'B': '08:12', 'D': '08:22'}, type: 3)
      ..trip('night', '1', {'A': '24:30', 'B': '24:40', 'C': '24:50', 'D': '25:10'});
    final t = mini.build();
    List<String> found(String from, String until, {SearchOptions o = const SearchOptions(), LiveState? live}) => [
      for (final j in Router(
        Network.build(t, at(from), at(until) + 14400, live: live ?? const LiveState.none()),
        o,
      ).search(place(t, 'A'), place(t, 'D'), at(from), at(until)))
        '${clock(j.departure)}-${clock(j.arrival)} ${j.rides.map((r) => r.line).join('+')}',
    ];

    test('a change is offered next to the direct trip when it saves enough', () {
      expect(found('08:00', '08:30'), ['08:00-08:22 1+X', '08:00-08:40 1', '08:20-09:00 1']);
      expect(found('08:00', '08:30', o: const SearchOptions(minGainPerTransfer: 1200)), [
        '08:00-08:40 1',
        '08:20-09:00 1',
      ]);
      expect(found('08:00', '08:30', o: const SearchOptions(maxTransfers: 0)), ['08:00-08:40 1', '08:20-09:00 1']);
    });
    test('more time for changes rules out a short one', () {
      expect(found('08:00', '08:10', o: const SearchOptions(extraTransferTime: 120)), ['08:00-08:40 1']);
    });
    test('filters', () {
      const only1 = ['08:00-08:40 1', '08:20-09:00 1'];
      expect(found('08:00', '08:30', o: const SearchOptions(avoidLines: {'X'})), only1);
      expect(found('08:00', '08:30', o: const SearchOptions(avoid: {Mode.bus})), only1);
      expect(found('08:00', '08:30', o: const SearchOptions(avoid: {Mode.tram})), isEmpty);
      expect(found('08:00', '08:30', o: const SearchOptions(avoidChangesAt: {'B'})), only1);
    });
    test('arriving by a given time', () {
      final r = Router(Network.build(t, at('06:00'), at('10:00')));
      String last(String by) =>
          r.searchArriving(place(t, 'A'), place(t, 'D'), at(by), limit: 1).map((j) => clock(j.departure)).join();
      expect([last('09:00'), last('08:59'), last('08:21')], ['08:20', '08:00', '']);
    });
    test('delays and cancelled trips count', () {
      expect(found('08:00', '08:10', live: delays(t, at('08:00'), {'slow1': 5})), ['08:05-08:45 1']);
      expect(found('08:00', '08:30', live: delays(t, at('08:00'), {'slow1': null})), ['08:20-09:00 1']);
    });
    test('trips after midnight belong to the day before', () {
      expect(found('24:00', '25:00'), ['00:30-01:10 1']);
    });
    test('ways on from two stops at once', () {
      final net = Network.build(t, at('08:00'), at('12:00'));
      String way(String b, {bool waiting = false}) {
        final j = Router(net).onward({1: at(b), 2: at('08:21')}, place(t, 'D'), waiting: waiting).first;
        return '${j.startName} ${clock(j.arrival)} ${j.rides.single.line}';
      }

      expect([way('08:11'), way('08:12'), way('08:12', waiting: true)], ['B 08:22 X', 'B 09:00 1', 'B 08:22 X']);
    });
    test('a place in between', () {
      final net = Network.build(t, at('08:00'), at('12:00'));
      final j = Router(net).searchVia(place(t, 'A'), [(place(t, 'C'), 600)], place(t, 'D'), at('08:00'), at('08:05'));
      expect(j.map((j) => '${clock(j.departure)}-${clock(j.arrival)}'), ['08:00-09:00']);
      // Without a stay one simply remains on board.
      final through = Router(
        net,
      ).searchVia(place(t, 'A'), [(place(t, 'C'), 0)], place(t, 'D'), at('08:00'), at('08:05'));
      expect(through.map((j) => '${j.transfers} ${clock(j.arrival)}'), ['0 08:40']);
    });
  });

  test('agrees with a plain check of every hop, with and without delays', () {
    final t = karlsruhe();
    final random = Random(7);
    final busy = PlaceIndex(t).places..sort((a, b) => b.calls - a.calls);
    var compared = 0, reached = 0;
    for (final (from, late) in [(localTime(2026, 12, 28, 7, 40), false), (localTime(2027, 1, 2, 17, 5), true)]) {
      var live = const LiveState.none();
      if (late) {
        // Made-up delays on every third run that grow on the way, so that trips overtake each
        // other. Some are cancelled or skip a stop.
        live = LiveState(from, {
          for (var trip = 0; trip < t.tripIds.length; trip += 3)
            if (t.dayIndex('20270102') case final day when t.runsOn(trip, day))
              trip << 6 | day: () {
                final n = t.patterns[t.patternIndexOf(trip << 6)].length,
                    d = random.nextInt(900),
                    more = random.nextInt(60);
                final late = Int32List.fromList([for (var i = 0; i < n; i++) d + i * more]);
                final skip = Uint8List(n);
                if (random.nextInt(10) == 0) skip[random.nextInt(n)] = 1;
                return RunLive(late, late, skip, cancelled: random.nextInt(12) == 0);
              }(),
        });
      }
      final until = from + 8 * 3600;
      final hops = hopsOf(t, from, until, live);
      final router = Router(
        Network.build(t, from, until, live: live),
        const SearchOptions(minGainPerTransfer: 0, calm: 0),
      );
      while (compared < (late ? 80 : 40)) {
        Endpoint pick() => busy[random.nextInt(compared.isEven ? 150 : 900)].endpoint(t);
        final a = pick(), b = pick();
        if (distance(a.lat, a.lon, b.lat, b.lon) < 2500) continue;
        compared++;
        final ways = router.search(a, b, from, from + 3 * 3600, limit: 1000);
        // At the start, and right after each departure that was offered.
        for (final t0 in [from, for (final w in ways.take(4)) w.departure + 1]) {
          final truth = earliest(t, hops, a, b, t0, 5);
          final after = [
            for (final w in ways)
              if (w.departure >= t0) w.arrival,
          ];
          if (after.isEmpty) {
            // Nothing leaves within the window of the search; the check may know a later way.
            continue;
          }
          reached++;
          expect(after.reduce(min), truth, reason: '${a.name} - ${b.name} from ${clock(t0)}');
        }
      }
    }
    expect(reached, greaterThan(200));
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a calmer way is kept next to one with a tight change', () {
    final t = karlsruhe(), ix = PlaceIndex(t), from = localTime(2026, 12, 28, 17, 40);
    final a = ix.search('Karlsruhe Mühlburger Tor').first.endpoint(t), b = ix.search('Stuttgart Hbf').first.endpoint(t);
    final net = Network.build(t, from, from + 6 * 3600);
    Iterable<Journey> bySeven(SearchOptions o) =>
        Router(net, o).search(a, b, from, from + 3600).where((j) => clock(j.arrival) == '18:59');
    expect(bySeven(const SearchOptions(avoid: {Mode.longDistance}, calm: 0)).single.spare, lessThan(180));
    final both = bySeven(const SearchOptions(avoid: {Mode.longDistance}));
    expect(both.length, greaterThan(1));
    expect(both.any((j) => j.spare >= 300), isTrue);
    // The noted spare time is the one the tracker finds.
    for (final j in both.where((j) => j.transfers > 0)) {
      final s = Tracker(t, a, b).check(j, from, const LiveState.none());
      expect(s.changes.map((c) => c.spare).reduce(min), j.spare);
    }
  });

  test('kinds of trains', () {
    Mode mode(String name, [String operator = '', int type = 2]) => Line(name, type, operator).mode;
    expect(['ICE 60', 'IC87', 'FLX10', 'EN'].map(mode).toSet(), {Mode.longDistance});
    expect(mode('83', 'DB Fernverkehr AG'), Mode.longDistance);
    expect(['RE1', 'RB45', 'MEX17', 'E'].map(mode).toSet(), {Mode.regional});
    expect([mode('S5'), mode('2', '', 0), mode('47', '', 3)], [Mode.suburban, Mode.tram, Mode.bus]);
    expect([mode('FLX 76', 'FlixBus', 3), mode('IC 1', '', 200)], [Mode.longDistance, Mode.longDistance]);
  });

  test('slow walkers get more time, and no walk is longer than allowed', () {
    final t = karlsruhe(), from = localTime(2026, 12, 28, 8), ix = PlaceIndex(t);
    final a = ix.search('Europaplatz').first.endpoint(t), b = ix.search('Karlsruhe Hbf').first.endpoint(t);
    final net = Network.build(t, from, from + 4 * 3600);
    int first(SearchOptions o) => Router(net, o).search(a, b, from, from + 1800).first.arrival;
    expect(first(const SearchOptions(walkFactor: 2)), greaterThan(first(const SearchOptions())));
    for (final j in Router(net, const SearchOptions(maxWalk: 120)).search(a, b, from, from + 1800)) {
      expect([j.legs.first, j.legs.last].whereType<Walk>().every((w) => w.seconds <= 120), isTrue);
    }
  });

  test('a stop is found with its town, also where the timetable does not name that', () {
    final m = Mini({
      'Musterstadt Hbf': (49, 9),
      'Schlossplatz': (49.01, 9),
      'Schlossplatz Dorf': (49.5, 9),
      'Mustergasse': (49.02, 9),
    })..trip('a', '1', {'Musterstadt Hbf': '08:00', 'Schlossplatz': '08:05', 'Mustergasse': '08:10'});
    final ix = PlaceIndex((m..trip('b', '2', {'Schlossplatz Dorf': '08:00', 'Schlossplatz': '09:00'})).build());
    List<String> names(String q) => [for (final p in ix.search(q)) p.name];
    expect(names('Musterstadt Schlossplatz'), ['Schlossplatz']);
    expect(names('Schlossplatz'), containsAll(['Schlossplatz', 'Schlossplatz Dorf']));
    // The town alone means its station, not every stop in it.
    expect([names('Musterstadt').first, names('Musterstadt').contains('Schlossplatz')], ['Musterstadt Hbf', false]);
    final (main, far) = ix.mainStation(ix.search('Schlossplatz').firstWhere((p) => p.name == 'Schlossplatz'))!;
    expect([main.name, far.round()], ['Musterstadt Hbf', closeTo(1112, 5)]);
    expect(ix.mainStation(main), isNull);
  });

  test('a journey fits together: every ride leaves after the one before arrives', () {
    final t = karlsruhe(), from = localTime(2026, 12, 28, 8);
    final ix = PlaceIndex(t);
    final a = ix.search('Karlsruhe Ebertstraße').first.endpoint(t), b = ix.search('Stuttgart Hbf').first.endpoint(t);
    final ways = Router(Network.build(t, from, from + 6 * 3600)).search(a, b, from, from + 3600);
    expect(ways, isNotEmpty);
    for (final j in ways) {
      var time = j.departure;
      for (final l in j.legs) {
        if (l is Walk) {
          time += l.seconds;
        } else if (l is Ride) {
          expect(l.from.departure, greaterThanOrEqualTo(time));
          time = l.to.arrival;
        }
      }
      expect(time, j.arrival);
    }
  });

  test('every change knows its own spare time, with the delays', () {
    final t = karlsruhe(), from = localTime(2026, 12, 28, 8), day = t.dayIndex('20261228');
    // Every second trip is late.
    final live = LiveState(from, {
      for (var trip = 0; trip < t.tripIds.length; trip += 2)
        if (t.runsOn(trip, day))
          trip << 6 | day: () {
            final n = t.patterns[t.patternIndexOf(trip << 6)].length;
            final late = Int32List(n)..fillRange(0, n, 60 * (trip % 5));
            return RunLive(late, late, Uint8List(n));
          }(),
    });
    final ix = PlaceIndex(t);
    Endpoint at(String name) => ix.search(name).first.endpoint(t);
    final router = Router(Network.build(t, from, from + 6 * 3600, live: live));
    var changes = 0, late = 0;
    for (final (a, b) in [('Karlsruhe Ebertstraße', 'Stuttgart Hbf'), ('Neureut Kirchfeld', 'Durlach Turmberg')]) {
      for (final j in router.search(at(a), at(b), from, from + 2 * 3600)) {
        for (final r in j.rides) {
          final l = live[r.run];
          expect(r.departure, r.from.departure + (l?.departure[r.board] ?? 0));
          expect(r.arrival, r.to.arrival + (l?.arrival[r.alight] ?? 0));
          if (r.departure != r.from.departure) late++;
        }
        if (j.transfers == 0) continue;
        final all = [for (var i = 1; i < j.rides.length; i++) j.spareBefore(i)];
        expect(all.reduce(min), j.spare);
        changes += all.length;
      }
    }
    expect([changes, late], everyElement(greaterThan(3)));
  });

  test('the places near a point are those that a look at each of them finds', () {
    final ix = PlaceIndex(karlsruhe());
    for (final (lat, lon, metres) in [(48.9933, 8.4011, 1000.0), (49.0099, 8.3943, 300.0), (48.785, 9.1829, 5000.0)]) {
      final all = ix.places.where((p) => distance(p.lat, p.lon, lat, lon) < metres).toList();
      expect(all, isNotEmpty);
      expect(ix.near(lat, lon, metres), all);
    }
    expect(ix.near(0, 0, 1000), isEmpty);
  });
}
