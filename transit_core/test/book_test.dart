import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

/// From Spandau to Grünau: the RE2, then at Ostkreuz the S8 with two minutes to spare.
void main() {
  final answers = jsonDecode(File('test/berlin.json').readAsStringSync()) as Map<String, dynamic>;
  Map<String, dynamic> answer(String what) => answers[what] as Map<String, dynamic>;
  final trips = answer('trips');
  final found = readPlan(answer('plan'), 'Spandau', 'Grünau').single;
  final onward = readPlan(answer('onward'), 'Ostkreuz', 'Grünau');
  final start = found.way.departure;
  int at(int hour, int minute) => localTime(2026, 12, 28, hour, minute);

  OnlineWhole whole(OnlineRide r) => readWhole(trips[r.ride.tripId] as Map<String, dynamic>, r.ride.tripId)!;

  TripBook book({bool backups = true, bool wholes = false}) {
    final b = TripBook(start)..addWay(found);
    if (backups) onward.forEach(b.addWay);
    if (wholes) found.rides.map(whole).forEach(b.addWhole);
    return b;
  }

  Tracker tracker(TripBook b) {
    Endpoint end(String name, double lat, double lon) => Endpoint.at(b.table, name, lat, lon);
    return Tracker(b.table, end('Spandau', 52.5349, 13.1976), end('Grünau', 52.4125, 13.574));
  }

  test('a way that was found can be followed', () {
    final b = book(backups: false), way = b.bind(found)!;
    expect(
      [for (final r in way.rides) '${r.line} ${r.from.name} ${clock(r.departure)}'],
      ['RE2 S Spandau Bhf (Berlin) 10:06', 'S8 S Ostkreuz Bhf (Berlin) 10:48'],
    );
    expect([way.departure, way.arrival, way.spareBefore(1)], [found.way.departure, found.way.arrival, 120]);
    final s = tracker(b).check(way, at(10, 0), const LiveState.none());
    expect([s.stage, s.risk, s.changes.single.backup], [Stage.before, Risk.tight, null]);
    expect(b.table.patternOf(way.rides.first.run).line, isA<OnlineLine>());
  });

  test('with the ways on in the book the phone finds them itself', () {
    final b = book(), way = b.bind(found)!, t = tracker(b);
    final calm = t.check(way, at(10, 0), const LiveState.none()).changes.single;
    expect(calm.backup, isNotNull);
    expect(calm.backup!.arrival, greaterThan(way.arrival));
    // The RE2 is ten minutes late: the S8 is gone, and there is another way.
    final first = way.rides.first, n = first.calls.length;
    final live = matchFeed(
      b.table,
      RealtimeFeed(at(10, 20), [
        TripUpdate(first.tripId, '20261228', false, [for (var i = 0; i < n; i++) StopUpdate(i, 600, 600)]),
      ]),
    );
    final s = t.check(way, at(10, 20), live);
    expect([s.stage, s.risk], [Stage.aboard, Risk.broken]);
    expect(s.options, isNotEmpty);
    for (final o in s.options) {
      expect(o.rides.first.run, first.run, reason: 'the traveller sits in it');
      expect(t.check(o, at(10, 20), live).broken, isFalse);
    }
  });

  test('it is the same after a stay on the phone', () {
    final b = book(wholes: true);
    final again = TripBook.fromJson(jsonDecode(b.encode()) as Map<String, dynamic>);
    expect(again.version, b.version);
    expect(again.encode(), b.encode());
    final way = Journey.fromJson(jsonDecode(jsonEncode(b.bind(found)!.toJson())) as Map<String, dynamic>);
    expect(way.rides.first.run, -1);
    final bound = way.rebind(again.table)!;
    expect([for (final r in bound.rides) r.run], [for (final r in b.bind(found)!.rides) r.run]);
    expect(bound.rides.first.own, isA<OnlineLine>());
  });

  test('runs keep their numbers while the book grows', () {
    final b = book(backups: false), before = b.bind(found)!, version = b.version;
    onward.forEach(b.addWay);
    expect(b.version, greaterThan(version));
    expect([for (final r in b.bind(found)!.rides) r.run], [for (final r in before.rides) r.run]);
    final now = b.version;
    onward.forEach(b.addWay);
    expect(b.version, now, reason: 'nothing new');

    // The whole trip has stops before and after those of the way, and its way on the ground.
    b.addWhole(whole(found.rides.first));
    final way = b.bind(found)!, ride = way.rides.first;
    expect(ride.run, before.rides.first.run);
    expect(ride.from.name, before.rides.first.from.name);
    expect(ride.calls.length, greaterThan(before.rides.first.calls.length));
    final path = b.along(ride.run, ride.board, ride.alight),
        line = distance(ride.from.lat, ride.from.lon, ride.to.lat, ride.to.lon);
    var length = 0.0;
    for (var i = 1; i < path.length; i++) {
      length += distance(path[i - 1].$1, path[i - 1].$2, path[i].$1, path[i].$2);
    }
    expect(length, inInclusiveRange(line, line * 1.5));
    expect(distance(path.first.$1, path.first.$2, ride.from.lat, ride.from.lon), lessThan(250));
    expect(distance(path.last.$1, path.last.$2, ride.to.lat, ride.to.lon), lessThan(250));
  });

  test('two ways that use different parts of one trip', () {
    final b = TripBook(start)..addWay(onward.first);
    final r = onward.first.rides.first, t = b[r.ride.tripId]!;
    b.addWhole(whole(found.rides.last));
    expect(t.calls.length, r.calls.length);
    for (final w in onward) {
      b.addWay(w);
      final way = b.bind(w)!;
      expect(
        [for (final x in way.rides) (x.from.departure, x.to.arrival)],
        [for (final x in w.rides) (x.ride.from.departure, x.ride.to.arrival)],
      );
    }
    // Times never run backwards in it.
    for (final t in b.trips) {
      for (var i = 1; i < t.calls.length; i++) {
        expect(t.calls[i].arrival, greaterThanOrEqualTo(t.calls[i - 1].departure), reason: '${t.line.name} $i');
      }
    }
  });

  test('what the source says about a ride counts for the trip in the book', () {
    final b = book(wholes: true), way = b.bind(found)!, r = found.rides.first;
    final state = r.over(way.rides.first)!;
    expect(state.id, r.ride.tripId);
    expect(state.tracks.keys, everyElement(inInclusiveRange(way.rides.first.board, way.rides.first.alight)));
  });

  test('a way on the ground and back to text', () {
    const way = [(52.53478, 13.19756), (52.53, 13.2), (-1.5, -0.00001)];
    expect(readPolyline(writePolyline(way)), way);
  });
}
