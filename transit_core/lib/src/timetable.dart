import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'zone.dart';

/// Kinds of transport, as a traveller tells them apart in a filter.
enum Mode {
  tram,
  subway,

  /// S-Bahn. In Karlsruhe these lines also run as trams through the city.
  suburban,

  /// RE, RB, MEX and the like. The Deutschlandticket is valid.
  regional,

  /// ICE, IC, EC, night trains, TGV, Flixtrain, and coaches between cities. The Deutschlandticket is not valid.
  longDistance,
  bus,
  ferry,
  other;

  bool get isRail => this == suburban || this == regional || this == longDistance;
}

class Line {
  Line(this.name, this.type, this.operator);

  final String name;

  /// GTFS route type.
  final int type;
  final String operator;

  late final Mode mode = switch (type) {
    0 || 900 => Mode.tram,
    1 || 400 || 401 || 402 => Mode.subway,
    109 => Mode.suburban,
    2 || >= 100 && < 200 => _train(),
    >= 200 && < 300 => Mode.longDistance,
    3 || >= 700 && < 800 => operator.contains('Flix') ? Mode.longDistance : Mode.bus,
    4 || 1000 || 1200 => Mode.ferry,
    _ => Mode.other,
  };

  static final _long = RegExp(r'^(ICE|IC|ECE|EC|EN|NJ|RJX|RJ|TGV|THA|EST|FLX|D)(?![A-Za-z])');
  static final _suburban = RegExp(r'^S ?\d');

  Mode _train() {
    if (_suburban.hasMatch(name)) return Mode.suburban;
    final far = _long.hasMatch(name) || const ['Fernverkehr', 'Flixtrain', 'ÖBB', 'SNCF'].any(operator.contains);
    return far ? Mode.longDistance : Mode.regional;
  }
}

/// Trips that serve the same stops in the same order.
class Pattern {
  Pattern(this.line, this.headsign, this.stops, this.flags, this.sequence);

  final Line line;
  final String headsign;
  final Int32List stops;

  /// Bit 0: no boarding here. Bit 1: no alighting here.
  final Uint8List flags;

  /// GTFS stop_sequence of each stop. Live data refers to it.
  final Int32List sequence;

  int get length => stops.length;
  bool canBoard(int pos) => flags[pos] & 1 == 0;
  bool canAlight(int pos) => flags[pos] & 2 == 0;
}

/// One trip on one day, packed into a number: trip * 64 + day.
typedef Run = int;

/// A stop for [Timetable.of]. Stops with one [station] number belong together.
typedef TableStop = ({String id, String name, int station, double lat, double lon});

/// A trip for [Timetable.of], with its times in seconds since 1970.
typedef TableTrip = ({
  String id,
  Line line,
  String headsign,
  int day,
  List<int> stops,
  List<int> arrivals,
  List<int> departures,
});

/// The offline timetable of one region, read from a pack made by server/build_pack.py.
class Timetable {
  Timetable._(
    this.firstDay,
    this.days,
    this.source,
    this.credit,
    this.stopNames,
    this.stopIds,
    this.stopParent,
    this.lat,
    this.lon,
    this.lines,
    this.patterns,
    this._profiles,
    this._masks,
    this._tripPattern,
    this._tripStart,
    this._tripProfile,
    this._tripMask,
    this.tripIds, [
    this._walks = const {},
  ]);

  /// Reads an unpacked (gunzipped) pack.
  factory Timetable.read(Uint8List bytes) {
    final r = _Reader(bytes);
    final head = jsonDecode(r.text()) as Map<String, dynamic>;
    if (head['format'] != 1) throw FormatException('Unknown timetable format ${head['format']}');
    final strings = [for (var i = r.varint(); i > 0; i--) r.text()];
    final ns = r.varint();
    final names = <String>[], ids = <String>[];
    final parent = Int32List(ns), lat = Float64List(ns), lon = Float64List(ns);
    var y = 0, x = 0;
    for (var i = 0; i < ns; i++) {
      names.add(strings[r.varint()]);
      parent[i] = r.varint();
      lat[i] = (y += r.signed()) / 1e5;
      lon[i] = (x += r.signed()) / 1e5;
      ids.add(r.text());
    }
    final lines = [for (var i = r.varint(); i > 0; i--) Line(strings[r.varint()], r.varint(), strings[r.varint()])];
    final patterns = [for (var i = r.varint(); i > 0; i--) _pattern(r, lines, strings)];
    final profiles = [for (var i = r.varint(); i > 0; i--) _signedList(r)];
    final masks = [for (var i = r.varint(); i > 0; i--) r.varint()];
    final nt = r.varint();
    final tp = Int32List(nt), ts = Int32List(nt), tf = Int32List(nt), tm = Int32List(nt);
    final tripIds = <String>[];
    var p = 0, t = 0;
    for (var i = 0; i < nt; i++) {
      final step = r.varint();
      if (step != 0) t = 0;
      tp[i] = p += step;
      ts[i] = t += r.signed();
      tf[i] = r.varint();
      tm[i] = r.varint();
      tripIds.add(r.text());
    }
    if (!r.atEnd) throw const FormatException('The timetable pack has extra bytes at its end');
    final day = DateTime.parse('${head['firstDay']}T00:00:00Z');
    return Timetable._(
      day,
      head['days'] as int,
      head['source'] as String,
      head['credit'] as String,
      names,
      ids,
      parent,
      lat,
      lon,
      lines,
      patterns,
      profiles,
      masks,
      tp,
      ts,
      tf,
      tm,
      tripIds,
    );
  }

  /// Makes a small timetable of single trips, each on one day. They keep their order: run number
  /// [i] << 6 | day is trip [i]. [walks] are seconds on foot between stops where they are known.
  factory Timetable.of({
    required DateTime firstDay,
    required int days,
    required String source,
    required List<TableStop> stops,
    required List<TableTrip> trips,
    Map<(int, int), int> walks = const {},
  }) {
    int start(TableTrip t) => serviceDayStart(firstDay.add(Duration(days: t.day)));
    final n = trips.length;
    return Timetable._(
      firstDay,
      days,
      source,
      '',
      [for (final s in stops) s.name],
      [for (final s in stops) s.id],
      Int32List.fromList([for (final s in stops) s.station]),
      Float64List.fromList([for (final s in stops) s.lat]),
      Float64List.fromList([for (final s in stops) s.lon]),
      [for (final t in trips) t.line],
      [
        for (final t in trips)
          Pattern(
            t.line,
            t.headsign,
            Int32List.fromList(t.stops),
            Uint8List(t.stops.length),
            Int32List.fromList([for (var i = 0; i < t.stops.length; i++) i]),
          ),
      ],
      [
        for (final t in trips)
          Int32List.fromList([
            for (var i = 1; i < t.stops.length; i++) ...[
              t.arrivals[i] - t.departures[i - 1],
              t.departures[i] - t.arrivals[i],
            ],
          ]),
      ],
      [for (var d = 0; d < days; d++) 1 << d],
      Int32List.fromList([for (var i = 0; i < n; i++) i]),
      Int32List.fromList([for (final t in trips) t.departures.first - start(t)]),
      Int32List.fromList([for (var i = 0; i < n; i++) i]),
      Int32List.fromList([for (final t in trips) t.day]),
      [for (final t in trips) t.id],
      walks,
    );
  }

  /// Puts more packs of the same source behind [base], such as those of the towns around. Trips and
  /// stops of [base] keep their numbers, so whatever holds such a number can go on with the result.
  /// With it come the numbers that the stops of each of [more] have now.
  static (Timetable, List<Int32List>) join(Timetable base, List<Timetable> more) {
    final names = [...base.stopNames], ids = [...base.stopIds];
    final parent = [...base.stopParent], lat = [...base.lat], lon = [...base.lon];
    final stopOf = {for (final (i, id) in ids.indexed) id: i};
    var parents = parent.fold(0, math.max) + 1;
    (String, int, String) key(Line l) => (l.name, l.type, l.operator);
    final lines = [...base.lines], lineOf = {for (final l in base.lines) key(l): l};
    final patterns = [...base.patterns], profiles = [...base._profiles], masks = [...base._masks];
    final maskOf = {for (final (i, m) in masks.indexed) m: i};
    final tp = [...base._tripPattern], ts = [...base._tripStart], tf = [...base._tripProfile], tm = [...base._tripMask];
    final trips = [...base.tripIds], seen = {...base.tripIds}, moved = <Int32List>[];
    for (final t in more) {
      if (t.source != base.source) throw FormatException('Packs of two timetables: ${t.source}');
      final later = t.firstDay.difference(base.firstDay).inDays, all = (1 << base.days) - 1;
      // Stops, and which of them are one station.
      final stops = Int32List(t.stopCount), station = <int, int>{};
      for (var s = 0; s < t.stopCount; s++) {
        if (stopOf[t.stopIds[s]] case final own?) station[t.stopParent[s]] = parent[own];
      }
      for (var s = 0; s < t.stopCount; s++) {
        stops[s] = stopOf[t.stopIds[s]] ??= () {
          names.add(t.stopNames[s]);
          ids.add(t.stopIds[s]);
          parent.add(station[t.stopParent[s]] ??= parents++);
          lat.add(t.lat[s]);
          lon.add(t.lon[s]);
          return ids.length - 1;
        }();
      }
      moved.add(stops);
      final profileOf = <int, int>{};
      for (var p = 0; p < t.patterns.length; p++) {
        final old = t.patterns[p];
        var used = false;
        for (var i = t.firstTrip[p]; i < t.firstTrip[p + 1]; i++) {
          final m = t._masks[t._tripMask[i]], mask = (later >= 0 ? m << later : m >> -later) & all;
          if (mask == 0 || !seen.add(t.tripIds[i])) continue;
          if (!used) {
            used = true;
            final line = lineOf[key(old.line)] ??= () {
              lines.add(old.line);
              return old.line;
            }();
            final there = Int32List.fromList([for (final s in old.stops) stops[s]]);
            patterns.add(Pattern(line, old.headsign, there, old.flags, old.sequence));
          }
          tp.add(patterns.length - 1);
          ts.add(t._tripStart[i]);
          tf.add(
            profileOf[t._tripProfile[i]] ??= () {
              profiles.add(t._profiles[t._tripProfile[i]]);
              return profiles.length - 1;
            }(),
          );
          tm.add(
            maskOf[mask] ??= () {
              masks.add(mask);
              return masks.length - 1;
            }(),
          );
          trips.add(t.tripIds[i]);
        }
      }
    }
    final whole = Timetable._(
      base.firstDay,
      base.days,
      base.source,
      base.credit,
      names,
      ids,
      Int32List.fromList(parent),
      Float64List.fromList(lat),
      Float64List.fromList(lon),
      lines,
      patterns,
      profiles,
      masks,
      Int32List.fromList(tp),
      Int32List.fromList(ts),
      Int32List.fromList(tf),
      Int32List.fromList(tm),
      trips,
    );
    return (whole, moved);
  }

  final DateTime firstDay;
  final int days;
  final String source, credit;
  final List<String> stopNames, stopIds;
  final Int32List stopParent;
  final Float64List lat, lon;
  final List<Line> lines;
  final List<Pattern> patterns;
  final List<Int32List> _profiles;
  final List<int> _masks;
  final Int32List _tripPattern, _tripStart, _tripProfile, _tripMask;
  final List<String> tripIds;

  /// Seconds on foot from stop to stop where the source tells them. Else they are guessed.
  final Map<(int, int), int> _walks;

  late final List<int> _dayStart = [for (var i = 0; i < days; i++) serviceDayStart(firstDay.add(Duration(days: i)))];

  /// Trips of pattern p are firstTrip[p] up to firstTrip[p + 1].
  late final Int32List firstTrip = () {
    final out = Int32List(patterns.length + 1);
    for (final p in _tripPattern) {
      out[p + 1]++;
    }
    for (var p = 0; p < patterns.length; p++) {
      out[p + 1] += out[p];
    }
    return out;
  }();
  late final Map<String, int> tripByIds = {for (var i = 0; i < tripIds.length; i++) tripIds[i]: i};

  /// For each stop: the patterns that call there and the position in each.
  late final List<List<(int, int)>> calls = () {
    final out = List.generate(stopIds.length, (_) => <(int, int)>[]);
    for (var p = 0; p < patterns.length; p++) {
      final s = patterns[p].stops;
      for (var i = 0; i < s.length; i++) {
        out[s[i]].add((p, i));
      }
    }
    return out;
  }();

  /// For each stop: other stops within walking distance and the seconds needed.
  late final List<List<(int, int)>> footpaths = _footpaths();

  /// Works out at once what is otherwise worked out when it is first needed. That takes a moment.
  void prepare() => (_dayStart, firstTrip, tripByIds, calls, footpaths, _railStops);

  int get stopCount => stopIds.length;

  Pattern patternOf(Run run) => patterns[_tripPattern[run >> 6]];
  int patternIndexOf(Run run) => _tripPattern[run >> 6];
  String tripIdOf(Run run) => tripIds[run >> 6];
  int dayOf(Run run) => run & 63;
  DateTime dateOf(Run run) => firstDay.add(Duration(days: run & 63));
  bool runsOn(int trip, int day) => day >= 0 && day < days && _masks[_tripMask[trip]] >> day & 1 == 1;

  /// Index of a service day given as "20261224", or -1 if the pack does not cover it.
  int dayIndex(String yyyymmdd) {
    if (yyyymmdd.length != 8) return -1;
    final d = DateTime.tryParse('${yyyymmdd}T00:00:00Z');
    final i = d == null ? -1 : d.difference(firstDay).inDays;
    return i >= 0 && i < days ? i : -1;
  }

  int dayStart(int day) => _dayStart[day];
  int startOf(Run run) => _dayStart[run & 63] + _tripStart[run >> 6];

  /// Writes the planned times of a run. arr[at] and dep[at] belong to its first stop.
  void plannedTimes(Run run, Int32List arr, Int32List dep, [int at = 0, int base = 0]) {
    final steps = _profiles[_tripProfile[run >> 6]];
    var t = startOf(run) - base;
    arr[at] = dep[at] = t;
    for (var i = 0, k = at + 1; i < steps.length; i += 2, k++) {
      arr[k] = t += steps[i];
      dep[k] = t += steps[i + 1];
    }
  }

  /// First and last second covered by the pack.
  (int, int) get validity => (_dayStart[1], _dayStart.last + 86400);

  static const _walkRadius = 400.0;

  List<List<(int, int)>> _footpaths() {
    const cell = 0.005; // about 550 m north to south and 365 m west to east
    final grid = <(int, int), List<int>>{};
    (int, int) key(int s) => ((lat[s] / cell).floor(), (lon[s] / cell).floor());
    for (var s = 0; s < stopCount; s++) {
      (grid[key(s)] ??= []).add(s);
    }
    final paths = List.generate(stopCount, (s) {
      final (y, x) = key(s);
      final out = <(int, int)>[];
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -2; dx <= 2; dx++) {
          for (final o in grid[(y + dy, x + dx)] ?? const <int>[]) {
            if (o == s) continue;
            final d = distance(lat[s], lon[s], lat[o], lon[o]);
            if (_walks.containsKey((s, o))) continue;
            if (d <= _walkRadius || stopParent[o] == stopParent[s]) out.add((o, _changeTime(s, o, d)));
          }
        }
      }
      return out;
    });
    _walks.forEach((pair, seconds) => paths[pair.$1].add((pair.$2, seconds)));
    return paths;
  }

  bool _isRail(int stop) => _railStops[stop] == 1;
  late final Uint8List _railStops = () {
    final out = Uint8List(stopCount);
    for (var s = 0; s < stopCount; s++) {
      if (calls[s].any((c) => patterns[c.$1].line.mode.isRail)) out[s] = 1;
    }
    return out;
  }();

  /// Changing at one and the same stop.
  static const sameStop = 60;

  /// The source has no platform numbers, so changes at stations get a cautious minimum.
  int _changeTime(int a, int b, double metres) {
    final walk = 60 + walkTime(metres);
    final least = _isRail(a) && _isRail(b) ? 240 : (_isRail(a) || _isRail(b) ? 180 : 90);
    return math.max(walk, least);
  }
}

/// Seconds on foot: streets are about 1.3 times longer than the straight line.
int walkTime(double metres) => (metres * 1.3 / 1.25).round();

/// Metres between two points.
double distance(double lat1, double lon1, double lat2, double lon2) {
  const rad = math.pi / 180;
  final a = math.sin((lat2 - lat1) * rad / 2), b = math.sin((lon2 - lon1) * rad / 2);
  return 12742000 * math.asin(math.sqrt(a * a + math.cos(lat1 * rad) * math.cos(lat2 * rad) * b * b));
}

Pattern _pattern(_Reader r, List<Line> lines, List<String> strings) {
  final line = lines[r.varint()], head = strings[r.varint()], n = r.varint();
  final stops = Int32List(n), flags = Uint8List(n), seq = Int32List(n);
  var s = 0, q = 0;
  for (var i = 0; i < n; i++) {
    stops[i] = s += r.signed();
  }
  for (var i = 0; i < n; i++) {
    final v = r.varint();
    flags[i] = v & 3;
    seq[i] = q += v >> 2;
  }
  return Pattern(line, head, stops, flags, seq);
}

Int32List _signedList(_Reader r) {
  final out = Int32List(r.varint());
  for (var i = 0; i < out.length; i++) {
    out[i] = r.signed();
  }
  return out;
}

class _Reader {
  _Reader(this._b);

  final Uint8List _b;
  int _i = 0;

  bool get atEnd => _i == _b.length;

  int varint() {
    var out = 0, shift = 0;
    while (true) {
      final b = _b[_i++];
      out |= (b & 127) << shift;
      if (b < 128) return out;
      shift += 7;
    }
  }

  int signed() {
    final v = varint();
    return v.isEven ? v >> 1 : -(v >> 1) - 1;
  }

  String text() {
    final n = varint();
    return utf8.decode(Uint8List.sublistView(_b, _i, _i += n));
  }
}
