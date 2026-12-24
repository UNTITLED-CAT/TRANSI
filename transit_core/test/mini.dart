import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

/// Writes small timetables for tests, in the format of server/build_pack.py.
class Mini {
  Mini(this.stops);

  /// Name to position.
  final Map<String, (double, double)> stops;
  final _lines = <String>[];
  final _types = <int>[];
  final _trips = <(int, List<int>, int, List<int>, String)>[];

  /// A trip on the first day (the pack's day 1). Times are "08:00", or "08:00/08:02" for a stay.
  void trip(String id, String line, Map<String, String> calls, {int type = 0}) {
    if (!_lines.contains(line)) {
      _lines.add(line);
      _types.add(type);
    }
    final names = stops.keys.toList();
    final arr = <int>[], dep = <int>[];
    for (final c in calls.values) {
      final p = [for (final t in c.split('/')) int.parse(t.split(':')[0]) * 3600 + int.parse(t.split(':')[1]) * 60];
      arr.add(p.first);
      dep.add(p.last);
    }
    _trips.add((
      _lines.indexOf(line),
      [for (final n in calls.keys) names.indexOf(n)],
      dep.first,
      [
        for (var i = 1; i < arr.length; i++) ...[arr[i] - dep[i - 1], dep[i] - arr[i]],
      ],
      id,
    ));
  }

  Timetable build() {
    final b = BytesBuilder();
    void varint(int n) {
      while (n > 127) {
        b.addByte(n & 127 | 128);
        n >>= 7;
      }
      b.addByte(n);
    }

    void signed(int n) => varint(n >= 0 ? n << 1 : (-n << 1) - 1);
    void text(String s) {
      final u = utf8.encode(s);
      varint(u.length);
      b.add(u);
    }

    text(jsonEncode({'format': 1, 'firstDay': '2026-12-27', 'days': 3, 'source': 'test', 'credit': 'test'}));
    final strings = [...stops.keys, ..._lines, ''];
    varint(strings.length);
    strings.forEach(text);
    varint(stops.length);
    var y = 0, x = 0, i = 0;
    for (final (lat, lon) in stops.values) {
      final a = (lat * 1e5).round(), o = (lon * 1e5).round();
      varint(i);
      varint(i);
      signed(a - y);
      signed(o - x);
      text('stop$i');
      (y, x, i) = (a, o, i + 1);
    }
    varint(_lines.length);
    for (var l = 0; l < _lines.length; l++) {
      varint(stops.length + l);
      varint(_types[l]);
      varint(strings.length - 1);
    }
    final patterns = <String>[];
    for (final t in _trips) {
      final k = jsonEncode([t.$1, t.$2]);
      if (!patterns.contains(k)) patterns.add(k);
    }
    varint(patterns.length);
    for (final k in patterns) {
      final [line as int, s as List<dynamic>] = jsonDecode(k) as List<dynamic>;
      varint(line);
      varint(s.last as int);
      varint(s.length);
      var p = 0;
      for (final v in s.cast<int>()) {
        signed(v - p);
        p = v;
      }
      for (var j = 0; j < s.length; j++) {
        varint((j == 0 ? 0 : 1) << 2);
      }
    }
    varint(_trips.length);
    for (final t in _trips) {
      varint(t.$4.length);
      t.$4.forEach(signed);
    }
    varint(1);
    varint(2); // runs on day 1 only
    varint(_trips.length);
    final order = List.generate(_trips.length, (i) => i);
    int pattern(int i) => patterns.indexOf(jsonEncode([_trips[i].$1, _trips[i].$2]));
    order.sort((a, b) => pattern(a) != pattern(b) ? pattern(a) - pattern(b) : _trips[a].$3 - _trips[b].$3);
    var p = 0, t = 0;
    for (final i in order) {
      if (pattern(i) != p) t = 0;
      varint(pattern(i) - p);
      signed(_trips[i].$3 - t);
      varint(i);
      varint(0);
      text(_trips[i].$5);
      (p, t) = (pattern(i), _trips[i].$3);
    }
    return Timetable.read(b.toBytes());
  }
}

/// A moment on the day the trips of [Mini] run.
int at(String time) => localTime(2026, 12, 28, int.parse(time.split(':')[0]), int.parse(time.split(':')[1]));

/// Delay in minutes by trip. Null cancels the trip.
LiveState delays(Timetable t, int time, Map<String, int?> minutes) => matchFeed(
  t,
  RealtimeFeed(time, [
    for (final MapEntry(key: id, value: m) in minutes.entries)
      TripUpdate(id, '20261228', m == null, [if (m != null) StopUpdate(0, m * 60, m * 60)]),
  ]),
);

Endpoint place(Timetable t, String name) {
  final s = t.stopNames.indexOf(name);
  return Endpoint(name, t.lat[s], t.lon[s], {s: 0});
}

/// The real pack of Karlsruhe that ships with the package.
Timetable karlsruhe() =>
    Timetable.read(Uint8List.fromList(gzip.decode(File('assets/karlsruhe.pack').readAsBytesSync())));
