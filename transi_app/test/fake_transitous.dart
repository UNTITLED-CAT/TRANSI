import 'dart:math' as math;

import 'package:transit_core/transit_core.dart';

/// Answers like Transitous, with the trips of the pack itself: the same questions, the same
/// shape of the answers, and the delays and platforms that a test asks for.
class FakeTransitous {
  FakeTransitous(this.table, {this.late = const {}, this.off = const {}, this.movedTrack = const {}});

  final Timetable table;

  /// Seconds late by run. A run that is not here has no live data.
  final Map<Run, int> late;
  final Set<Run> off;
  final Map<Run, String> movedTrack;
  final asked = <String>[];

  Map<String, dynamic>? call(String path) {
    asked.add(path);
    final uri = Uri.parse(path), q = uri.queryParameters;
    if (uri.path.endsWith('/stoptimes')) {
      final [lat, lon] = [for (final v in q['center']!.split(',')) double.parse(v)];
      final near = [
        for (var s = 0; s < table.stopCount; s++)
          if (distance(lat, lon, table.lat[s], table.lon[s]) <= int.parse(q['radius']!)) s,
      ];
      final from = DateTime.parse(q['time']!).millisecondsSinceEpoch ~/ 1000;
      return {
        'stopTimes': [
          for (final d in departures(table, near, from, limit: int.parse(q['n']!)))
            {
              'tripId': 'x_${d.run}',
              'displayName': _name(d.run),
              'mode': d.line.mode == Mode.tram ? 'TRAM' : 'REGIONAL_RAIL',
              'headsign': d.headsign,
              'realTime': late.containsKey(d.run),
              'cancelled': off.contains(d.run),
              'place': _call(d.run, d.position),
            },
        ],
      };
    }
    // No other question is answered, such as a search for places.
    if (q['tripId'] == null) return null;
    final run = int.parse(q['tripId']!.substring(2)), n = table.patternOf(run).length;
    return {
      'legs': [
        {
          'displayName': _name(run),
          'realTime': late.containsKey(run),
          'cancelled': off.contains(run),
          'from': _call(run, 0),
          'intermediateStops': [for (var i = 1; i < n - 1; i++) _call(run, i)],
          'to': _call(run, n - 1),
        },
      ],
    };
  }

  String _name(Run run) {
    final l = table.patternOf(run).line;
    return l.mode == Mode.regional ? '${l.name} (${19000 + (run >> 6) % 1000})' : l.name;
  }

  Map<String, Object?> _call(Run run, int i) {
    final p = table.patternOf(run), s = p.stops[i], l = late[run] ?? 0;
    final (arr, dep) = plannedCalls(table, run);
    // Whole minutes, as the real answers have them.
    String iso(int t) =>
        '${DateTime.fromMillisecondsSinceEpoch(t ~/ 60 * 60000, isUtc: true).toIso8601String().substring(0, 19)}Z';
    final track = '${math.max(1, s % 14)}';
    return {
      'name': table.stopNames[s],
      'lat': table.lat[s],
      'lon': table.lon[s],
      if (i > 0) ...{'scheduledArrival': iso(arr[i]), 'arrival': iso(arr[i] + l)},
      if (i < p.length - 1) ...{'scheduledDeparture': iso(dep[i]), 'departure': iso(dep[i] + l)},
      'scheduledTrack': track,
      'track': movedTrack[run] ?? track,
    };
  }
}
