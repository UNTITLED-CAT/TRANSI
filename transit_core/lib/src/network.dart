import 'dart:typed_data';

import 'live.dart';
import 'timetable.dart';

/// Runs of one pattern of which none overtakes another. That lets the search find the
/// next departure by halving.
class Lane {
  Lane(this.pattern, this.runs, this.arr, this.dep, this.closed);

  final Pattern pattern;
  final List<Run> runs;

  /// Times of run r at position i are at [r * pattern.length + i], relative to the network's base.
  final Int32List arr, dep;

  /// 1 where a run skips the stop. Null when no run skips anything.
  final Uint8List? closed;

  bool isOpen(int r, int pos) => closed == null || closed![r * pattern.length + pos] == 0;
}

/// All runs that move between two moments, with live delays already worked in.
class Network {
  Network._(this.table, this.live, this.base, this.until, this.lanes);

  factory Network.build(Timetable table, int from, int until, {LiveState live = const LiveState.none()}) {
    final lanes = List<List<Lane>>.generate(table.patterns.length, (_) => const [], growable: false);
    for (var p = 0; p < table.patterns.length; p++) {
      final active = <Run>[];
      for (var t = table.firstTrip[p]; t < table.firstTrip[p + 1]; t++) {
        for (var day = 0; day < table.days; day++) {
          final start = table.dayStart(day);
          if (start > until || start + 2 * 86400 < from) continue;
          if (table.runsOn(t, day)) active.add(t << 6 | day);
        }
      }
      if (active.isNotEmpty) lanes[p] = _lanes(table, table.patterns[p], active, from, until, live);
    }
    return Network._(table, live, from, until, lanes);
  }

  static List<Lane> _lanes(Timetable table, Pattern pattern, List<Run> active, int from, int until, LiveState live) {
    final n = pattern.length;
    final found = <(Run, Int32List, Int32List, Uint8List?)>[];
    for (final run in active) {
      final l = live[run];
      if (l != null && l.cancelled) continue;
      final arr = Int32List(n), dep = Int32List(n);
      table.plannedTimes(run, arr, dep, 0, from);
      if (l != null) {
        for (var i = 0; i < n; i++) {
          arr[i] += l.arrival[i];
          dep[i] += l.departure[i];
        }
      }
      if (arr[n - 1] < 0 || dep[0] > until - from) continue;
      found.add((run, arr, dep, l != null && l.skipped.contains(1) ? l.skipped : null));
    }
    found.sort((a, b) => a.$3[0].compareTo(b.$3[0]));
    final groups = <List<(Run, Int32List, Int32List, Uint8List?)>>[];
    for (final f in found) {
      var placed = false;
      for (final g in groups) {
        if (_follows(g.last, f, n)) {
          g.add(f);
          placed = true;
          break;
        }
      }
      if (!placed) groups.add([f]);
    }
    return [
      for (final g in groups)
        () {
          final arr = Int32List(g.length * n), dep = Int32List(g.length * n);
          Uint8List? closed;
          for (var r = 0; r < g.length; r++) {
            arr.setAll(r * n, g[r].$2);
            dep.setAll(r * n, g[r].$3);
            final c = g[r].$4;
            if (c != null) (closed ??= Uint8List(g.length * n)).setAll(r * n, c);
          }
          return Lane(pattern, [for (final x in g) x.$1], arr, dep, closed);
        }(),
    ];
  }

  static bool _follows((Run, Int32List, Int32List, Uint8List?) a, (Run, Int32List, Int32List, Uint8List?) b, int n) {
    for (var i = 0; i < n; i++) {
      if (b.$2[i] < a.$2[i] || b.$3[i] < a.$3[i]) return false;
    }
    return true;
  }

  final Timetable table;
  final LiveState live;

  /// Times in the lanes count from here.
  final int base, until;

  /// Lanes of each pattern.
  final List<List<Lane>> lanes;
}
