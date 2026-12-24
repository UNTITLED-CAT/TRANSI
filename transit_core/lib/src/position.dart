import 'dart:math' as math;
import 'dart:typed_data';

import 'live.dart';
import 'timetable.dart';

typedef Point = (double lat, double lon);

/// Seconds that the true position may be ahead or behind. A strip covers this much of the
/// way in both directions, so it is longer when less is known and short at a stop. Without live
/// data nobody knows the delay; the strip then stays readable and the map shows it paler.
int uncertainty({required bool live, required int age}) => live ? 25 + math.min(age, 300) ~/ 4 : 60;

/// How long the strips are on the map. Every number here can become a setting.
class StripRule {
  const StripRule({this.factor = 1, this.least = 0, this.most = double.infinity});

  /// 1 covers the whole [uncertainty], 0.5 half of it.
  final double factor;

  /// Metres.
  final double least, most;

  @override
  bool operator ==(Object other) =>
      other is StripRule && other.factor == factor && other.least == least && other.most == most;

  @override
  int get hashCode => Object.hash(factor, least, most);
}

/// The drawn way of a pattern from its first stop to its last, measured in metres. All runs of
/// the pattern share it.
class RouteWay {
  RouteWay._(this.points, this.at, this.stops);

  factory RouteWay(Timetable table, Pattern pattern, {List<Point>? Function(int pos)? shape}) {
    Point stop(int i) => (table.lat[pattern.stops[i]], table.lon[pattern.stops[i]]);
    return RouteWay.of([
      if (pattern.length < 2) [stop(0)],
      for (var i = 0; i + 1 < pattern.length; i++) shape?.call(i) ?? [stop(i), stop(i + 1)],
    ]);
  }

  /// The way made of the [ways] from each stop to the next one.
  factory RouteWay.of(List<List<Point>> ways) {
    final points = <Point>[], at = <double>[], stops = Float64List(ways.length + 1);
    void add(Point p) {
      if (points.isNotEmpty && points.last == p) return;
      at.add(points.isEmpty ? 0 : at.last + distance(points.last.$1, points.last.$2, p.$1, p.$2));
      points.add(p);
    }

    for (final (i, way) in ways.indexed) {
      add(way.first);
      // Where the ways on both sides of a stop do not meet, the vehicle halts at the end of the first.
      if (i == 0) stops[0] = at.last;
      way.skip(1).forEach(add);
      stops[i + 1] = at.last;
    }
    return RouteWay._(points, Float64List.fromList(at), stops);
  }

  final List<Point> points;

  /// Metres from the start to each point, and to each stop.
  final Float64List at, stops;

  double get length => at.last;

  /// The first point that lies behind [metres].
  int after(double metres) {
    var a = 0, b = at.length;
    while (a < b) {
      final mid = (a + b) >> 1;
      at[mid] > metres ? b = mid : a = mid + 1;
    }
    return a;
  }

  Point pointAt(double metres) {
    if (points.length == 1) return points.first;
    final i = after(metres).clamp(1, points.length - 1);
    final (ay, ax) = points[i - 1];
    final (by, bx) = points[i];
    final size = at[i] - at[i - 1], f = size == 0 ? 0.0 : ((metres - at[i - 1]) / size).clamp(0.0, 1.0);
    return (ay + (by - ay) * f, ax + (bx - ax) * f);
  }

  List<Point> part(double from, double to) => [
    pointAt(from),
    if (to > from) ...[for (var i = after(from); i < points.length && at[i] < to; i++) points[i], pointAt(to)],
  ];
}

/// How one run moves along its way. The source has no satellite positions, so this is worked
/// out from the timetable and the current delay. The place changes steadily with the time: a
/// timetable in whole minutes often lets a vehicle leave one stop and reach the next at the same
/// moment, and here such stretches share the minute by their length.
class RunMotion {
  RunMotion(Timetable table, Run run, RouteWay way, {RunLive? live}) : this.of(table, run, way, live: live, as: run);

  /// The same under the number [as], where the numbers of two timetables come together.
  RunMotion.of(Timetable table, Run run, this.way, {required Run as, this.live}) : run = as {
    final p = table.patternOf(run), n = p.length, base = table.startOf(run);
    final arr = Int32List(n), dep = Int32List(n);
    table.plannedTimes(run, arr, dep, 0, base);
    if (live case final l?) {
      for (var i = 0; i < n; i++) {
        arr[i] += l.arrival[i];
        dep[i] += l.departure[i];
      }
    }
    arrival = Float64List.fromList([for (final t in arr) (base + t).toDouble()]);
    departure = Float64List.fromList([for (final t in dep) (base + t).toDouble()]);
    _spread();
  }

  /// The same for a run that no timetable on the phone has, with the times as they are now.
  RunMotion.at(this.run, this.way, this.arrival, this.departure, {this.live}) {
    _spread();
  }

  final Run run;
  final RouteWay way;
  final RunLive? live;

  /// Seconds since 1970 for each stop.
  late final Float64List arrival, departure;

  double get start => departure.first;
  double get end => arrival.last;
  bool runsAt(double now) => !(live?.cancelled ?? false) && now >= start && now <= end;

  /// Shorter than this nothing runs from one stop to the next.
  static const _least = 10;

  void _spread() {
    final n = arrival.length;
    for (var k = 0; k + 1 < n; k++) {
      final from = departure[k];
      if (arrival[k + 1] - from >= _least) continue;
      // The stops that the vehicle passes at the same moment.
      var m = k + 1;
      while (m + 1 < n && departure[m] - from < _least && arrival[m + 1] - from < _least) {
        m++;
      }
      final stays = m + 1 == n || departure[m] - from >= _least, end = stays ? m : m + 1;
      final next = m + 1 == n ? from + 60 : (stays ? departure[m] : arrival[end]);
      // The minutes are cut off: "10:04" can be as late as 10:04:59.
      final until = math.min(next, from + 60), whole = way.stops[end] - way.stops[k];
      for (var i = k + 1; i <= m; i++) {
        final share = whole <= 0 ? (i - k) / (end - k) : (way.stops[i] - way.stops[k]) / whole;
        arrival[i] = from + (until - from) * share;
        if (departure[i] < arrival[i]) departure[i] = arrival[i];
      }
      k = m - 1;
    }
  }

  /// Metres covered at a time, by the timetable and the delay.
  double metresAt(double time) {
    if (time <= departure.first) return way.stops.first;
    if (time >= arrival.last) return way.stops.last;
    var a = 0, b = arrival.length - 1; // the last stop that was reached
    while (a < b) {
      final mid = (a + b + 1) >> 1;
      arrival[mid] <= time ? a = mid : b = mid - 1;
    }
    if (time <= departure[a]) return way.stops[a];
    final size = arrival[a + 1] - departure[a];
    return way.stops[a] + (way.stops[a + 1] - way.stops[a]) * (size <= 0 ? 1 : (time - departure[a]) / size);
  }

  /// Seconds late at the stop that comes next, 0 when nothing is known.
  int delayAt(double now) {
    if (live case final l?) {
      final next = arrival.indexWhere((t) => t >= now);
      return l.arrival[next < 0 ? arrival.length - 1 : next];
    }
    return 0;
  }

  /// Between which metres of the way the vehicle most likely is. [age] is that of the live data.
  (double, double) stripAt(double now, {int age = 0, StripRule rule = const StripRule()}) {
    final e = uncertainty(live: live != null, age: math.max(0, age)) * rule.factor;
    var a = metresAt(now - e), b = metresAt(now + e);
    final size = b - a, wanted = size.clamp(rule.least, math.max(rule.least, rule.most));
    if (size != wanted) {
      final middle = (a + b) / 2;
      a = math.max(0, middle - wanted / 2);
      b = math.min(way.length, middle + wanted / 2);
    }
    return (a, b);
  }
}

/// Where a vehicle probably is at one moment.
///
/// The map draws [strip], a stretch of the route on which the vehicle most likely is, and
/// puts the line number at [label], the middle of the strip.
class VehiclePosition {
  VehiclePosition(this.run, this.line, this.strip, this.label, {required this.live});

  final Run run;
  final Line line;
  final List<Point> strip;
  final Point label;

  /// False: worked out from the timetable alone. The map should show such a strip paler.
  final bool live;
}

/// Position of a run at [now], or null when it is not on its way.
///
/// [shape] is the drawn route from stop i to stop i + 1, when the app has it. Without it
/// the strip follows straight lines between stops.
VehiclePosition? locate(
  Timetable table,
  Run run,
  int now, {
  LiveState live = const LiveState.none(),
  List<Point>? Function(int pos)? shape,
}) {
  final p = table.patternOf(run);
  final motion = RunMotion(table, run, RouteWay(table, p, shape: shape), live: live[run]);
  if (!motion.runsAt(now.toDouble())) return null;
  final (a, b) = motion.stripAt(now.toDouble(), age: live.age(now));
  return VehiclePosition(
    run,
    p.line,
    motion.way.part(a, b),
    motion.way.pointAt((a + b) / 2),
    live: motion.live != null,
  );
}

/// Every run that is on its way between [now] and [now] + [ahead] seconds on a route that touches
/// this part of the map. Whether its vehicle is there at the moment is up to [RunMotion]: so
/// nothing is missing that comes in from outside, or that is on a long stretch without stops.
List<Run> runsNear(
  Timetable table,
  int now,
  double south,
  double west,
  double north,
  double east, {
  LiveState live = const LiveState.none(),
  int ahead = 30,
}) {
  final out = <Run>[], boxes = _boxes[table] ??= [for (final p in table.patterns) _box(table, p)];
  for (var p = 0; p < table.patterns.length; p++) {
    final (s, w, n, e) = boxes[p];
    if (s > north || n < south || w > east || e < west) continue;
    final size = table.patterns[p].length, arr = Int32List(size), dep = Int32List(size);
    for (var t = table.firstTrip[p]; t < table.firstTrip[p + 1]; t++) {
      for (var day = 0; day < table.days; day++) {
        final run = t << 6 | day, start = table.startOf(run);
        if (start > now + 3600 + ahead || start < now - 86400 || !table.runsOn(t, day)) continue;
        table.plannedTimes(run, arr, dep, 0, start);
        final l = live[run];
        if (l != null && l.cancelled) continue;
        // A minute more at the end, see RunMotion.
        if (start + dep[0] + (l?.departure[0] ?? 0) <= now + ahead &&
            start + arr[size - 1] + (l?.arrival[size - 1] ?? 0) + 60 >= now) {
          out.add(run);
        }
      }
    }
  }
  return out;
}

final _boxes = Expando<List<(double, double, double, double)>>();

(double, double, double, double) _box(Timetable table, Pattern p) {
  final y = [for (final s in p.stops) table.lat[s]], x = [for (final s in p.stops) table.lon[s]];
  // Tracks bend out of the box of their stops a little.
  const more = .01;
  return (y.reduce(math.min) - more, x.reduce(math.min) - more, y.reduce(math.max) + more, x.reduce(math.max) + more);
}
