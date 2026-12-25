import 'dart:math' as math;
import 'dart:typed_data';

import 'journey.dart';
import 'network.dart';
import 'timetable.dart';

/// Start or goal of a search: stops that can be used and the seconds to walk to each.
class Endpoint {
  Endpoint(this.name, this.lat, this.lon, this.stops);

  /// All stops within [radius] metres of a point.
  factory Endpoint.at(Timetable table, String name, double lat, double lon, {double radius = 700}) =>
      Endpoint(name, lat, lon, {
        for (var s = 0; s < table.stopCount; s++)
          if (distance(lat, lon, table.lat[s], table.lon[s]) case final d when d <= radius) s: walkTime(d),
      });

  final String name;
  final double lat, lon;
  final Map<int, int> stops;
}

/// Filters of a search. They belong to one search, not to the whole app, and a followed
/// journey keeps them: its backup ways obey the same filters.
class SearchOptions {
  const SearchOptions({
    this.avoid = const {},
    this.avoidLines = const {},
    this.avoidChangesAt = const {},
    this.maxTransfers = 4,
    this.extraTransferTime = 0,
    this.minGainPerTransfer = 180,
    this.maxWalk = 1200,
    this.walkFactor = 1,
    this.calm = 300,
  });

  /// Kinds of transport not to use. The Deutschlandticket needs {Mode.longDistance} here.
  final Set<Mode> avoid;

  /// Names of lines not to use, such as "S5".
  final Set<String> avoidLines;

  /// Names of stops at which not to change.
  final Set<String> avoidChangesAt;

  /// 0 finds direct trips only.
  final int maxTransfers;

  /// Added to the least time of every change, in seconds.
  final int extraTransferTime;

  /// One more change must save at least this many seconds. Raise it for calmer journeys.
  final int minGainPerTransfer;

  /// Longest walk to the first stop, and from the last one, in seconds.
  final int maxWalk;

  /// Longest way on foot alone, without any ride: a long walk to the only stop around is no
  /// reason to go the whole way on foot.
  int get maxOnFoot => math.min(maxWalk, 1200);

  /// Walking times are multiplied by this: 1.5 for slow walkers, 0.8 for fast ones.
  final double walkFactor;

  /// A change with this many seconds to spare is calm. When a way has a change that is not,
  /// a calmer one is looked for as well and kept, even if it leaves earlier or arrives later.
  /// 0 switches this off.
  final int calm;

  int walk(int seconds) => walkFactor == 1 ? seconds : (seconds * walkFactor).round();
}

const _never = 1 << 30;

/// Round-based search (RAPTOR). Round k knows the earliest arrival with k rides.
class Router {
  Router(this.net, [this.options = const SearchOptions()])
    : _rounds = options.maxTransfers + 2,
      _n = net.table.stopCount {
    Int32List filled(int v) => Int32List(_rounds * _n)..fillRange(0, _rounds * _n, v);
    _ride = filled(_never);
    _ready = filled(_never);
    _via = filled(-1);
    _lane = filled(-1);
    _runs = filled(0);
    _on = filled(0);
    _off = filled(0);
    _best = Int32List(_rounds);
    _allowed = Uint8List(net.table.patterns.length);
    for (var p = 0; p < _allowed.length; p++) {
      final line = net.table.patterns[p].line;
      if (net.lanes[p].isNotEmpty && !options.avoid.contains(line.mode) && !options.avoidLines.contains(line.name)) {
        _allowed[p] = 1;
      }
    }
    if (options.avoidChangesAt.isNotEmpty) {
      for (var s = 0; s < _n; s++) {
        if (options.avoidChangesAt.contains(net.table.stopNames[s])) _noChange.add(s);
      }
    }
  }

  final Network net;
  final SearchOptions options;
  final int _rounds, _n;

  /// By round and stop: arrival of a ride; the moment from which one can board; the stop
  /// from which one walked there; and the ride itself (lane, run, position on, position off).
  late final Int32List _ride, _ready, _via, _lane, _runs, _on, _off;

  /// By round: earliest arrival at the goal.
  late final Int32List _best;
  late final Uint8List _allowed;
  final _noChange = <int>{};

  /// Seconds on foot from each stop to the start or goal, without walks that are too long.
  Map<int, int> _walks(Endpoint e) => {
    for (final MapEntry(key: s, value: w) in e.stops.entries)
      if (options.walk(w) case final walk when walk <= options.maxWalk) s: walk,
  };

  /// Journeys that leave between [from] and [until], each better than all others in
  /// departure, arrival or number of changes.
  List<Journey> search(Endpoint start, Endpoint goal, int from, int until, {int limit = 6}) {
    var out = prune(_all(start, goal, from, until));
    if (out.any((j) => j.spare < options.calm)) {
      _extra += options.calm;
      out = prune([...out, ..._all(start, goal, from, until)]);
      _extra = options.extraTransferTime;
    }
    // Going round in circles is no help where one can walk.
    final direct = walkTime(distance(start.lat, start.lon, goal.lat, goal.lon));
    if (direct <= 20 * 60) out.removeWhere((j) => j.arrival - j.departure > 2 * direct + 600);
    return out.length > limit ? out.sublist(0, limit) : out;
  }

  /// Least time added to every change in the present search.
  late int _extra = options.extraTransferTime;

  List<Journey> _all(Endpoint start, Endpoint goal, int from, int until) {
    _reset();
    final t0 = from - net.base, t1 = until - net.base;
    final leave = <int>{};
    final access = _walks(start), egress = _walks(goal);
    for (final MapEntry(key: s, value: walk) in access.entries) {
      for (final (p, i) in net.table.calls[s]) {
        if (_allowed[p] == 0 || !net.table.patterns[p].canBoard(i)) continue;
        for (final lane in net.lanes[p]) {
          for (var r = 0, k = i; r < lane.runs.length; r++, k += lane.pattern.length) {
            final t = lane.dep[k] - walk;
            if (t >= t0 && t <= t1 && lane.isOpen(r, i)) leave.add(t);
          }
        }
      }
    }
    final found = <Journey>[];
    // From the last departure to the first: what a later departure reached stays valid, so
    // each step only follows what an earlier departure improves.
    for (final t in leave.toList()..sort((a, b) => b.compareTo(a))) {
      final marked = <int>{};
      for (final MapEntry(key: s, value: walk) in access.entries) {
        if (t + walk < _ready[s]) {
          _ready[s] = t + walk;
          _via[s] = -1;
          marked.add(s);
        }
      }
      found.addAll(_run(marked, goal, egress, start.name, access));
    }
    return found;
  }

  /// Journeys that reach the goal by [deadline], the latest ones that do. The network must
  /// begin early enough before it.
  List<Journey> searchArriving(Endpoint start, Endpoint goal, int deadline, {int limit = 4}) {
    var out = <Journey>[];
    for (var until = deadline; until > net.base && out.length < limit; until -= 3600) {
      final from = until - 3599 > net.base ? until - 3599 : net.base;
      final earlier = search(start, goal, from, until, limit: 1000).where((j) => j.arrival <= deadline);
      out = prune([...out, ...earlier]);
    }
    return out.length > limit ? out.sublist(out.length - limit) : out;
  }

  /// The best ways on from stops that the traveller reaches at the given moments, one per
  /// number of changes. Getting into the next vehicle takes the usual time for a change,
  /// unless the traveller is [waiting] there already. [without] is a trip not to use.
  List<Journey> onward(Map<int, int> arrivals, Endpoint goal, {bool waiting = false, Run? without}) {
    _reset();
    _without = without;
    final marked = <int>{};
    void reach(int stop, int time, int via) {
      if (time - net.base < _ready[stop]) {
        _ready[stop] = time - net.base;
        _via[stop] = via;
        marked.add(stop);
      }
    }

    final change = _extra;
    arrivals.forEach((s, time) => reach(s, waiting ? time : time + Timetable.sameStop + change, -1));
    arrivals.forEach((s, time) {
      for (final (o, walk) in net.table.footpaths[s]) {
        reach(o, time + options.walk(walk) + change, s);
      }
    });
    return prune(_run(marked, goal, _walks(goal), '', const {}));
  }

  /// The best ways for one who leaves [start] at one given moment.
  List<Journey> leaving(Endpoint start, Endpoint goal, int time, {Run? without}) {
    _reset();
    _without = without;
    final access = _walks(start);
    access.forEach((s, walk) {
      _ready[s] = time - net.base + walk;
      _via[s] = -1;
    });
    return prune(_run(access.keys.toSet(), goal, _walks(goal), start.name, access));
  }

  Run? _without;

  void _reset() {
    _without = null;
    _ride.fillRange(0, _ride.length, _never);
    _ready.fillRange(0, _ready.length, _never);
    _best.fillRange(0, _best.length, _never);
  }

  List<Journey> _run(Set<int> marked, Endpoint goal, Map<int, int> egress, String startName, Map<int, int> access) {
    final table = net.table;
    final reached = <(int, int, int)>[]; // round, stop, arrival at the goal
    final first = <int, int>{};
    for (var k = 1; k < _rounds && marked.isNotEmpty; k++) {
      first.clear();
      for (final s in marked) {
        for (final (p, i) in table.calls[s]) {
          if (_allowed[p] == 0) continue;
          final old = first[p];
          if (old == null || i < old) first[p] = i;
        }
      }
      final improved = <int>{};
      final now = k * _n, before = (k - 1) * _n;
      (int, int, int)? goalHit;
      first.forEach((p, at) {
        final pattern = table.patterns[p], n = pattern.length;
        for (var l = 0; l < net.lanes[p].length; l++) {
          final lane = net.lanes[p][l];
          var r = -1, on = 0;
          for (var i = at; i < n; i++) {
            final s = pattern.stops[i];
            if (r >= 0 && pattern.canAlight(i) && lane.isOpen(r, i)) {
              final t = lane.arr[r * n + i];
              if (t < _best[k] && _isBetter(k, s, t)) {
                _ride[now + s] = t;
                _lane[now + s] = l;
                _runs[now + s] = r << 16 | p;
                _on[now + s] = on;
                _off[now + s] = i;
                improved.add(s);
                final walk = egress[s];
                if (walk != null && t + walk < _best[k]) {
                  for (var j = k; j < _rounds; j++) {
                    if (t + walk < _best[j]) _best[j] = t + walk;
                  }
                  goalHit = (k, s, t + walk);
                }
              }
            }
            final ready = _ready[before + s];
            if (ready < _never && pattern.canBoard(i) && (r < 0 || lane.dep[r * n + i] >= ready)) {
              final c = _next(lane, i, ready);
              if (c >= 0 && (r < 0 || c < r)) {
                r = c;
                on = i;
              }
            }
          }
        }
      });
      if (goalHit != null) reached.add(goalHit!);
      marked = <int>{};
      if (k == _rounds - 1) break;
      for (final s in improved) {
        if (_noChange.contains(s)) continue;
        final t = _ride[now + s];
        final stay = t + Timetable.sameStop + _extra;
        if (stay < _ready[now + s]) {
          _ready[now + s] = stay;
          _via[now + s] = s;
          marked.add(s);
        }
        for (final (o, walk) in table.footpaths[s]) {
          if (_noChange.contains(o)) continue;
          final there = t + options.walk(walk) + _extra;
          if (there < _ready[now + o] && there < _best[k]) {
            _ready[now + o] = there;
            _via[now + o] = s;
            marked.add(o);
          }
        }
      }
    }
    return [for (final (k, s, t) in reached) _trace(k, s, t, goal, egress, startName, access)];
  }

  bool _isBetter(int k, int s, int t) {
    for (var j = 1; j <= k; j++) {
      if (_ride[j * _n + s] <= t) return false;
    }
    return true;
  }

  /// First run of the lane that leaves position [pos] at [ready] or later and stops there.
  int _next(Lane lane, int pos, int ready) {
    final n = lane.pattern.length;
    var lo = 0, hi = lane.runs.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (lane.dep[mid * n + pos] < ready) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    while (lo < lane.runs.length && (!lane.isOpen(lo, pos) || lane.runs[lo] == _without)) {
      lo++;
    }
    return lo < lane.runs.length ? lo : -1;
  }

  Journey _trace(
    int k,
    int s,
    int arrival,
    Endpoint goal,
    Map<int, int> egress,
    String startName,
    Map<int, int> access,
  ) {
    final table = net.table;
    final legs = <Leg>[];
    final last = egress[s]!;
    if (last > 0) legs.add(Walk(last, table.stopNames[s], goal.name));
    var firstDeparture = 0, stop = s, spare = Journey.noChange, leaveBy = 0;
    for (var j = k; j > 0; j--) {
      final at = j * _n + stop, p = _runs[at] & 0xffff, r = _runs[at] >> 16;
      final lane = net.lanes[p][_lane[at]];
      final board = lane.pattern.stops[_on[at]];
      if (j < k) spare = math.min(spare, leaveBy - lane.arr[r * lane.pattern.length + _off[at]]);
      legs.add(
        Ride.of(
          table,
          lane.runs[r],
          _on[at],
          _off[at],
          departure: net.base + lane.dep[r * lane.pattern.length + _on[at]],
          arrival: net.base + lane.arr[r * lane.pattern.length + _off[at]],
        ),
      );
      firstDeparture = lane.dep[r * lane.pattern.length + _on[at]];
      final via = _via[(j - 1) * _n + board];
      if (j > 1 || via >= 0) {
        final walk = via == board
            ? Timetable.sameStop
            : options.walk(table.footpaths[via].firstWhere((f) => f.$1 == board).$2);
        legs.add(Walk(walk, table.stopNames[via], table.stopNames[board]));
        firstDeparture -= walk;
        leaveBy = firstDeparture;
        stop = via;
      } else {
        final walk = access[board] ?? 0;
        if (walk > 0) legs.add(Walk(walk, startName, table.stopNames[board]));
        firstDeparture -= walk;
      }
    }
    return Journey(legs.reversed.toList(), net.base + firstDeparture, net.base + arrival, spare: spare);
  }

  /// Drops journeys that another one beats, and changes that are not worth it. A way with a
  /// tight change does not beat a calmer one.
  List<Journey> prune(List<Journey> all) {
    final out = <Journey>[];
    for (final j in all) {
      final beaten = all.any(
        (o) =>
            !identical(o, j) &&
            o.departure >= j.departure &&
            o.arrival - (j.transfers - o.transfers) * options.minGainPerTransfer <= j.arrival &&
            o.transfers <= j.transfers &&
            (o.spare >= j.spare || o.spare >= options.calm) &&
            (o.departure > j.departure || o.arrival < j.arrival || o.transfers < j.transfers),
      );
      final again = out.any(
        (o) => o.departure == j.departure && o.arrival == j.arrival && o.transfers == j.transfers && o.spare >= j.spare,
      );
      if (!beaten && !again) out.add(j);
    }
    return out..sort((a, b) => a.departure != b.departure ? a.departure - b.departure : a.arrival - b.arrival);
  }

  /// A search through places in between, each with its own stay in seconds. With no stay the
  /// traveller may remain on board there.
  List<Journey> searchVia(
    Endpoint start,
    List<(Endpoint, int stay)> via,
    Endpoint goal,
    int from,
    int until, {
    int limit = 6,
  }) {
    var heads = search(start, via.isEmpty ? goal : via.first.$1, from, until, limit: 1000);
    for (var i = 0; i < via.length; i++) {
      final (place, stay) = via[i];
      final joined = <Journey>[];
      for (final head in heads) {
        final go = head.arrival + stay;
        for (final tail in search(place, i + 1 < via.length ? via[i + 1].$1 : goal, go, go + 2 * 3600, limit: 1000)) {
          final last = head.legs.last, next = tail.legs.first;
          if (stay == 0 && last is Ride && next is Ride && last.run == next.run && last.alight == next.board) {
            final through = Ride.of(net.table, last.run, last.board, next.alight);
            joined.add(
              Journey(
                [...head.legs.take(head.legs.length - 1), through, ...tail.legs.skip(1)],
                head.departure,
                tail.arrival,
                spare: math.min(head.spare, tail.spare),
              ),
            );
          } else if (tail.departure - head.arrival >= Timetable.sameStop * 2 + options.extraTransferTime) {
            joined.add(
              Journey(
                [...head.legs, ...tail.legs],
                head.departure,
                tail.arrival,
                spare: math.min(math.min(head.spare, tail.spare), tail.departure - go),
              ),
            );
          }
        }
      }
      heads = prune(joined);
    }
    return heads.length > limit ? heads.sublist(0, limit) : heads;
  }
}
