import 'dart:typed_data';

import 'gtfs_rt.dart';
import 'timetable.dart';

/// Live state of one run: a delay in seconds for every stop.
class RunLive {
  RunLive(this.arrival, this.departure, this.skipped, {this.cancelled = false});

  final Int32List arrival, departure;

  /// 1 where the run does not call.
  final Uint8List skipped;
  final bool cancelled;
}

/// Everything known about delays at one moment. Immutable: a new feed makes a new state.
class LiveState {
  LiveState(this.time, this.runs);

  const LiveState.none() : time = 0, runs = const {};

  /// When the source made the data, or 0 when there is none.
  final int time;
  final Map<Run, RunLive> runs;

  RunLive? operator [](Run run) => runs[run];
  int age(int now) => time == 0 ? 1 << 30 : now - time;

  /// Older data is not used as live: the app then says "timetable only".
  static const maxAge = 300;
  bool isFresh(int now) => age(now) <= maxAge;
}

/// Matches a feed with the timetable. Trips that the pack does not hold are left out.
LiveState matchFeed(Timetable table, RealtimeFeed feed) {
  final runs = <Run, RunLive>{};
  for (final u in feed.trips) {
    final trip = table.tripByIds[u.tripId];
    if (trip == null) continue;
    final day = table.dayIndex(u.date);
    if (day < 0 || !table.runsOn(trip, day)) continue;
    final run = trip << 6 | day;
    runs[run] = expandUpdate(table, run, u);
  }
  return LiveState(feed.time, runs);
}

/// Fills in the stops that the feed leaves out: a delay holds until the next one given.
RunLive expandUpdate(Timetable table, Run run, TripUpdate u) {
  final seq = table.patternOf(run).sequence, n = seq.length;
  final arr = Int32List(n), dep = Int32List(n), skip = Uint8List(n);
  final bySequence = {for (final s in u.stops) s.sequence: s};
  final planA = Int32List(n), planD = Int32List(n);
  table.plannedTimes(run, planA, planD, 0, table.startOf(run));
  var delay = 0, last = -1 << 30;
  for (var i = 0; i < n; i++) {
    final s = bySequence[seq[i]];
    if (s != null && s.skipped) skip[i] = 1;
    var a = delay = s?.arrival ?? delay;
    var d = delay = s?.departure ?? delay;
    // Times may not run backwards, whatever the source says.
    if (planA[i] + a < last) a = last - planA[i];
    last = planA[i] + a;
    if (planD[i] + d < last) d = last - planD[i];
    last = planD[i] + d;
    arr[i] = a;
    dep[i] = d;
  }
  return RunLive(arr, dep, skip, cancelled: u.cancelled);
}

/// The part of a feed that one region needs, and what changed since the phone last asked.
///
/// The server polls the source and calls [update]. The phone asks [changesSince] with the
/// version it has and applies the answer with [LiveMirror.apply].
class LiveHub {
  LiveHub(this.table);

  final Timetable table;
  final _entries = <String, (int, List<Object>)>{};
  final _removed = <String, int>{};
  int version = 0, time = 0, _oldest = 0;

  void update(RealtimeFeed feed) {
    if (feed.time <= time) return;
    time = feed.time;
    version++;
    final seen = <String>{};
    for (final u in feed.trips) {
      final trip = table.tripByIds[u.tripId], day = table.dayIndex(u.date);
      if (trip == null || day < 0 || !table.runsOn(trip, day)) continue;
      final key = '${u.tripId} ${u.date}';
      seen.add(key);
      final value = _encode(u);
      if (_entries[key]?.$2.toString() != value.toString()) _entries[key] = (version, value);
      _removed.remove(key);
    }
    for (final key in _entries.keys.where((k) => !seen.contains(k)).toList()) {
      _entries.remove(key);
      _removed[key] = version;
    }
    // Removals are remembered for a while; a phone that was away longer gets everything.
    if (_removed.length > 5000) {
      final old = version - 60;
      _removed.removeWhere((_, v) => v < old);
      _oldest = old;
    }
  }

  /// With [trips] the answer holds only these trips. That is enough to follow a journey in
  /// the background; the whole region is needed only while the map or a search is open.
  Map<String, Object> changesSince(int since, {Set<String>? trips}) {
    bool wanted(String key) => trips == null || trips.contains(key.substring(0, key.length - 9));
    final full = since <= 0 || since < _oldest || since > version;
    return {
      'version': version,
      'time': time,
      if (full) 'full': true,
      'set': {
        for (final e in _entries.entries)
          if ((full || e.value.$1 > since) && wanted(e.key)) e.key: e.value.$2,
      },
      if (!full)
        'gone': [
          for (final e in _removed.entries)
            if (e.value > since && wanted(e.key)) e.key,
        ],
    };
  }

  /// [] is a cancelled trip. Otherwise groups of sequence, arrival, departure; a repeated
  /// delay is left out, and "x" stands for a skipped stop.
  static List<Object> _encode(TripUpdate u) {
    if (u.cancelled) return const [];
    final out = <Object>[];
    int? last;
    var skipped = false;
    for (final s in u.stops) {
      if (s.skipped) {
        out.addAll([s.sequence, 'x', 'x']);
        skipped = true;
        continue;
      }
      final a = s.arrival ?? last ?? 0, d = s.departure ?? a;
      if (a == last && d == last && !skipped) continue;
      out.addAll([s.sequence, a, d]);
      last = d;
      skipped = false;
    }
    return out.isEmpty ? const [0, 0, 0] : out;
  }
}

/// The phone's copy of the live data of its region.
class LiveMirror {
  LiveMirror(this.table);

  final Timetable table;
  final _runs = <Run, RunLive>{};
  int version = 0;
  LiveState state = const LiveState.none();

  void apply(Map<String, dynamic> message) {
    if (message['full'] == true) _runs.clear();
    for (final key in (message['gone'] as List<dynamic>?) ?? const <dynamic>[]) {
      final run = _run(key as String);
      if (run != null) _runs.remove(run);
    }
    (message['set'] as Map<String, dynamic>).forEach((key, value) {
      final run = _run(key);
      if (run == null) return;
      final v = value as List<dynamic>;
      _runs[run] = expandUpdate(
        table,
        run,
        TripUpdate('', '', v.isEmpty, [
          for (var i = 0; i + 2 < v.length; i += 3)
            v[i + 1] == 'x'
                ? StopUpdate(v[i] as int, null, null, skipped: true)
                : StopUpdate(v[i] as int, v[i + 1] as int, v[i + 2] as int),
        ]),
      );
    });
    version = message['version'] as int;
    state = LiveState(message['time'] as int, Map.of(_runs));
  }

  Run? _run(String key) {
    final cut = key.lastIndexOf(' ');
    if (cut < 0) return null;
    final trip = table.tripByIds[key.substring(0, cut)], day = table.dayIndex(key.substring(cut + 1));
    return trip == null || day < 0 ? null : trip << 6 | day;
  }
}
