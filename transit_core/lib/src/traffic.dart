import 'dart:math' as math;
import 'dart:typed_data';

import 'live.dart';
import 'position.dart';
import 'timetable.dart';
import 'transitous.dart';

/// What runs in a part of the map where the phone has no timetable. The online source tells for
/// every vehicle between which stops it is, when it leaves and arrives there and which way it takes.

/// Everything on its way between two moments in a part of the map. A large city takes about 160 KB,
/// and 5 KB more for every minute.
String trafficPath(double south, double west, double north, double east, int from, int until) {
  String at(double lat, double lon) => '${lat.toStringAsFixed(4)},${lon.toStringAsFixed(4)}';
  return '/api/v6/map/trips?min=${at(south, west)}&max=${at(north, east)}'
      '&startTime=${isoTime(from)}&endTime=${isoTime(until)}&zoom=14';
}

/// The stops in a part of the map. About 30 KB for a large city.
String stopsPath(double south, double west, double north, double east) {
  String at(double lat, double lon) => '${lat.toStringAsFixed(4)},${lon.toStringAsFixed(4)}';
  return '/api/v6/map/stops?min=${at(south, west)}&max=${at(north, east)}';
}

/// A stop on the way of an [OnlineRun].
class OnlineStop {
  const OnlineStop(this.name, this.lat, this.lon);

  final String name;
  final double lat, lon;
}

/// A part of a trip: the stops one after the other that lie in the part of the map that was asked
/// for, and what is between them.
class OnlineRun {
  OnlineRun(
    this.trip,
    this.part,
    this.line,
    this.stops,
    this.way,
    this.plannedArrival,
    this.plannedDeparture,
    this.arrival,
    this.departure, {
    required this.live,
  });

  /// The trip as the source calls it.
  final String trip;

  /// Counts the parts of one trip, which may leave the map and come back.
  final int part;

  /// Its name is such as "S46" or "ICE 267".
  final OnlineLine line;
  final List<OnlineStop> stops;
  final RouteWay way;

  /// Seconds since 1970 for each stop. The first arrival and the last departure are those of the
  /// other time at the stop, as nothing else is known.
  final List<int> plannedArrival, plannedDeparture, arrival, departure;

  /// The source follows this trip now.
  final bool live;

  /// How it moves, under the number [run] that the app gave it.
  RunMotion motion(Run run) {
    Float64List real(List<int> times) => Float64List.fromList([for (final t in times) t.toDouble()]);
    Int32List late(List<int> real, List<int> planned) =>
        Int32List.fromList([for (var i = 0; i < real.length; i++) real[i] - planned[i]]);
    return RunMotion.at(
      run,
      way,
      real(arrival),
      real(departure),
      live: live
          ? RunLive(late(arrival, plannedArrival), late(departure, plannedDeparture), Uint8List(stops.length))
          : null,
    );
  }
}

class _Link {
  _Link(this.from, this.to, this.leaves, this.arrives, this.plannedLeave, this.plannedArrive, this.way);

  final OnlineStop from, to;
  final int leaves, arrives, plannedLeave, plannedArrive;
  final List<Point> way;
}

/// Reads the answer to [trafficPath].
List<OnlineRun> readTraffic(List<dynamic> answer) {
  final links = <String, List<_Link>>{}, heads = <String, (OnlineLine, bool)>{};
  final seen = <(String, int), List<(String, OnlineStop, OnlineStop)>>{};
  for (final s in answer.whereType<Map<String, dynamic>>()) {
    if (s case {
      'trips': [{'tripId': final String id, 'displayName': final String name}, ...],
      'from': final Map<String, dynamic> from,
      'to': final Map<String, dynamic> to,
      'polyline': final String line,
    }) {
      final leaves = timeOf(s['departure']), arrives = timeOf(s['arrival']);
      if (leaves == null || arrives == null) continue;
      final planned = timeOf(s['scheduledDeparture']) ?? leaves;
      final a = _stop(from), b = _stop(to);
      // Two sources list some trips twice, with stops that lie a little apart.
      // "RE1 (19677)": the number of the train is for its panel.
      final short = name.replaceFirst(RegExp(r' \(\d+\)$'), '');
      final alike = seen[(short.replaceAll(' ', ''), planned)] ??= [];
      if (alike.any(
        (o) => o.$1 != id && distance(o.$2.lat, o.$2.lon, a.lat, a.lon) < 250 && _isSameWay(o.$2, o.$3, b),
      )) {
        continue;
      }
      alike.add((id, a, b));
      final way = readPolyline(line);
      (links[id] ??= []).add(
        _Link(
          a,
          b,
          leaves,
          math.max(leaves, arrives),
          planned,
          timeOf(s['scheduledArrival']) ?? arrives,
          way.length < 2 ? [(a.lat, a.lon), (b.lat, b.lon)] : way,
        ),
      );
      heads[id] ??= (
        OnlineLine(
          short,
          modeOf(s['mode'] as String? ?? ''),
          int.tryParse(s['routeColor'] as String? ?? '', radix: 16),
        ),
        s['realTime'] == true,
      );
    }
  }
  final out = <OnlineRun>[];
  for (final MapEntry(key: id, value: all) in links.entries) {
    all.sort((a, b) => a.plannedLeave != b.plannedLeave ? a.plannedLeave - b.plannedLeave : a.leaves - b.leaves);
    var part = 0;
    for (var i = 0; i < all.length;) {
      var end = i + 1;
      while (end < all.length &&
          distance(all[end - 1].to.lat, all[end - 1].to.lon, all[end].from.lat, all[end].from.lon) < 200) {
        end++;
      }
      out.add(_run(id, part++, heads[id]!, all.sublist(i, end)));
      i = end;
    }
  }
  return out;
}

OnlineRun _run(String id, int part, (OnlineLine, bool) head, List<_Link> links) {
  final first = links.first, last = links.last;
  final arrival = [first.leaves, for (final l in links) l.arrives];
  final departure = [for (final l in links) l.leaves, last.arrives];
  // Times may not run backwards, whatever the source says.
  for (var i = 1; i < arrival.length; i++) {
    arrival[i] = math.max(arrival[i], departure[i - 1]);
    departure[i] = math.max(departure[i], arrival[i]);
  }
  return OnlineRun(
    id,
    part,
    head.$1,
    [first.from, for (final l in links) l.to],
    RouteWay.of([for (final l in links) l.way]),
    [first.plannedLeave, for (final l in links) l.plannedArrive],
    [for (final l in links) l.plannedLeave, last.plannedArrive],
    arrival,
    departure,
    live: head.$2,
  );
}

/// Whether [b] and [c] lie in the same direction from [a]. One source may leave out a stop.
bool _isSameWay(OnlineStop a, OnlineStop b, OnlineStop c) {
  final wide = math.cos(a.lat * math.pi / 180);
  final (bx, by) = ((b.lon - a.lon) * wide, b.lat - a.lat);
  final (cx, cy) = ((c.lon - a.lon) * wide, c.lat - a.lat);
  return bx * cx + by * cy > .8 * math.sqrt((bx * bx + by * by) * (cx * cx + cy * cy));
}

OnlineStop _stop(Map<String, dynamic> p) =>
    OnlineStop(p['name'] as String? ?? '', (p['lat'] as num).toDouble(), (p['lon'] as num).toDouble());

/// Unpacks a line of points as the source writes it.
List<Point> readPolyline(String line, {int precision = 5}) {
  final out = <Point>[], size = math.pow(10, precision);
  var at = 0, lat = 0, lon = 0;
  int next() {
    var v = 0, shift = 0, c = 32;
    while (c >= 32 && at < line.length) {
      c = line.codeUnitAt(at++) - 63;
      v |= (c & 31) << shift;
      shift += 5;
    }
    return v.isEven ? v >> 1 : -(v >> 1) - 1;
  }

  while (at < line.length) {
    lat += next();
    lon += next();
    out.add((lat / size, lon / size));
  }
  return out;
}

/// A place where vehicles stop, put together from all its platforms.
class OnlinePlatforms {
  OnlinePlatforms._(this.name, this.lat, this.lon, this.modes, this.weight, this.count);

  final String name;
  final double lat, lon;
  final Set<Mode> modes;

  /// How much the place matters in the network, from 0 to 1.
  final double weight;

  /// Platforms and stops of it.
  final int count;
}

/// Reads the answer to [stopsPath], the important places first.
List<OnlinePlatforms> readStops(List<dynamic> answer) {
  final groups = <String, List<Map<String, dynamic>>>{};
  for (final p in answer.whereType<Map<String, dynamic>>()) {
    if (p['name'] case final String name when name.isNotEmpty) (groups[name] ??= []).add(p);
  }
  final all = <OnlinePlatforms>[];
  for (final MapEntry(key: name, value: some) in groups.entries) {
    // The same name can stand for places in two towns.
    while (some.isNotEmpty) {
      final a = _stop(some.first);
      final here = [
        for (final p in some)
          if (_stop(p) case final b when distance(a.lat, a.lon, b.lat, b.lon) < 600) p,
      ];
      some.removeWhere(here.contains);
      double middle(String key) => here.fold(0.0, (sum, p) => sum + (p[key] as num)) / here.length;
      all.add(
        OnlinePlatforms._(
          name,
          middle('lat'),
          middle('lon'),
          {
            for (final p in here)
              for (final m in p['modes'] as List<dynamic>? ?? const []) modeOf(m as String),
          },
          here.fold(0.0, (most, p) => math.max(most, (p['importance'] as num? ?? 0).toDouble())),
          here.length,
        ),
      );
    }
  }
  all.sort((a, b) => a.weight != b.weight ? b.weight.compareTo(a.weight) : b.count - a.count);
  // Several sources know a place under several names: the one with the most platforms stays.
  final out = <OnlinePlatforms>[];
  for (final p in all..sort((a, b) => b.count - a.count)) {
    // The trains of one company often have a point of their own in a large station.
    final near = p.modes.length == 1 && p.modes.first == Mode.longDistance ? 250 : 70;
    if (!out.any((o) => distance(o.lat, o.lon, p.lat, p.lon) < near)) out.add(p);
  }
  return out..sort((a, b) => b.weight.compareTo(a.weight));
}

/// A whole trip that only the source knows.
class OnlineWhole {
  OnlineWhole(
    this.id,
    this.name,
    this.line,
    this.headsign,
    this.calls,
    this.way, {
    required this.live,
    required this.cancelled,
  });

  /// The trip as the source calls it.
  final String id;

  /// "RE1 (19677)", where the [line] is only "RE1".
  final String name;
  final OnlineLine line;
  final String headsign;
  final List<OnlineCall> calls;
  final List<Point> way;
  final bool live, cancelled;
}

/// Reads the answer to [tripPath] without a timetable. Null when it holds no trip.
OnlineWhole? readWhole(Map<String, dynamic> answer, String id) {
  final leg = (answer['legs'] as List<dynamic>? ?? const []).firstOrNull;
  if (leg is! Map<String, dynamic>) return null;
  final live = leg['realTime'] == true, off = leg['cancelled'] == true;
  final calls = readCalls(leg);
  final line = leg['legGeometry'] as Map<String, dynamic>?;
  final way = line == null
      ? const <Point>[]
      : readPolyline(line['points'] as String? ?? '', precision: line['precision'] as int? ?? 6);
  final name = leg['displayName'] as String? ?? leg['routeShortName'] as String? ?? '?';
  return OnlineWhole(
    id,
    name,
    OnlineLine(
      name.replaceFirst(RegExp(r' \(\d+\)$'), ''),
      modeOf(leg['mode'] as String? ?? ''),
      int.tryParse(leg['routeColor'] as String? ?? '', radix: 16),
      leg['agencyName'] as String? ?? '',
    ),
    leg['headsign'] as String? ?? calls.last.place,
    calls,
    way.length < 2 ? [for (final c in calls) (c.lat, c.lon)] : way,
    live: live,
    cancelled: off,
  );
}

/// The reverse of [readPolyline].
String writePolyline(List<Point> way, {int precision = 5}) {
  final out = StringBuffer(), one = math.pow(10, precision);
  void number(int n) {
    var v = n < 0 ? ~(n << 1) : n << 1;
    while (v >= 32) {
      out.writeCharCode((v & 31 | 32) + 63);
      v >>= 5;
    }
    out.writeCharCode(v + 63);
  }

  var y = 0, x = 0;
  for (final (lat, lon) in way) {
    final a = (lat * one).round(), b = (lon * one).round();
    number(a - y);
    number(b - x);
    (y, x) = (a, b);
  }
  return out.toString();
}
