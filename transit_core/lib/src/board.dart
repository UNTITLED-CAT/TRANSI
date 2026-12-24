import 'dart:typed_data';

import 'live.dart';
import 'timetable.dart';

class Departure {
  Departure(
    this.run,
    this.line,
    this.headsign,
    this.stop,
    this.position,
    this.planned,
    this.delay, {
    required this.live,
    required this.cancelled,
  });

  final Run run;
  final Line line;
  final String headsign;
  final int stop, position;
  final int planned;

  /// Seconds late. 0 when nothing is known, see [live].
  final int delay;

  /// False: the time is from the timetable only.
  final bool live;
  final bool cancelled;

  int get time => planned + delay;
}

/// The next departures at a place, sorted by the time they really leave.
List<Departure> departures(
  Timetable table,
  Iterable<int> stops,
  int from, {
  LiveState live = const LiveState.none(),
  int limit = 20,
  int hours = 4,
}) {
  final out = <Departure>[];
  final seen = <Run>{};
  for (final s in stops) {
    for (final (p, i) in table.calls[s]) {
      final pattern = table.patterns[p];
      // The last stop is an arrival, whatever its boarding flag says.
      if (i == pattern.length - 1 || !pattern.canBoard(i)) continue;
      final arr = Int32List(pattern.length), dep = Int32List(pattern.length);
      for (var t = table.firstTrip[p]; t < table.firstTrip[p + 1]; t++) {
        for (var day = 0; day < table.days; day++) {
          final start = table.dayStart(day);
          if (start > from + hours * 3600 || start + 2 * 86400 < from || !table.runsOn(t, day)) continue;
          final run = t << 6 | day;
          table.plannedTimes(run, arr, dep, 0, start);
          final planned = start + dep[i], l = live[run];
          final delay = l == null ? 0 : l.departure[i];
          if (planned + delay < from || planned > from + hours * 3600 || !seen.add(run)) continue;
          out.add(
            Departure(
              run,
              pattern.line,
              pattern.headsign,
              s,
              i,
              planned,
              delay,
              live: l != null,
              cancelled: l != null && (l.cancelled || l.skipped[i] == 1),
            ),
          );
        }
      }
    }
  }
  out.sort((a, b) => a.time != b.time ? a.time - b.time : a.line.name.compareTo(b.line.name));
  return out.length > limit ? out.sublist(0, limit) : out;
}
