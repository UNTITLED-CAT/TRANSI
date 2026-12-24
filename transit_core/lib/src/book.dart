import 'dart:convert';
import 'dart:math' as math;

import 'journey.dart';
import 'position.dart';
import 'timetable.dart';
import 'traffic.dart';
import 'transitous.dart';
import 'zone.dart';

/// One trip that was found online, as it is kept for a journey.
class BookTrip {
  BookTrip._(this.id, this.line, this.headsign, this.calls, {this.way = const [], this.isWhole = false});

  factory BookTrip._fromJson(Map<String, dynamic> j) => BookTrip._(
    j['id'] as String,
    OnlineLine(j['line'] as String, Mode.values.byName(j['mode'] as String), j['colour'] as int?, j['by'] as String),
    j['to'] as String,
    [
      for (final c in j['calls'] as List<dynamic>)
        if (c case [
          final String id,
          final String station,
          final String name,
          final num y,
          final num x,
          final int a,
          final int d,
        ])
          BookCall(id, station, name, y.toDouble(), x.toDouble(), a, d),
    ],
    way: readPolyline(j['way'] as String? ?? ''),
    isWhole: j['whole'] == true,
  );

  /// As the source calls it.
  final String id;
  final OnlineLine line;
  final String headsign;
  final List<BookCall> calls;

  /// Where it runs, when that is known. Else it goes straight from stop to stop.
  final List<Point> way;

  /// All its stops are there, not only those of one way.
  final bool isWhole;

  Map<String, Object> _toJson() => {
    'id': id,
    'line': line.name,
    'mode': line.kind.name,
    'colour': ?line.colour,
    'by': line.operator,
    'to': headsign,
    'calls': [
      for (final c in calls) [c.id, c.station, c.name, c.lat, c.lon, c.arrival, c.departure],
    ],
    if (way.isNotEmpty) 'way': writePolyline(way),
    if (isWhole) 'whole': true,
  };
}

/// A stop of a trip in the book, with planned times.
class BookCall {
  const BookCall(this.id, this.station, this.name, this.lat, this.lon, this.arrival, this.departure);

  factory BookCall._of(OnlineCall c) {
    final a = c.plannedArrival ?? c.arrival, d = c.plannedDeparture ?? c.departure;
    final id = c.stopId.isEmpty ? '${c.place} ${c.lat} ${c.lon}' : c.stopId;
    return BookCall(id, c.stationId.isEmpty ? id : c.stationId, c.place, c.lat, c.lon, a ?? d ?? 0, d ?? a ?? 0);
  }

  final String id, station, name;
  final double lat, lon;
  final int arrival, departure;

  bool _isSame(BookCall o) =>
      arrival <= o.departure &&
      o.arrival <= departure &&
      (id == o.id || station == o.station || distance(lat, lon, o.lat, o.lon) < 300);
}

/// The trips that matter for one journey: its own, and those that lead on when a change fails. They
/// come from the internet while there is some. Together they are a small timetable, with which the
/// phone can follow the journey as if it lay in its own region, also without internet.
///
/// Trips are only ever added, so a run keeps its number.
class TripBook {
  /// For a journey that begins around [time].
  TripBook(int time) : this._(DateTime.parse(_date(time)).subtract(const Duration(days: 1)));

  TripBook._(this.firstDay);

  factory TripBook.fromJson(Map<String, dynamic> j) {
    final out = TripBook._(DateTime.parse(j['firstDay'] as String))..version = j['version'] as int;
    for (final t in j['trips'] as List<dynamic>) {
      final trip = BookTrip._fromJson(t as Map<String, dynamic>);
      out._at[trip.id] = out.trips.length;
      out.trips.add(trip);
    }
    for (final w in j['walks'] as List<dynamic>) {
      if (w case [final String a, final String b, final int seconds]) out._walks[(a, b)] = seconds;
    }
    return out;
  }

  static String _date(int time) {
    // A trip that starts before midnight can belong to the day before: that is covered as well.
    final d = DateTime.fromMillisecondsSinceEpoch(time * 1000, isUtc: true);
    return '${d.toIso8601String().substring(0, 10)}T00:00:00Z';
  }

  static const _days = 4;
  final DateTime firstDay;
  final trips = <BookTrip>[];
  final _at = <String, int>{};

  /// Seconds on foot from one stop to another, as the source knows them.
  final _walks = <(String, String), int>{};

  /// Grows with every change.
  int version = 0;

  Map<String, Object> toJson() => {
    'firstDay': firstDay.toIso8601String(),
    'version': version,
    'trips': [for (final t in trips) t._toJson()],
    'walks': [
      for (final MapEntry(key: (a, b), value: s) in _walks.entries) [a, b, s],
    ],
  };

  String encode() => jsonEncode(toJson());

  BookTrip? operator [](String id) => switch (_at[id]) {
    final i? => trips[i],
    null => null,
  };

  /// What was said about the rides when their ways were found, and when that was. It grows old, so it
  /// is not kept in the file.
  final heard = <String, OnlineRide>{};
  int heardAt = 0;

  /// Takes in all rides of a way that was found, at [now] if its delays count.
  void addWay(OnlineJourney j, [int now = 0]) {
    if (now > 0) heardAt = now;
    for (final r in j.rides) {
      if (now > 0) heard[r.ride.tripId] = r;
      _add(BookTrip._(r.ride.tripId, r.line, r.ride.headsign, [for (final c in r.calls) BookCall._of(c)]));
    }
    for (var i = 1; i < j.rides.length; i++) {
      final a = BookCall._of(j.rides[i - 1].to), b = BookCall._of(j.rides[i].from);
      if (a.id == b.id) continue;
      final walk = math.max(Timetable.sameStop, j.way.walkTo(i));
      if (_walks[(a.id, b.id)] == walk) continue;
      _walks[(a.id, b.id)] = walk;
      _changed();
    }
  }

  /// Takes in a trip with all its stops and its way.
  void addWhole(OnlineWhole t) =>
      _add(BookTrip._(t.id, t.line, t.headsign, [for (final c in t.calls) BookCall._of(c)], way: t.way, isWhole: true));

  void _add(BookTrip t) {
    if (t.calls.length < 2 || _day(t) == null) return;
    final at = _at[t.id];
    if (at == null) {
      _at[t.id] = trips.length;
      trips.add(t);
      return _changed();
    }
    final old = trips[at];
    if (old.isWhole) return;
    if (t.isWhole) {
      trips[at] = t;
      return _changed();
    }
    // Two ways can use different parts of one trip.
    final more = [
      for (final c in t.calls)
        if (!old.calls.any(c._isSame)) c,
    ];
    if (more.isEmpty) return;
    trips[at] = BookTrip._(
      old.id,
      old.line,
      old.headsign,
      [...old.calls, ...more]
        ..sort((a, b) => a.departure != b.departure ? a.departure - b.departure : a.arrival - b.arrival),
    );
    _changed();
  }

  void _changed() {
    version++;
    _table = null;
    _ways.clear();
  }

  /// The day of the table on which a trip runs.
  int? _day(BookTrip t) {
    for (var i = _days - 1; i >= 0; i--) {
      final start = serviceDayStart(firstDay.add(Duration(days: i)));
      if (start <= t.calls.first.departure) return t.calls.first.departure < start + 90000 ? i : null;
    }
    return null;
  }

  Timetable? _table;

  /// All trips as a timetable. A new one after every change.
  Timetable get table => _table ??= () {
    final stops = <String, int>{}, stations = <String, int>{};
    final out = <TableStop>[];
    int stop(BookCall c) => stops[c.id] ??= () {
      out.add((id: c.id, name: c.name, station: stations[c.station] ??= stations.length, lat: c.lat, lon: c.lon));
      return out.length - 1;
    }();
    final all = <TableTrip>[
      for (final t in trips)
        (
          id: t.id,
          line: t.line,
          headsign: t.headsign,
          day: _day(t)!,
          stops: [for (final c in t.calls) stop(c)],
          arrivals: [for (final c in t.calls) c.arrival],
          departures: [for (final c in t.calls) c.departure],
        ),
    ];
    return Timetable.of(
      firstDay: firstDay,
      days: _days,
      source: 'Transitous',
      stops: out,
      trips: all,
      walks: {
        for (final MapEntry(key: (a, b), value: s) in _walks.entries)
          if ((stops[a], stops[b]) case (final a?, final b?)) (a, b): s,
      },
    );
  }();

  /// The same way made of the trips in the book, so that it can be followed. Null when one is missing.
  Journey? bind(OnlineJourney j) {
    var i = 0;
    final legs = <Leg>[];
    for (final l in j.way.legs) {
      if (l is! Ride) {
        legs.add(l);
        continue;
      }
      final r = j.rides[i++], at = _at[l.tripId];
      if (at == null) return null;
      final calls = trips[at].calls, a = BookCall._of(r.from), b = BookCall._of(r.to);
      final board = calls.indexWhere(a._isSame), alight = calls.lastIndexWhere(b._isSame);
      if (board < 0 || alight <= board) return null;
      legs.add(Ride.of(table, runOf(l.tripId)!, board, alight, departure: r.departure, arrival: r.arrival));
    }
    return Journey(legs, j.way.departure, j.way.arrival, spare: j.way.spare);
  }

  Run? runOf(String id) => switch (_at[id]) {
    final i? => i << 6 | _day(trips[i])!,
    null => null,
  };

  final _ways = <int, RouteWay>{};

  /// Where a run goes, with its stops.
  RouteWay wayOf(Run run) => _ways[run >> 6] ??= () {
    final t = trips[run >> 6];
    return RouteWay.of(cutWay(t.way, [for (final c in t.calls) (c.lat, c.lon)]));
  }();

  /// The way of a run between two of its stops.
  List<Point> along(Run run, int from, int to) {
    final w = wayOf(run);
    return w.part(w.stops[from], w.stops[to]);
  }
}

/// Cuts a drawn way at the [stops] on it, one piece for each stop but the last. Straight lines where
/// the way does not come near.
List<List<Point>> cutWay(List<Point> way, List<Point> stops) {
  // The nearest point after the last stop, but not one of a later pass.
  int near(Point stop, int from) {
    var best = -1, least = 250.0;
    for (var i = from; i < way.length; i++) {
      final d = distance(stop.$1, stop.$2, way[i].$1, way[i].$2);
      if (d < least) (best, least) = (i, d);
      if (best >= 0 && d > least + 600) break;
    }
    return best;
  }

  final at = <int>[];
  var from = 0;
  for (final s in stops) {
    final i = near(s, from);
    at.add(i);
    if (i >= 0) from = i;
  }
  return [
    for (var i = 0; i + 1 < stops.length; i++)
      if (at[i] >= 0 && at[i + 1] > at[i]) way.sublist(at[i], at[i + 1] + 1) else [stops[i], stops[i + 1]],
  ];
}
