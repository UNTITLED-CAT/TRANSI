import 'dart:math' as math;
import 'dart:typed_data';

import 'timetable.dart';

/// A stop on a ride, with planned times.
class Call {
  Call(this.name, this.lat, this.lon, this.arrival, this.departure);

  factory Call.fromJson(Map<String, dynamic> j) =>
      Call(j['n'] as String, (j['y'] as num).toDouble(), (j['x'] as num).toDouble(), j['a'] as int, j['d'] as int);

  final String name;
  final double lat, lon;
  final int arrival, departure;

  Map<String, Object> toJson() => {'n': name, 'y': lat, 'x': lon, 'a': arrival, 'd': departure};
}

/// A change with fewer seconds to spare than this may well fail.
const tightSpare = 180;

sealed class Leg {
  const Leg();
}

/// Part of the way on foot. A walk between two rides is a change.
class Walk extends Leg {
  const Walk(this.seconds, this.from, this.to);

  final int seconds;
  final String from, to;
}

/// Time that the traveller wants to spend at a place on the way. When a train before it is late,
/// the pause gets shorter, down to [seconds]: only then the ride after it is in danger.
class Stay extends Leg {
  const Stay(this.seconds, this.place, this.lat, this.lon);

  final int seconds;
  final String place;
  final double lat, lon;
}

class Ride extends Leg {
  Ride(
    this.run,
    this.tripId,
    this.date,
    this.line,
    this.mode,
    this.headsign,
    this.board,
    this.alight,
    this.calls, {
    int? departure,
    int? arrival,
    this.own,
  }) : departure = departure ?? calls[board].departure,
       arrival = arrival ?? calls[alight].arrival;

  factory Ride.of(Timetable table, Run run, int board, int alight, {int? departure, int? arrival}) {
    final p = table.patternOf(run);
    final (arr, dep) = plannedCalls(table, run);
    final date = table.dateOf(run).toIso8601String().substring(0, 10).replaceAll('-', '');
    final calls = [
      for (var i = 0; i < p.length; i++)
        Call(table.stopNames[p.stops[i]], table.lat[p.stops[i]], table.lon[p.stops[i]], arr[i], dep[i]),
    ];
    return Ride(
      run,
      table.tripIdOf(run),
      date,
      p.line.name,
      p.line.mode,
      p.headsign,
      board,
      alight,
      calls,
      departure: departure,
      arrival: arrival,
      own: p.line,
    );
  }

  factory Ride.fromJson(Map<String, dynamic> j) => Ride(
    -1,
    j['trip'] as String,
    j['date'] as String,
    j['line'] as String,
    Mode.values.byName(j['mode'] as String),
    j['headsign'] as String,
    j['board'] as int,
    j['alight'] as int,
    [for (final c in j['calls'] as List<dynamic>) Call.fromJson(c as Map<String, dynamic>)],
  );

  /// Number of the run in the timetable at hand, or -1 when that timetable has no such run.
  final Run run;
  final String tripId, date, line, headsign;
  final Mode mode;

  /// The line itself, with its operator and colour. Null for a ride that was read from a file and does
  /// not belong to a timetable yet.
  final Line? own;

  /// Positions in [calls].
  final int board, alight;

  /// Every stop of the trip, not only the part that is ridden: the way out may lie further on.
  final List<Call> calls;

  /// Getting on and off, with the delays known when the ride was found.
  final int departure, arrival;

  /// The same ride with the stop to get off, and the time there, of [other].
  Ride upTo(Ride other) => Ride(
    run,
    tripId,
    date,
    line,
    mode,
    headsign,
    board,
    other.alight,
    calls,
    departure: departure,
    arrival: other.arrival,
    own: own,
  );

  Call get from => calls[board];
  Call get to => calls[alight];

  Map<String, Object> toJson() => {
    'trip': tripId,
    'date': date,
    'line': line,
    'mode': mode.name,
    'headsign': headsign,
    'board': board,
    'alight': alight,
    'calls': [for (final c in calls) c.toJson()],
  };

  /// The same trip in another timetable. Trip numbers change between releases, so a trip
  /// that is not found by number is looked up by line, place and planned time.
  Ride? rebind(Timetable table) {
    final day = table.dayIndex(date);
    if (day < 0) return null;
    bool same(Run run) {
      final p = table.patternOf(run);
      if (p.line.name != line) return false;
      final times = plannedCalls(table, run);
      for (final c in [from, to]) {
        final i = _find(table, p, times, c);
        if (i < 0) return false;
      }
      return true;
    }

    Ride at(Run run) {
      final p = table.patternOf(run);
      final times = plannedCalls(table, run);
      return Ride.of(table, run, _find(table, p, times, from), _find(table, p, times, to));
    }

    final byId = table.tripByIds[tripId];
    if (byId != null && table.runsOn(byId, day) && same(byId << 6 | day)) return at(byId << 6 | day);
    for (var p = 0; p < table.patterns.length; p++) {
      if (table.patterns[p].line.name != line) continue;
      for (var t = table.firstTrip[p]; t < table.firstTrip[p + 1]; t++) {
        if (table.runsOn(t, day) && same(t << 6 | day)) return at(t << 6 | day);
      }
    }
    return null;
  }

  /// By either time: how long a train stands is not known everywhere.
  static int _find(Timetable table, Pattern p, (List<int>, List<int>) times, Call c) {
    final (arr, dep) = times;
    for (var i = 0; i < p.length; i++) {
      final s = p.stops[i];
      if (((dep[i] - c.departure).abs() <= 60 || (arr[i] - c.arrival).abs() <= 60) &&
          distance(table.lat[s], table.lon[s], c.lat, c.lon) < 250) {
        return i;
      }
    }
    return -1;
  }
}

/// Planned arrivals and departures of a run.
(List<int>, List<int>) plannedCalls(Timetable table, Run run) {
  final n = table.patternOf(run).length, base = table.startOf(run);
  final arr = Int32List(n), dep = Int32List(n);
  table.plannedTimes(run, arr, dep, 0, base);
  return ([for (final t in arr) t + base], [for (final t in dep) t + base]);
}

/// A way from door to door.
class Journey {
  Journey(this.legs, this.departure, this.arrival, {this.spare = noChange, this.picked = false});

  factory Journey.fromJson(Map<String, dynamic> j) => Journey(
    [
      for (final l in j['legs'] as List<dynamic>)
        if (l case {'walk': final int s, 'from': final String a, 'to': final String b})
          Walk(s, a, b)
        else if (l case {'stay': final int s, 'at': final String at, 'y': final num y, 'x': final num x})
          Stay(s, at, y.toDouble(), x.toDouble())
        else
          Ride.fromJson(l as Map<String, dynamic>),
    ],
    j['departure'] as int,
    j['arrival'] as int,
    picked: j['picked'] as bool? ?? false,
  );

  final List<Leg> legs;

  /// The traveller chose some of the rides by hand, so a faster way is not what they look for.
  final bool picked;

  /// Leaving the start and reaching the goal, with the delays known when it was found.
  final int departure, arrival;

  /// Seconds to spare at the tightest change when it was found, beyond the least time.
  final int spare;
  static const noChange = 1 << 30;

  late final List<Ride> rides = [...legs.whereType<Ride>()];

  /// Where the journey begins. For a way on from a moving vehicle: where to get off.
  String get startName => switch (legs.first) {
    Walk(:final from) => from,
    Ride(:final from) => from.name,
    Stay(:final place) => place,
  };

  /// Ride [i] and what comes before it since the ride before that one.
  Iterable<Leg> _before(int i) {
    final at = legs.indexOf(rides[i]);
    return legs.take(at).toList().reversed.takeWhile((l) => l is! Ride);
  }

  /// Seconds on foot to ride [i] from where the traveller sets out for it: the start of the
  /// journey, a pause, or the ride before.
  int walkTo(int i) => _before(i).takeWhile((l) => l is Walk).fold(0, (sum, l) => sum + (l as Walk).seconds);

  /// The pauses between ride [i] and the one before it, in their order.
  List<Stay> staysBefore(int i) => _before(i).whereType<Stay>().toList().reversed.toList();

  /// Seconds that have to lie between ride [i] and the one before it.
  int neededBefore(int i) =>
      math.max(Timetable.sameStop, _before(i).fold(0, (sum, l) => sum + (l is Walk ? l.seconds : (l as Stay).seconds)));

  /// Seconds to spare at the change to ride [i].
  int spareBefore(int i) => rides[i].departure - rides[i - 1].arrival - neededBefore(i);

  late final List<Stay> stays = [...legs.whereType<Stay>()];

  int get transfers => rides.isEmpty ? 0 : rides.length - 1;
  int get walking => legs.fold(0, (sum, l) => sum + (l is Walk ? l.seconds : 0));

  Map<String, Object> toJson() => {
    'departure': departure,
    'arrival': arrival,
    if (picked) 'picked': true,
    'legs': [
      for (final l in legs)
        switch (l) {
          Walk() => {'walk': l.seconds, 'from': l.from, 'to': l.to},
          Ride() => l.toJson(),
          Stay() => {'stay': l.seconds, 'at': l.place, 'y': l.lat, 'x': l.lon},
        },
    ],
  };

  /// Prepares a saved journey for the timetable at hand. Null when a trip is gone from it.
  Journey? rebind(Timetable table) {
    final out = <Leg>[];
    for (final l in legs) {
      final Leg? leg = l is Ride ? l.rebind(table) : l;
      if (leg == null) return null;
      out.add(leg);
    }
    return Journey(out, departure, arrival, spare: spare, picked: picked);
  }
}
