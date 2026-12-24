import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

import 'mini.dart';

void main() {
  String iso(int t) =>
      '${DateTime.fromMillisecondsSinceEpoch(t * 1000, isUtc: true).toIso8601String().substring(0, 19)}Z';

  final mini = Mini({'A': (49, 8.4), 'B': (49.02, 8.4), 'C': (49.04, 8.4), 'D': (49.06, 8.4)})
    ..trip('t', 'RE1', {'A': '08:00', 'B': '08:05/08:06', 'C': '08:12', 'D': '08:20'}, type: 2);
  final table = mini.build();
  final ride = Ride.of(table, table.tripByIds['t']! << 6 | 1, 0, 2);

  Map<String, Object?> call(Call c, {int arr = 0, int dep = 0, String? track, String? planned, bool off = false}) => {
    'name': c.name,
    'lat': c.lat + .0005,
    'lon': c.lon,
    'scheduledArrival': iso(c.arrival),
    'arrival': iso(c.arrival + arr),
    'scheduledDeparture': iso(c.departure),
    'departure': iso(c.departure + dep),
    'track': ?track,
    'scheduledTrack': ?planned,
    'cancelled': off,
  };

  Map<String, dynamic> trip(List<Map<String, Object?>> calls, {bool live = true, bool off = false}) => {
    'legs': [
      {
        'displayName': 'RE1 (19677)',
        'realTime': live,
        'cancelled': off,
        'from': calls.first,
        'intermediateStops': calls.sublist(1, calls.length - 1),
        'to': calls.last,
      },
    ],
  };

  test('delays and platforms land on the right stops', () {
    final calls = ride.calls;
    final t = readTrip(
      trip([
        call(calls.first, dep: 120, track: '4', planned: '3'),
        for (final c in calls.sublist(1)) call(c, arr: 180, dep: 180, track: '7', planned: '7'),
      ]),
      table,
      ride,
    )!;
    expect(t.live!.departure[0], 120);
    expect(t.live!.arrival[ride.alight], 180);
    expect(t.tracks[0], ('4', '3'));
    expect(t.live!.cancelled, isFalse);
  });

  test('a trip without live data gives platforms only', () {
    final t = readTrip(trip([for (final c in ride.calls) call(c, track: '1')], live: false), table, ride)!;
    expect(t.live, isNull);
    expect(t.tracks, hasLength(ride.calls.length));
  });

  test('another trip is turned down', () {
    final late = [for (final c in ride.calls) Call(c.name, c.lat, c.lon, c.arrival + 600, c.departure + 600)];
    expect(readTrip(trip([for (final c in late) call(c)]), table, ride), isNull);
    expect(readTrip(trip([for (final c in ride.calls.take(1)) call(c), call(late.last)]), table, ride), isNull);
    expect(readTrip({'legs': <Object>[]}, table, ride), isNull);
  });

  test('a cancelled trip and a skipped stop are told apart', () {
    final off = readTrip(trip([for (final c in ride.calls) call(c)], live: false, off: true), table, ride)!;
    expect(off.live!.cancelled, isTrue);
    final skips = readTrip(
      trip([for (final (i, c) in ride.calls.indexed) call(c, off: i == ride.alight)]),
      table,
      ride,
    )!;
    expect(skips.live!.cancelled, isFalse);
    expect(skips.live!.skipped[ride.alight], 1);
  });

  test('candidates: the nearest time first, trains by kind', () {
    Map<String, Object> dep(String name, int off) => {
      'displayName': name,
      'tripId': '$name $off',
      'realTime': false,
      'place': call(Call('', ride.from.lat, ride.from.lon, ride.from.arrival + off, ride.from.departure + off)),
    };
    final calls = readDepartures({
      'stopTimes': [dep(ride.line, 60), dep('${ride.line} (12)', 0), dep('X9', 0), dep(ride.line, 600)],
    });
    expect([for (final c in candidates(calls, ride)) c.tripId], ['${ride.line} (12) 0', '${ride.line} 60']);
    expect(calls.first.isLine('ICE 60', Mode.longDistance), isFalse);
    expect(
      readDepartures({
        'stopTimes': [dep('ICE 267', 0)],
      }).single.isLine('ICE 60', Mode.longDistance),
      isTrue,
    );
  });

  test('train numbers', () {
    expect(trainNumber('RE1 (19677)'), '19677');
    expect(trainNumber('ICE 267'), '267');
    expect(trainNumber('S51'), isNull);
    expect(trainNumber('2'), isNull);
  });
}
