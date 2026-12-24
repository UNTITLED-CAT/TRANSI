import 'dart:math' as math;

import 'package:transit_core/transit_core.dart';

/// One departure with the best that is known of it: the online source where it follows the
/// trip, otherwise the delays of the region, otherwise the timetable.
class BoardRow {
  BoardRow(this.departure, this.call);

  final Departure departure;
  final OnlineCall? call;

  bool get _online => call != null && call!.live;
  int get delay => _online
      ? (call!.departure ?? departure.planned) - (call!.plannedDeparture ?? departure.planned)
      : departure.delay;
  bool get live => _online || departure.live;
  bool get cancelled => departure.cancelled || (call?.cancelled ?? false);
  int get time => departure.planned + delay;
}

/// The sides of the world, clockwise.
enum Compass {
  north(1, 0),
  east(0, 1),
  south(-1, 0),
  west(0, -1);

  const Compass(this.up, this.right);

  final int up, right;

  /// The side that a way leads to, so much up and so much to the right.
  static Compass towards(double up, double right) =>
      values.reduce((a, b) => b.up * up + b.right * right > a.up * up + a.right * right ? b : a);
}

/// Where the lines of a place go: the side of the world on which their last stop lies, seen from
/// here. Where the track turns behind the stop does not matter.
class Directions {
  Directions(this._sides);

  factory Directions.of(Timetable table, Iterable<int> stops) {
    final lines = <String, Map<String, _Way>>{};
    for (final s in stops) {
      for (final (p, i) in table.calls[s]) {
        final pattern = table.patterns[p], n = pattern.length;
        if (i == n - 1 || !pattern.canBoard(i)) continue;
        final way = (lines[pattern.line.name] ??= {})[pattern.headsign] ??= _Way();
        final trips = table.firstTrip[p + 1] - table.firstTrip[p];
        (double, double) to(int stop) => (
          table.lat[stop] - table.lat[s],
          // A degree to the east is shorter than one to the north.
          (table.lon[stop] - table.lon[s]) * math.cos(table.lat[s] * math.pi / 180),
        );
        double far((double, double) v) => v.$1 * v.$1 + v.$2 * v.$2;
        // A line that comes back to where it is now goes to its farthest stop.
        var goal = to(pattern.stops[n - 1]);
        if (far(goal) < .005 * .005) {
          goal = pattern.stops.skip(i + 1).map(to).reduce((a, b) => far(b) > far(a) ? b : a);
        }
        way
          ..trips += trips
          ..add(way.goal, goal, trips)
          // Two stops on: right behind a stop many lines still turn.
          ..add(way.start, to(pattern.stops[math.min(i + 2, n - 1)]), trips);
      }
    }
    final out = <(String, String), Compass>{};
    for (final MapEntry(key: line, value: ways) in lines.entries) {
      final often = ways.entries.toList()
        ..sort((a, b) => a.value.trips != b.value.trips ? b.value.trips - a.value.trips : a.key.compareTo(b.key));
      final given = <_Way>[];
      for (final MapEntry(value: way) in often) {
        final side = way.side = way.towards(way.goal);
        // Both ends can lie on one side of a stop. Then the trips that leave to the other side at
        // first are named after that: two directions with one letter would tell nothing.
        final same = given.where((g) => g.side == side && g.isAgainst(way)).toList();
        if (same.isNotEmpty) {
          if (way.leaves(side) < same.map((g) => g.leaves(side)).reduce(math.min)) {
            way.side = way.towards(way.start, except: side);
          } else {
            for (final g in same) {
              g.side = g.towards(g.start, except: side);
            }
          }
        }
        given.add(way);
      }
      for (final MapEntry(key: headsign, value: way) in ways.entries) {
        out[(line, headsign)] = way.side;
      }
    }
    return Directions(out);
  }

  final Map<(String, String), Compass> _sides;

  Compass? side(Line line, String headsign) => _sides[(line.name, headsign)];
}

class _Way {
  int trips = 0;
  Compass side = Compass.north;

  /// To the last stop, and to where the trips leave. Up and right.
  final goal = [0.0, 0.0], start = [0.0, 0.0];

  void add(List<double> sum, (double, double) v, int trips) {
    final length = math.sqrt(v.$1 * v.$1 + v.$2 * v.$2);
    if (length == 0) return;
    sum[0] += trips * v.$1 / length;
    sum[1] += trips * v.$2 / length;
  }

  Compass towards(List<double> v, {Compass? except}) => Compass.values
      .where((c) => c != except)
      .reduce((a, b) => b.up * v[0] + b.right * v[1] > a.up * v[0] + a.right * v[1] ? b : a);

  /// How much the trips leave towards [c], from -1 to 1.
  double leaves(Compass c) => (c.up * start[0] + c.right * start[1]) / trips;

  bool isAgainst(_Way other) => start[0] * other.start[0] + start[1] * other.start[1] < 0;
}

/// Puts the departures from the phone and the [calls] of the online source together, in the
/// order they really leave.
List<BoardRow> boardRows(Timetable table, List<Departure> own, List<OnlineCall> calls) =>
    [for (final d in own) BoardRow(d, _match(table, d, calls))]..sort((a, b) => a.time - b.time);

/// The same departure in the online answer: line, minute and direction have to agree.
OnlineCall? _match(Timetable table, Departure d, List<OnlineCall> calls) {
  OnlineCall? best;
  var score = 0.0;
  final words = fold(d.headsign).split(' ').toSet();
  for (final c in calls) {
    final apart = ((c.plannedDeparture ?? 0) - d.planned).abs();
    if (apart > 60 || !c.isLine(d.line.name, d.line.mode)) continue;
    final metres = distance(table.lat[d.stop], table.lon[d.stop], c.lat, c.lon);
    if (metres > 250) continue;
    final same = fold(c.headsign).split(' ').where(words.contains).length;
    final s = 1 + same * 2 - apart / 60 - metres / 100;
    if (best == null || s > score) (best, score) = (c, s);
  }
  return best;
}
