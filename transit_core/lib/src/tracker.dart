import 'dart:math' as math;

import 'journey.dart';
import 'live.dart';
import 'network.dart';
import 'router.dart';
import 'timetable.dart';
import 'transitous.dart';

enum Risk {
  /// Enough time.
  safe,

  /// Fits, but with less spare time than the traveller wants.
  tight,

  /// Does not work any more: too late, or the trip is cancelled.
  broken,
}

/// One ride of a followed journey with its present times.
class RideStatus {
  RideStatus(this.ride, this.departure, this.arrival, {required this.live, required this.cancelled});

  final Ride ride;
  final int departure, arrival;

  /// False: no live data for this trip, the times are planned ones.
  final bool live;

  /// The trip is off, or skips the stop to get on or off.
  final bool cancelled;

  int get departureDelay => departure - ride.from.departure;
  int get arrivalDelay => arrival - ride.to.arrival;
}

/// The change between ride [index] and the next one.
class ChangeStatus {
  ChangeStatus(this.index, this.arrival, this.departure, this.needed, this.risk, this.backup, {this.stays = const []});

  final int index;
  final int arrival, departure;

  /// Seconds needed to get from one to the other, with the pauses that the traveller wants.
  final int needed;

  /// The pauses there. They come out as long as the timetable allows, but not shorter.
  final List<Stay> stays;
  final Risk risk;

  /// The way on if this change fails. Kept ready while everything still works.
  final Journey? backup;

  int get spare => departure - arrival - needed;
}

enum Stage { before, aboard, changing, finished }

/// What a followed journey looks like at one moment.
class TrackStatus {
  TrackStatus(
    this.journey,
    this.stage,
    this.current,
    this.rides,
    this.changes,
    this.arrival,
    this.risk,
    this.options,
    this.faster,
    this.dataAge,
  );

  final Journey journey;
  final Stage stage;

  /// The ride the traveller is on or waits for.
  final int current;
  final List<RideStatus> rides;

  /// The changes that still lie ahead.
  final List<ChangeStatus> changes;

  /// Arrival at the goal if the plan holds. Means nothing when [broken].
  final int arrival;

  /// The worst risk that lies ahead.
  final Risk risk;

  /// Up to three other ways, given when the plan is broken or tight. On board, a way starts
  /// where to get off; see [Journey.startName].
  final List<Journey> options;

  /// A way that is clearly faster than the plan, if there is one.
  final Journey? faster;
  final int dataAge;

  bool get broken => risk == Risk.broken;
  bool get finished => stage == Stage.finished;
  bool get hasLiveData => dataAge <= LiveState.maxAge;
}

class TrackOptions {
  const TrackOptions({this.search = const SearchOptions(), this.wantedSpare = tightSpare, this.fasterBy = 300});

  /// The filters the journey was found with. Other ways obey them too.
  final SearchOptions search;

  /// A change with less spare time than this counts as tight.
  final int wantedSpare;

  /// A faster way must save at least this much to be offered.
  final int fasterBy;
}

/// Follows a journey. It has no clock and no network code: the caller passes the time and
/// the live data, on the phone or on a server. Use one tracker per followed journey.
class Tracker {
  Tracker(this.table, this.start, this.goal, [this.options = const TrackOptions(), this.placeOf]);

  final Timetable table;
  final Endpoint start, goal;
  final TrackOptions options;

  /// Finds the stops where the traveller makes a pause. Null: all that are near.
  final Endpoint Function(Stay)? placeOf;

  /// Goes on where [old] was, which followed the same trips in a smaller timetable.
  void takeOver(Tracker old) {
    for (final MapEntry(key: run, value: l) in old._known.entries) {
      if (l.arrival.length == table.patternOf(run).length) _known[run] = l;
    }
  }

  Network? _net;

  /// Last known delays. The source drops a trip once it ends, and data can stop coming; the
  /// last known delay is then a better guess than the timetable.
  final _known = <Run, RunLive>{};

  /// Checks [plan] against the present state. Its rides must belong to [table], see
  /// [Journey.rebind].
  ///
  /// Without satellite positions the tracker assumes that the traveller caught whatever
  /// could be caught. [aboard] is the number of the ride the traveller says they are on, and
  /// [missed] the one they say they missed.
  TrackStatus check(Journey plan, int now, LiveState live, {int? aboard, int? missed}) {
    if (plan.rides.any((r) => r.run < 0)) throw ArgumentError('The journey is not bound to this timetable');
    if (plan.rides.isEmpty) {
      return TrackStatus(
        plan,
        now >= plan.arrival ? Stage.finished : Stage.changing,
        0,
        const [],
        const [],
        plan.arrival,
        Risk.safe,
        const [],
        null,
        live.age(now),
      );
    }
    final fresh = live.isFresh(now) ? live : const LiveState.none();
    final rides = [for (final r in plan.rides) _status(r, fresh)];
    final needed = [for (var i = 1; i < rides.length; i++) plan.neededBefore(i) + options.search.extraTransferTime];
    final arrival = rides.last.arrival + _lastWalk(plan);

    bool fails(int i) {
      final a = rides[i], b = rides[i + 1];
      if (aboard != null && aboard > i) return false;
      return missed == i + 1 || a.cancelled || b.cancelled || b.departure - a.arrival < needed[i];
    }

    // How far the traveller is: past every ride that was caught and has arrived.
    var at = 0;
    while (at < rides.length && !rides[at].cancelled && missed != at && now >= rides[at].arrival) {
      if (at + 1 < rides.length && fails(at)) {
        at++;
        break;
      }
      at++;
    }
    if (aboard != null && aboard > at) at = aboard;
    if (at == rides.length) {
      return TrackStatus(
        plan,
        now >= arrival ? Stage.finished : Stage.changing,
        at - 1,
        rides,
        const [],
        arrival,
        Risk.safe,
        const [],
        null,
        live.age(now),
      );
    }
    final caught = missed != at && !rides[at].cancelled && (at == 0 || !fails(at - 1));
    final riding = aboard == at || caught && now >= rides[at].departure;

    final net = _network(live, now, math.max(arrival, now) + 4 * 3600);
    var risk = missed == at || rides.skip(at).any((r) => r.cancelled) ? Risk.broken : Risk.safe;
    final changes = <ChangeStatus>[];
    for (var i = math.max(0, riding ? at : at - 1); i + 1 < rides.length; i++) {
      final a = rides[i], b = rides[i + 1];
      final spare = b.departure - a.arrival - needed[i];
      final r = fails(i) ? Risk.broken : (spare < options.wantedSpare ? Risk.tight : Risk.safe);
      if (r.index > risk.index) risk = r;
      // Missing the change means to be a second too late for it.
      var late = b.cancelled ? a.arrival : math.max(a.arrival, a.arrival + spare + 1);
      if (i < at) late = math.max(late, now);
      final ways = a.cancelled ? const <Journey>[] : _after(net, plan, i, late, without: b.ride.run);
      changes.add(
        ChangeStatus(i, a.arrival, b.departure, needed[i], r, ways.firstOrNull, stays: plan.staysBefore(i + 1)),
      );
    }

    // What can be done from here.
    final same = _key(plan.rides.skip(at));
    final ways = [
      for (final w in _here(net, plan, rides, at, now, riding: riding, missed: missed == at))
        if (_key(w.rides) != same) w,
    ];
    final faster = ways.firstOrNull;
    return TrackStatus(
      plan,
      riding ? Stage.aboard : (at == 0 ? Stage.before : Stage.changing),
      at,
      rides,
      changes,
      arrival,
      risk,
      risk == Risk.safe ? const [] : ways.take(3).toList(),
      !plan.picked && risk != Risk.broken && faster != null && faster.arrival <= arrival - options.fasterBy
          ? faster
          : null,
      live.age(now),
    );
  }

  RideStatus _status(Ride r, LiveState live) {
    final now = live[r.run];
    final l = now ?? _known[r.run];
    if (l == null) return RideStatus(r, r.from.departure, r.to.arrival, live: false, cancelled: false);
    _known[r.run] = l;
    return RideStatus(
      r,
      r.from.departure + l.departure[r.board],
      r.to.arrival + l.arrival[r.alight],
      live: now != null,
      cancelled: l.cancelled || l.skipped[r.board] == 1 || l.skipped[r.alight] == 1,
    );
  }

  /// Seconds that the legs between two rides take, or those after the last one.
  static int _length(Iterable<Leg> legs) => legs.fold(
    0,
    (sum, l) =>
        sum +
        switch (l) {
          Walk(:final seconds) || Stay(:final seconds) => seconds,
          Ride() => 0,
        },
  );

  /// The legs after ride [i], up to the next one.
  static Iterable<Leg> _gap(Journey j, int i) =>
      j.legs.skip(j.legs.indexOf(j.rides[i]) + 1).takeWhile((l) => l is! Ride);

  static int _lastWalk(Journey j) => _length(_gap(j, j.rides.length - 1));

  Endpoint _place(Stay s) => placeOf?.call(s) ?? Endpoint.at(table, s.place, s.lat, s.lon);

  /// Where a way has to lead next: to the first of the pauses that lie ahead, or to the goal.
  Endpoint _target(List<Stay> ahead) => ahead.isEmpty ? goal : _place(ahead.first);

  /// Leads ways that end at the first of the pauses on to the goal, by way of the others.
  /// Nobody leaves before [now].
  List<Journey> _beyond(Network net, List<Journey> heads, List<Stay> ahead, int now, {Run? without}) {
    if (ahead.isEmpty) return heads;
    final stay = ahead.first, place = _place(stay), rest = ahead.sublist(1), router = Router(net, options.search);
    return _sorted([
      for (final head in heads.take(2))
        for (final tail in _beyond(
          net,
          [
            ..._sorted([
              ...router.leaving(
                place,
                _target(rest),
                math.max(now, head.arrival + stay.seconds + options.search.extraTransferTime),
                without: without,
              ),
              ?_onFoot(place, _target(rest), math.max(now, head.arrival + stay.seconds)),
            ]).take(1),
          ],
          rest,
          now,
        ))
          Journey(
            [...head.legs, stay, ...tail.legs],
            head.departure,
            tail.arrival,
            spare: math.min(head.spare, tail.spare),
          ),
    ]);
  }

  /// The way without any ride, when it is not too long.
  Journey? _onFoot(Endpoint from, Endpoint to, int time) {
    final walk = options.search.walk(walkTime(distance(from.lat, from.lon, to.lat, to.lon)));
    return walk > options.search.maxOnFoot ? null : Journey([Walk(walk, from.name, to.name)], time, time + walk);
  }

  /// Ways on for one who gets out of ride [i] of the plan at [time]. Pauses are kept, except for
  /// what is over of them [now].
  List<Journey> _after(Network net, Journey plan, int i, int time, {int now = 0, Run? without}) {
    final gap = _gap(plan, i), ahead = _ahead(plan, i), at = plan.rides[i].to;
    if (!gap.any((l) => l is Stay)) {
      final target = _target(ahead);
      return _beyond(net, _onward(net, at, target, math.max(now, time), without: without), ahead, now);
    }
    final walk = _length(gap.takeWhile((l) => l is Walk));
    final there = Journey([if (walk > 0) Walk(walk, at.name, ahead.first.place)], time, time + walk);
    return _beyond(net, [there], ahead, now, without: without);
  }

  /// The pauses that come after ride [i] of the plan.
  static List<Stay> _ahead(Journey plan, int i) => [
    ...plan.legs.skip(i < 0 ? 0 : plan.legs.indexOf(plan.rides[i]) + 1).whereType<Stay>(),
  ];

  Network _network(LiveState live, int now, int until) {
    final n = _net;
    if (n != null && identical(n.live, live) && n.base <= now && now - n.base < 1200 && n.until >= until) return n;
    return _net = Network.build(table, now - 60, until + 1800, live: live);
  }

  static String _key(Iterable<Ride> rides) => rides.map((r) => '${r.run}:${r.alight}').join(',');

  /// The best ways on, and those that leave after the best one. Earliest arrival first.
  List<Journey> _twice(Network net, int from, List<Journey> Function(int notBefore) find) {
    final out = _sorted(find(from));
    if (out.isEmpty || out.first.rides.isEmpty) return out;
    final r = out.first.rides.first;
    final next = find(r.from.departure + (net.live[r.run]?.departure[r.board] ?? 0) + 1);
    final seen = {for (final j in out) _key(j.rides)};
    return _sorted([...out, ...next.where((j) => seen.add(_key(j.rides)))]);
  }

  /// Earliest arrival first, without ways that take more changes and still arrive later.
  static List<Journey> _sorted(List<Journey> all) => [
    for (final w in all)
      if (!all.any((o) => o.transfers < w.transfers && o.arrival <= w.arrival)) w,
  ]..sort((a, b) => a.arrival != b.arrival ? a.arrival - b.arrival : a.transfers - b.transfers);

  /// Ways to [goal] for one who reaches a stop at [time].
  List<Journey> _onward(Network net, Call at, Endpoint goal, int time, {Run? without}) {
    final stops = [
      for (var s = 0; s < table.stopCount; s++)
        if (table.stopNames[s] == at.name && distance(table.lat[s], table.lon[s], at.lat, at.lon) < 60) s,
    ];
    if (stops.isEmpty) return const [];
    final router = Router(net, options.search);
    final out = _twice(
      net,
      time,
      (t) => router.onward({for (final s in stops) s: math.max(time, t)}, goal, without: without),
    );
    final walk = _walkTo(goal, stops);
    if (walk == null) return out;
    return _sorted([
      ...out,
      Journey([Walk(walk, at.name, goal.name)], time, time + walk),
    ]);
  }

  int? _walkTo(Endpoint goal, Iterable<int> stops) {
    int? best;
    for (final s in stops) {
      final w = goal.stops[s];
      if (w == null || options.search.walk(w) > options.search.maxWalk) continue;
      best = math.min(best ?? w, w);
    }
    return best == null ? null : options.search.walk(best);
  }

  /// Ways on from the present place: before the start, on board, or at a change. Each can
  /// be followed in place of the old plan.
  List<Journey> _here(
    Network net,
    Journey plan,
    List<RideStatus> rides,
    int at,
    int now, {
    required bool riding,
    required bool missed,
  }) {
    if (!riding && at > 0) {
      final gone = missed ? rides[at].ride.run : null;
      return _after(net, plan, at - 1, rides[at - 1].arrival, now: now, without: gone);
    }
    final ahead = _ahead(plan, riding ? at : -1), goal = _target(ahead);
    final router = Router(net, options.search);
    if (!riding) {
      // Not started yet: leave as planned, a few minutes earlier if there is time for that.
      final ways = _twice(net, math.max(now, plan.departure - 300), (t) => router.leaving(start, goal, t));
      return _beyond(net, ways, ahead, now);
    }
    // On board, every stop from here on is a place to change the plan, also those after the
    // planned one. Staying on to the end counts too.
    final r = rides[at].ride, l = _known[r.run], pattern = table.patternOf(r.run);
    final reach = <int, int>{}, position = <String, int>{};
    final out = <Journey>[];
    for (var i = r.board + 1; i < r.calls.length; i++) {
      final time = r.calls[i].arrival + (l?.arrival[i] ?? 0), s = pattern.stops[i];
      if (time < now || !pattern.canAlight(i) || l?.skipped[i] == 1 || reach.containsKey(s)) continue;
      reach[s] = time;
      position.putIfAbsent(table.stopNames[s], () => i);
      final walk = _walkTo(goal, [s]);
      if (walk != null) {
        out.add(
          Journey(
            [Ride.of(table, r.run, r.board, i), if (walk > 0) Walk(walk, table.stopNames[s], goal.name)],
            plan.departure,
            time + walk,
          ),
        );
      }
    }
    final staying = _sorted(out).take(1).toList();
    if (reach.isEmpty) return _beyond(net, staying, ahead, now);
    final onward = _twice(
      net,
      now,
      (t) => router.onward({for (final e in reach.entries) e.key: math.max(e.value, t)}, goal, without: r.run),
    );
    final ways = _sorted([
      ...staying,
      for (final w in onward)
        Journey([Ride.of(table, r.run, r.board, position[w.startName]!), ...w.legs], plan.departure, w.arrival),
    ]);
    return _beyond(net, ways, ahead, now);
  }
}

enum NoticeKind {
  /// Time to go to the first stop.
  leave,

  /// The stop to get off at comes next.
  getOff,

  /// The platform to leave from is another one than planned.
  track,

  /// The plan does not work any more. Comes with other ways.
  broken,

  /// A change became tight. Comes with the way on in case it fails.
  tight,

  /// A tight or broken plan works again.
  recovered,

  /// A clearly faster way exists.
  faster,

  /// Live data stopped: the times shown are planned ones.
  timetableOnly,

  /// Live data is back.
  liveAgain,
}

class Notice {
  Notice(this.kind, this.status, {this.change, this.ways = const [], this.ride, this.platform});

  final NoticeKind kind;
  final TrackStatus status;
  final ChangeStatus? change;
  final List<Journey> ways;

  /// The ride that [NoticeKind.leave], [NoticeKind.getOff] and [NoticeKind.track] speak of.
  final RideStatus? ride;

  /// Where that ride leaves now, or where it arrives.
  final String? platform;

  /// Urgent notices should ring; the others only change what the screen shows.
  bool get urgent => switch (kind) {
    NoticeKind.broken || NoticeKind.tight || NoticeKind.leave || NoticeKind.getOff || NoticeKind.track => true,
    _ => false,
  };
}

/// Decides when to disturb the traveller: only when there is something to decide, and once
/// per event. Mere delays never cause a notice, and a value that swings around a limit
/// causes one notice, not many.
class NoticePolicy {
  NoticePolicy([this.options = const TrackOptions()]);

  final TrackOptions options;

  /// Seconds between the notice and the moment to set out, or to get off. They may be changed
  /// while a journey is followed.
  int leaveAhead = 300, getOffAhead = 150;

  /// Platforms are told this long before the departure; earlier they may still change.
  static const trackAhead = 3600;

  final _said = <String>{};

  /// A state ends only when it is over by this many seconds.
  static const _calm = 60;

  Risk _risk = Risk.safe;
  int? _change;
  int _told = 0;
  String _faster = '';
  bool? _hadLive;

  /// With [now] it also tells when to set out and to get off, and with [trips], what the
  /// online source knows, when a platform changes.
  List<Notice> decide(TrackStatus s, {int? now, Map<Run, OnlineTrip> trips = const {}}) {
    if (s.finished) return const [];
    final out = <Notice>[if (now != null) ..._reminders(s, now, trips)];
    final worst = s.changes.where((c) => c.risk == s.risk && c.risk != Risk.safe).firstOrNull;
    final before = s.changes.where((c) => c.index == _change).firstOrNull;

    if (s.risk == Risk.broken) {
      if (_risk != Risk.broken || worst?.index != _change) {
        out.add(Notice(NoticeKind.broken, s, change: worst, ways: s.options));
      }
      _risk = Risk.broken;
      _change = worst?.index;
    } else if (_risk == Risk.broken && before != null && before.spare < _calm) {
      // Works again by a few seconds only: not worth a word yet.
    } else if (s.risk == Risk.tight) {
      final spare = worst!.spare;
      if (_risk != Risk.tight || worst.index != _change || spare <= _told - _calm) {
        out.add(Notice(NoticeKind.tight, s, change: worst, ways: [if (worst.backup != null) worst.backup!]));
        _told = spare;
      }
      _risk = Risk.tight;
      _change = worst.index;
    } else if (_risk == Risk.tight && before != null && before.spare < options.wantedSpare + _calm) {
      // Nearly enough time again.
    } else {
      // A tight change that lies behind needs no message.
      if (_risk == Risk.broken || _risk == Risk.tight && before != null) out.add(Notice(NoticeKind.recovered, s));
      _risk = Risk.safe;
      _change = null;
    }

    final f = s.faster;
    if (f != null) {
      final key = f.rides.map((r) => '${r.tripId} ${r.date}').join(',');
      if (key != _faster) out.add(Notice(NoticeKind.faster, s, ways: [f]));
      _faster = key;
    }
    if (_hadLive != null && _hadLive != s.hasLiveData) {
      out.add(Notice(s.hasLiveData ? NoticeKind.liveAgain : NoticeKind.timetableOnly, s));
    }
    _hadLive = s.hasLiveData;
    return out;
  }

  Iterable<Notice> _reminders(TrackStatus s, int now, Map<Run, OnlineTrip> trips) sync* {
    if (s.broken || s.rides.isEmpty) return;
    final r = s.rides[s.current];
    // A pause ends like the time before the start: one has to set out again.
    final pause = s.stage == Stage.changing && s.journey.staysBefore(s.current).isNotEmpty;
    if (s.stage == Stage.before || pause) {
      final go = r.departure - s.journey.walkTo(s.current);
      if (now >= go - leaveAhead && now < r.departure && _said.add('leave ${pause ? s.current : ''}')) {
        yield Notice(NoticeKind.leave, s, ride: r, platform: trips[r.ride.run]?.tracks[r.ride.board]?.$1);
      }
    }
    if (s.stage == Stage.aboard && now >= r.arrival - getOffAhead && _said.add('off ${s.current}')) {
      yield Notice(NoticeKind.getOff, s, ride: r, platform: trips[r.ride.run]?.tracks[r.ride.alight]?.$1);
    }
    for (final (i, x) in s.rides.indexed.skip(s.stage == Stage.aboard ? s.current + 1 : s.current)) {
      final (track, planned) = trips[x.ride.run]?.tracks[x.ride.board] ?? ('', null);
      if (planned == null || x.departure - now > trackAhead) continue;
      // Back to the planned platform is news too, but only for one who heard of the other.
      final key = '$i', last = _track[key] ?? planned;
      if (track == last) continue;
      _track[key] = track;
      yield Notice(NoticeKind.track, s, ride: x, platform: track);
    }
  }

  final _track = <String, String>{};

  /// What was told of this journey, for one who goes on in another process. Rides go by their place in
  /// the journey: the numbers of runs may be others there.
  Map<String, Object> toJson() => {
    'said': [..._said],
    'risk': _risk.name,
    'change': ?_change,
    'told': _told,
    'faster': _faster,
    'live': ?_hadLive,
    'track': _track,
  };

  /// Takes up what [toJson] gave.
  void restore(Map<String, dynamic> j) {
    _said.addAll((j['said'] as List<dynamic>).cast<String>());
    _risk = Risk.values.byName(j['risk'] as String);
    _change = j['change'] as int?;
    _told = j['told'] as int;
    _faster = j['faster'] as String;
    _hadLive = j['live'] as bool?;
    _track.addAll((j['track'] as Map<String, dynamic>).cast<String, String>());
  }
}
