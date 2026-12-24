import 'dart:convert';
import 'dart:typed_data';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

import 'mini.dart';

void main() {
  Timetable build() =>
      (Mini({'A': (49, 8.40), 'B': (49, 8.45), 'C': (49, 8.50), 'D': (49, 8.55)})
            ..trip('one', '1', {'A': '08:00', 'B': '08:10', 'C': '08:20/08:22', 'D': '08:40'})
            ..trip('two', '1', {'A': '08:20', 'B': '08:30', 'C': '08:40/08:42', 'D': '09:00'}))
          .build();
  final t = build();
  Run run(String id) => t.tripByIds[id]! << 6 | 1;

  test('a delay holds until the next one given, and time never runs back', () {
    final l = expandUpdate(
      t,
      run('one'),
      TripUpdate('one', '20261228', false, [StopUpdate(1, 900, 900), StopUpdate(2, 60, 60)]),
    );
    expect(l.arrival, [0, 900, 300, 60 + 0], reason: 'C cannot be reached before leaving B at 08:25');
    expect(l.departure, [0, 900, 180, 60]);
  });

  group('server and phone', () {
    RealtimeFeed feed(String time, List<TripUpdate> trips) => RealtimeFeed(at(time), trips);
    TripUpdate late(String id, List<StopUpdate> s) => TripUpdate(id, '20261228', false, s);
    Object view(LiveState s) => {
      for (final e in s.runs.entries)
        t.tripIdOf(e.key): [e.value.arrival, e.value.departure, e.value.skipped, e.value.cancelled].toString(),
    };

    test('the phone gets only changes and ends up with the same state', () {
      final hub = LiveHub(t), phone = LiveMirror(t);
      final feeds = [
        feed('08:00', [
          late('one', [StopUpdate(0, null, 60)]),
          late('two', [StopUpdate(0, 0, 0)]),
        ]),
        feed('08:01', [
          late('one', [StopUpdate(0, null, 60), StopUpdate(1, null, null, skipped: true), StopUpdate(2, 60, 120)]),
          late('two', [StopUpdate(0, 0, 0)]),
        ]),
        feed('08:02', [TripUpdate('two', '20261228', true, const [])]),
        feed('08:03', [
          late('unknown', [StopUpdate(0, 5, 5)]),
        ]),
      ];
      final sizes = <int>[];
      for (final f in feeds) {
        hub.update(f);
        final message = jsonEncode(hub.changesSince(phone.version));
        phone.apply(jsonDecode(message) as Map<String, dynamic>);
        expect(view(phone.state), view(matchFeed(t, f)));
        expect(phone.state.time, f.time);
        sizes.add((jsonDecode(message)['set'] as Map).length);
      }
      expect(sizes, [2, 1, 1, 0]);
      hub.update(feed('08:04', feeds.first.trips));
      expect((hub.changesSince(0)['set']! as Map).length, 2);
      expect((hub.changesSince(0, trips: {'two'})['set']! as Map).keys, ['two 20261228']);
      phone.apply(jsonDecode(jsonEncode(hub.changesSince(phone.version))) as Map<String, dynamic>);
      // Nothing new: the answer is empty. A server that was restarted sends everything.
      expect(hub.changesSince(phone.version)['set'], isEmpty);
      expect(LiveHub(t).changesSince(phone.version)['full'], isTrue);
    });
  });

  test('departures at a stop, in the order they really leave', () {
    final live = delays(t, at('08:05'), {'one': 25, 'two': null});
    final b = departures(t, [1], at('08:05'), live: live);
    expect(b.map((d) => '${clock(d.time)} ${d.line.name} ${d.headsign} ${d.delay} ${d.cancelled}'), [
      '08:30 1 D 0 true',
      '08:35 1 D 1500 false',
    ]);
    expect(departures(t, [3], at('08:05')), isEmpty, reason: 'nobody can board at the last stop');
  });

  group('vehicle position', () {
    test('the strip lies on the route and the number in its middle', () {
      final v = locate(t, run('one'), at('08:05'))!;
      expect([v.line.name, v.live], ['1', false]);
      expect(v.label.$2, closeTo(8.425, 1e-6));
      // 60 s either way of 600 s for 0.05 degrees.
      expect([v.strip.first.$2, v.strip.last.$2], [closeTo(8.42, 1e-6), closeTo(8.43, 1e-6)]);
    });
    test('live data makes the strip shorter and moves it by the delay', () {
      final now = at('08:05');
      final v = locate(t, run('one'), now, live: delays(t, now, {'one': 2}))!;
      expect(v.live, isTrue);
      expect(v.label.$2, closeTo(8.40 + 0.05 * 3 / 10, 1e-6));
      expect(v.strip.last.$2 - v.strip.first.$2, closeTo(0.05 * 50 / 600, 1e-6));
      final old = locate(t, run('one'), now + 240, live: delays(t, now, {'one': 2}))!;
      expect(old.strip.last.$2 - old.strip.first.$2, closeTo(0.05 * 170 / 600, 1e-6));
    });
    test('it bends along a drawn route and passes over stops', () {
      List<Point>? shape(int i) => i == 0 ? const [(49.0, 8.40), (49.02, 8.425), (49.0, 8.45)] : null;
      final v = locate(t, run('one'), at('08:10'), shape: shape)!;
      expect(v.strip.first.$1, greaterThan(49.0));
      expect(v.strip, contains((49.0, 8.45)));
      expect(v.strip.last.$2, greaterThan(8.45));
      expect(locate(t, run('one'), at('08:05'), shape: shape)!.label.$1, closeTo(49.02, 1e-3));
    });
    test('nothing before the start, after the end, or when cancelled', () {
      expect(locate(t, run('one'), at('07:59')), isNull);
      expect(locate(t, run('one'), at('08:41')), isNull);
      expect(locate(t, run('one'), at('08:05'), live: delays(t, at('08:05'), {'one': null})), isNull);
    });
    test('all runs whose route touches a part of the map', () {
      Set<String> near(String time, double west, double east) =>
          runsNear(t, at(time), 48.9, west, 49.1, east).map(t.tripIdOf).toSet();
      expect(near('08:25', 8.3, 8.6), {'one', 'two'});
      // Between two stops, neither of which can be seen.
      expect(near('08:05', 8.42, 8.43), contains('one'));
      expect(near('08:25', 9, 9.2), isEmpty);
      expect(near('07:50', 8.3, 8.6), isEmpty);
    });
    test('stops in the same minute share it by their distance, and nothing jumps', () {
      final mini = Mini({
        for (var i = 0; i < 6; i++) 'S$i': (49.0, 8.40 + const [0, 2, 3, 6, 7, 9][i] * .005),
      })..trip('x', '1', {'S0': '08:00', 'S1': '08:01', 'S2': '08:01', 'S3': '08:01', 'S4': '08:03', 'S5': '08:03'});
      final table = mini.build(), run = table.tripByIds['x']! << 6 | 1;
      final way = RouteWay(table, table.patternOf(run)), m = RunMotion(table, run, way);
      final from = localTime(2026, 12, 28, 8);
      expect(m.arrival.map((t) => t - from), [0, 60, 72, 108, 180, 240].map((s) => closeTo(s, .5)));
      var last = 0.0;
      for (var s = 0; s <= 240; s++) {
        final d = m.metresAt(from + s.toDouble());
        expect(d - last, inInclusiveRange(0, way.length / 60), reason: '$s s');
        last = d;
      }
      expect(last, closeTo(way.length, .01));
    });
    test('the length of a strip follows the rule', () {
      final p = t.patternOf(run('one')), m = RunMotion(t, run('one'), RouteWay(t, p)), now = at('08:05').toDouble();
      double size(StripRule rule) {
        final (a, b) = m.stripAt(now, rule: rule);
        expect((a + b) / 2, closeTo(m.metresAt(now), .01));
        return b - a;
      }

      final usual = size(const StripRule());
      expect(size(const StripRule(factor: .5)), closeTo(usual / 2, .01));
      expect(size(const StripRule(most: 100)), closeTo(100, .01));
      expect(size(const StripRule(least: 2000)), closeTo(2000, .01));
    });
  });

  test('local time, also on the days when the clock changes', () {
    expect(clock(localTime(2026, 12, 24, 0, 5)), '00:05');
    expect(clock(localTime(2026, 7, 1, 14, 5)), '14:05');
    expect(localTime(2026, 7, 1, 12), DateTime.utc(2026, 7, 1, 10).millisecondsSinceEpoch ~/ 1000);
    // 28 March 2027 has 23 hours. The service day starts at noon minus twelve hours.
    expect(clock(serviceDayStart(DateTime.utc(2027, 3, 28))), '23:00');
    expect(clock(serviceDayStart(DateTime.utc(2027, 3, 28)) + 8 * 3600), '08:00');
    expect(clock(serviceDayStart(DateTime.utc(2027, 10, 31)) + 8 * 3600), '08:00');
  });

  test('places are found by nicknames, typos and in Cyrillic', () {
    final ix = PlaceIndex(karlsruhe());
    String first(String q) => ix.search(q, lat: 49.0094, lon: 8.4044).first.name;
    for (final (query, name) in const [
      ('хбф', 'Karlsruhe Hbf'),
      ('Karlsruhe Hauptbahnhof', 'Karlsruhe Hbf'),
      ('штутгарт', 'Stuttgart Hbf'),
      ('stutgart hbf', 'Stuttgart Hbf'),
      ('ebertstr.', 'Karlsruhe Ebertstraße'),
      ('мюльбур тор', 'Karlsruhe Mühlburger Tor'),
      ('muehlburger tor', 'Karlsruhe Mühlburger Tor'),
      ('европа плац', 'Karlsruhe Europaplatz'),
    ]) {
      expect(first(query), name, reason: query);
    }
    expect(ix.search('xqzw'), isEmpty);
    expect(
      // Trains and trams use two names for it, and which one is shown changes with the timetable.
      ix.search('дурлах').first.stops.map((s) => ix.table.stopNames[s]),
      containsAll(['Karlsruhe-Durlach', 'Durlach Bahnhof']),
    );
  });

  test('a feed is read from its binary form', () {
    // header { version "2.0", timestamp 1798441200 }, entity { trip_update { trip, stop_time_update } }
    List<int> field(int n, Object v) =>
        v is int ? [n << 3, ..._varint(v)] : [n << 3 | 2, ..._varint((v as List<int>).length), ...v];
    final update = [
      ...field(1, [...field(1, utf8.encode('one')), ...field(3, utf8.encode('20261228'))]),
      ...field(2, [...field(1, 0), ...field(3, field(1, 90))]),
      ...field(2, [...field(1, 1), ...field(5, 1)]),
      ...field(2, [...field(1, 2), ...field(2, field(1, -60))]),
    ];
    final f = readRealtimeFeed(
      Uint8List.fromList([
        ...field(1, [...field(1, utf8.encode('2.0')), ...field(3, 1798441200)]),
        ...field(2, [...field(1, utf8.encode('e')), ...field(3, update)]),
      ]),
    );
    expect([f.time, f.trips.single.tripId, f.trips.single.date], [1798441200, 'one', '20261228']);
    expect(f.trips.single.stops.map((s) => '${s.sequence} ${s.arrival} ${s.departure} ${s.skipped}'), [
      '0 null 90 false',
      '1 null null true',
      '2 -60 null false',
    ]);
  });
}

List<int> _varint(int n) {
  final out = <int>[];
  while (n & ~127 != 0) {
    out.add(n & 127 | 128);
    n = n >>> 7;
  }
  return out..add(n);
}
