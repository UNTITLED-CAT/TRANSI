import 'dart:math' as math;

import 'journey.dart';
import 'live.dart';
import 'network.dart';
import 'router.dart';
import 'timetable.dart';

/// A trip that the traveller puts together: places in their order, how long to stay at each, and
/// rides that are chosen by hand. The rest is found around them.
class Chain {
  Chain(this.places, this.time, {List<int>? stays, List<Journey?>? pins, this.arrive = false})
    : stays = stays ?? List.filled(places.length, 0),
      pins = pins ?? List.filled(places.length - 1, null) {
    if (places.length < 2 || this.stays.length != places.length || this.pins.length != places.length - 1) {
      throw ArgumentError('A chain needs a stay for every place and a pin or null for every link');
    }
  }

  /// From the start to the goal.
  final List<Endpoint> places;

  /// Seconds that the traveller wants to stay at each place. Those of the first and of the last
  /// one do not count.
  final List<int> stays;

  /// By link: the way from place i to the next one that must be taken, or null.
  final List<Journey?> pins;

  /// Not to leave before this moment, or with [arrive] to be at the goal by then. Where a link is
  /// chosen by hand the chain hangs on that instead.
  final int time;
  final bool arrive;
}

/// The ways found for a [Chain].
class ChainPlan {
  ChainPlan(this.chain, this.links, this._options);

  final Chain chain;

  /// By link. Null where there is no way in time.
  final List<Journey?> links;
  final SearchOptions _options;

  /// Seconds between the arrival at place [i] and setting out again, or null without a way on
  /// both sides. Negative when the next one has left by then.
  int? pauseAt(int i) => switch ((links[i - 1], links[i])) {
    (final a?, final b?) => b.departure - a.arrival,
    _ => null,
  };

  /// Whether the traveller remains on board at place [i].
  bool isThrough(int i) =>
      links[i - 1] != null && links[i] != null && _through(links[i - 1]!, links[i]!, chain.stays[i]);

  /// Seconds at place [i] beyond those needed. Negative: the ways around it do not fit together.
  int? spareAt(int i) {
    final pause = pauseAt(i), next = links[i]?.legs.firstOrNull;
    if (pause == null || isThrough(i)) return pause == null ? null : 0;
    final least = chain.stays[i] > 0
        ? chain.stays[i]
        : math.max(0, Timetable.sameStop - (next is Walk ? next.seconds : 0));
    return pause - least - _options.extraTransferTime;
  }

  /// The first place where the ways do not fit together, or null.
  int? get clash => [
    for (var i = 1; i < links.length; i++)
      if ((spareAt(i) ?? 0) < 0) i,
  ].firstOrNull;

  /// The chain as one journey that can be followed, or null when it does not work.
  late final Journey? whole = _join();

  Journey? _join() {
    if (links.contains(null) || clash != null) return null;
    final legs = [...links.first!.legs];
    var spare = links.first!.spare;
    for (var i = 1; i < links.length; i++) {
      final next = links[i]!, stay = chain.stays[i], place = chain.places[i];
      spare = math.min(spare, next.spare);
      if (isThrough(i)) {
        legs
          ..[legs.length - 1] = (legs.last as Ride).upTo(next.legs.first as Ride)
          ..addAll(next.legs.skip(1));
        continue;
      }
      if (stay > 0) legs.add(Stay(stay, place.name, place.lat, place.lon));
      legs.addAll(next.legs);
      spare = math.min(spare, spareAt(i)!);
    }
    return Journey(
      legs,
      links.first!.departure,
      links.last!.arrival,
      spare: spare,
      picked: chain.pins.any((p) => p != null),
    );
  }
}

/// Seconds to look for between two links: the pause, or enough for a change without haste.
int _need(int stay, SearchOptions o) => (stay > 0 ? stay : Timetable.sameStop * 2) + o.extraTransferTime;

bool _through(Journey a, Journey b, int stay) {
  final last = a.legs.last, next = b.legs.first;
  return stay == 0 && last is Ride && next is Ride && last.run == next.run && last.alight == next.board;
}

/// Finds the ways of a [Chain].
class ChainSolver {
  ChainSolver(this.table, this.options, {this.live = const LiveState.none()});

  final Timetable table;
  final SearchOptions options;
  final LiveState live;

  static const _hour = 3600;

  ChainPlan solve(Chain c) {
    final n = c.pins.length, links = [...c.pins];
    final pinned = links.indexWhere((l) => l != null);
    // What lies before the first ride that is chosen comes as late as it can, the rest as early.
    final turn = pinned >= 0 ? pinned : (c.arrive ? n : 0);
    for (var i = turn - 1; i >= 0; i--) {
      final next = i + 1 < n ? links[i + 1] : null;
      if (i + 1 < n && next == null) break;
      links[i] = _before(c, i, next);
    }
    for (var i = turn; i < n; i++) {
      if (links[i] != null) continue;
      final last = i > 0 ? links[i - 1] : null;
      if (i > 0 && last == null) break;
      links[i] = _after(c, i, last);
    }
    return ChainPlan(c, links, options);
  }

  /// The ways of link [i] that leave between two moments, to choose one by hand.
  List<Journey> choices(Chain c, int i, int from, int until) {
    final a = c.places[i], b = c.places[i + 1];
    return Router(_net(from, until + 4 * _hour), options).search(a, b, from, until, limit: 40);
  }

  /// The earliest arrival after [last].
  Journey? _after(Chain c, int i, Journey? last) {
    final a = c.places[i], b = c.places[i + 1], stay = c.stays[i];
    final from = last == null ? c.time : last.arrival + stay;
    bool fits(Journey j) =>
        last == null || _through(last, j, stay) || j.departure - last.arrival >= _need(stay, options);
    final foot = _onFoot(a, b, last == null ? from : last.arrival + _need(stay, options), late: false);
    for (final window in const [_hour, 3 * _hour, 10 * _hour]) {
      final ways = [
        ?foot,
        for (final j in Router(_net(from, from + window + 4 * _hour), options).search(a, b, from, from + window))
          if (fits(j)) j,
      ];
      if (ways.isNotEmpty) return _best(ways, (j) => j.arrival);
    }
    return null;
  }

  /// The latest departure that is in time for [next], or for the goal of the chain.
  Journey? _before(Chain c, int i, Journey? next) {
    final a = c.places[i], b = c.places[i + 1], stay = c.stays[i + 1];
    final by = next == null ? c.time : next.departure - stay;
    bool fits(Journey j) =>
        (next == null || _through(j, next, stay) || next.departure - j.arrival >= _need(stay, options)) &&
        (c.arrive || j.departure >= c.time);
    final foot = _onFoot(a, b, next == null ? by : next.departure - _need(stay, options), late: true);
    for (final window in const [3 * _hour, 10 * _hour]) {
      final ways = [
        if (foot != null && fits(foot)) foot,
        for (final j in Router(_net(by - window, by), options).searchArriving(a, b, by, limit: 8))
          if (fits(j)) j,
      ];
      if (ways.isNotEmpty) return _best(ways, (j) => -j.departure);
    }
    return null;
  }

  /// A tight change is worth to be five minutes slower.
  static Journey _best(List<Journey> ways, int Function(Journey) cost) {
    int full(Journey j) => cost(j) + (j.spare < tightSpare ? 300 : 0);
    return ways.reduce((a, b) {
      final d = full(a) - full(b);
      return (d != 0 ? d < 0 : a.arrival - a.departure <= b.arrival - b.departure) ? a : b;
    });
  }

  Journey? _onFoot(Endpoint a, Endpoint b, int time, {required bool late}) {
    final walk = options.walk(walkTime(distance(a.lat, a.lon, b.lat, b.lon)));
    if (walk > options.maxOnFoot) return null;
    final from = late ? time - walk : time;
    return Journey([Walk(walk, a.name, b.name)], from, from + walk);
  }

  final _nets = <Network>[];

  /// Links that lie close to each other share one network: to build it takes the longest.
  Network _net(int from, int until) {
    for (final n in _nets) {
      if (n.base <= from && n.until >= until && from - n.base < 12 * _hour) return n;
    }
    final n = Network.build(table, from - 1800, math.max(until, from + 8 * _hour), live: live);
    _nets.add(n);
    return n;
  }
}
