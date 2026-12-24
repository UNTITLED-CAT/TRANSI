import 'dart:math' as math;
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

import 'data.dart';
import 'online.dart';

/// Until when an urgent notice is of use: "leave" until the departure, "get off" until the arrival.
/// Null: as long as the journey is followed.
int? usefulUntil(NoticeKind kind, TrackStatus s, int now) {
  final times = switch (kind) {
    NoticeKind.leave || NoticeKind.track => s.rides.map((r) => r.departure),
    NoticeKind.getOff => s.rides.map((r) => r.arrival),
    _ => const <int>[],
  };
  final next = times.where((t) => t >= now).firstOrNull;
  return next == null ? null : next + 60;
}

/// Keeps one journey up to date. The app and the background service both use it, so they
/// never disagree.
class Follower {
  Follower(this.table, PlaceIndex index, this.online, this.followed)
    : book = null,
      journey = followed.journey.rebind(table),
      _options = TrackOptions(search: followed.filters.options) {
    _tracker = Tracker(
      table,
      followed.from.endpoint(index),
      followed.to.endpoint(index),
      _options,
      (stay) => PlaceRef(stay.place, stay.lat, stay.lon).endpoint(index),
    );
    policy = NoticePolicy(_options);
  }

  /// For a journey through places that no timetable on the phone has. Its trips lie in [book], which
  /// grows with the ways on for every change.
  Follower.far(TripBook this.book, this.online, this.followed)
    : table = book.table,
      _options = TrackOptions(search: followed.filters.options) {
    _bind();
    _hear();
    policy = NoticePolicy(_options);
  }

  Timetable table;
  final TripBook? book;
  final Online online;

  Followed followed;

  /// Null when the timetable at hand has no such trips any more.
  Journey? journey;
  final TrackOptions _options;
  late Tracker _tracker;
  late NoticePolicy policy;

  /// Takes up what has come into the book.
  void _bind() {
    final old = _bound == 0 ? null : _tracker, book = this.book!;
    table = book.table;
    _bound = book.version;
    journey = followed.journey.rebind(table);
    // As far as one walks. The usual radius would leave out stops that the source leads to.
    Endpoint end(PlaceRef p) =>
        Endpoint.at(table, p.name, p.lat, p.lon, radius: math.max(700, _options.search.maxWalk * .95));
    _tracker = Tracker(table, end(followed.from), end(followed.to), _options);
    if (old != null) _tracker.takeOver(old);
    trips.removeWhere(
      (run, t) => (t.live?.arrival.length ?? table.patternOf(run).length) != table.patternOf(run).length,
    );
  }

  int _bound = 0;

  /// What the online source said about the rides, by run.
  final trips = <Run, OnlineTrip>{};
  int fetched = 0;

  /// Asks for the rides that still matter. Trips far ahead have no live data yet.
  /// With [ahead] the ways on for every change are fetched too, else only for those that may fail.
  Future<void> refresh(int now, {bool ahead = true}) async {
    if (journey == null) return;
    var any = false;
    if (book != null) {
      any = await _complete(now);
      any = await _waysOn(now, ahead: ahead) || any;
      if (book!.version != _bound) _bind();
    }
    for (final ride in journey!.rides) {
      // One who only starts to follow does not know yet how late a ride is that should have ended.
      final known = trips[ride.run], late = known == null ? 7200 : known.live?.arrival[ride.alight] ?? 0;
      if (ride.to.arrival + late < now - 60 || ride.from.departure > now + 3 * 3600) continue;
      // What only comes later does not change every half a minute.
      final own = 'live ${ride.run}';
      if (ride.from.departure > now + 1200 && now - (_asked[own] ?? 0) < 120) continue;
      final asked = online.answered;
      var t = await online.trip(table, ride, id: trips[ride.run]?.id ?? (book == null ? null : ride.tripId));
      // The source calls it by another name since it renewed its timetable.
      if (t == null && book != null && online.answered > asked) t = await online.trip(table, ride);
      if (t == null) continue;
      _asked[own] = now;
      trips[ride.run] = t;
      any = true;
    }
    if (any) fetched = now;
  }

  /// Fetches the rides of the journey with all their stops and their way, once.
  Future<bool> _complete(int now) async {
    var any = false;
    for (final r in journey!.rides) {
      if (book![r.tripId]?.isWhole ?? true) continue;
      if (now - (_asked[r.tripId] ?? 0) < 600) continue;
      _asked[r.tripId] = now;
      final answer = await online.get(tripPath(r.tripId));
      final whole = answer == null ? null : readWhole(answer, r.tripId);
      if (whole == null) continue;
      book!.addWhole(whole);
      any = true;
    }
    return any;
  }

  /// When something was asked for last, by what it was.
  final _asked = <String, int>{};

  /// Looks for the ways on from every change that lies ahead, as if it had failed, and keeps them in
  /// the book: there they are at hand when the internet is not. About 6 KB for each change.
  Future<bool> _waysOn(int now, {required bool ahead}) async {
    final s = check(now);
    if (s == null || s.finished || s.rides.isEmpty) return false;
    var any = false;
    Future<void> ask(String what, double lat, double lon, int time) async {
      // The nearer it is, the more a new answer is worth.
      final soon = s.broken
          ? 120
          : switch (time - now) {
              < 2400 => 300,
              < 3 * 3600 => 900,
              _ => 2 * 3600,
            };
      if (now - (_asked[what] ?? 0) < soon) return;
      final to = followed.to;
      final answer = await online.get(planPath(lat, lon, to.lat, to.lon, time, options: _options.search));
      if (answer == null) return;
      _asked[what] = now;
      for (final way in readPlan(answer, '', to.name)) {
        book!.addWay(way, now);
      }
      any = true;
    }

    if (s.stage == Stage.before && ahead) {
      await ask('start', followed.from.lat, followed.from.lon, math.max(now, journey!.departure));
    }
    // At a change that has failed already the last ride is behind.
    for (var i = s.stage == Stage.aboard ? s.current : math.max(0, s.current - 1); i + 1 < s.rides.length; i++) {
      final change = s.changes.where((c) => c.index == i).firstOrNull;
      if (!ahead && change != null && change.spare >= _options.search.calm) continue;
      final r = s.rides[i];
      await ask('$i ${r.ride.tripId}', r.ride.to.lat, r.ride.to.lon, math.max(now, r.arrival));
    }
    if (any) _hear();
    return any;
  }

  /// Takes up the delays and platforms that came with the ways in the book.
  void _hear() {
    if (book!.version != _bound) _bind();
    for (final r in book!.heard.values) {
      final run = book!.runOf(r.ride.tripId);
      if (run == null) continue;
      if (r.over(Ride.of(table, run, 0, table.patternOf(run).length - 1)) case final t?) trips[run] = t;
    }
    fetched = math.max(fetched, book!.heardAt);
  }

  /// The delays to reckon with: [region] where it is known, and the rides themselves.
  LiveState live(LiveState region, int now) {
    // The runs of a book have nothing to do with those of the region.
    if (book != null) region = const LiveState.none();
    final fresh = region.isFresh(now);
    if (fetched == 0 || now - fetched > LiveState.maxAge) return region;
    return LiveState(fetched, {
      if (fresh) ...region.runs,
      for (final e in trips.entries)
        if (e.value.live case final l?) e.key: l,
    });
  }

  TrackStatus? check(int now, {LiveState region = const LiveState.none()}) {
    final j = journey;
    if (j == null) return null;
    return _tracker.check(j, now, live(region, now), aboard: followed.aboard, missed: followed.missed);
  }

  /// Goes on with what [old] knew about trips that are here as well.
  void takeOver(Follower old) {
    if ((old.book == null) != (book == null)) return;
    for (final MapEntry(key: run, value: t) in old.trips.entries) {
      final trip = run >> 6;
      if (trip >= table.tripIds.length || table.tripIds[trip] != old.table.tripIds[trip]) continue;
      if (t.live != null && t.live!.arrival.length != table.patternOf(run).length) continue;
      trips[run] = t;
      fetched = old.fetched;
    }
  }

  /// Whether [other] follows the very same trips.
  bool isSameWay(Follower other) => journey != null && way == other.way;

  /// The trips of the journey, by names that mean the same in every process.
  String? get way => journey?.rides.map((r) => '${r.tripId} ${r.date}').join(',');

  /// Until when nothing has to be watched: null close to the start and on the way. In between a look
  /// every few hours takes in what has changed, and one after midnight, when tomorrow is today.
  int? restUntil(TrackStatus s, int now) {
    final start = s.journey.departure;
    if (s.stage != Stage.before || start - now < 5400) return null;
    final midnight = now - (now + localOffset(now)) % 86400 + 86400 + 30;
    return [start - 4500, now + 3 * 3600, midnight].reduce(math.min);
  }

  /// Seconds until the next look: often near a change, seldom long before the start.
  int pause(TrackStatus s, int now) {
    if (s.stage == Stage.before && s.rides.isNotEmpty && s.rides.first.departure - now > 1800) return 180;
    final next = [
      for (final r in s.rides) ...[r.departure, r.arrival],
    ].where((t) => t > now).fold(1 << 40, (int a, int b) => a < b ? a : b);
    return next - now < 420 || s.risk != Risk.safe ? 30 : 60;
  }

  /// For handing the fetched state from the service to the screen.
  Map<String, Object> pack() => {
    'fetched': fetched,
    'book': ?book?.version,
    'trips': [
      for (final e in trips.entries)
        {
          'run': e.key,
          'id': e.value.id,
          'name': e.value.name,
          'off': e.value.live?.cancelled ?? false,
          if (e.value.live case final l?) ...{
            'arr': l.arrival.toList(),
            'dep': l.departure.toList(),
            'skip': l.skipped.toList(),
          },
          'tracks': [
            for (final c in e.value.tracks.entries) [c.key, c.value.$1, c.value.$2],
          ],
        },
    ],
  };

  void unpack(Map<dynamic, dynamic> m) {
    if ((m['fetched'] as int) <= fetched) return;
    fetched = m['fetched'] as int;
    for (final x in m['trips'] as List<dynamic>) {
      final t = x as Map<dynamic, dynamic>, arr = t['arr'] as List<dynamic>?;
      trips[t['run'] as int] = OnlineTrip(
        t['id'] as String,
        t['name'] as String,
        arr == null
            ? null
            : RunLive(
                Int32List.fromList(arr.cast<int>()),
                Int32List.fromList((t['dep'] as List<dynamic>).cast<int>()),
                Uint8List.fromList((t['skip'] as List<dynamic>).cast<int>()),
                cancelled: t['off'] as bool,
              ),
        {
          for (final c in t['tracks'] as List<dynamic>)
            (c as List<dynamic>)[0] as int: (c[1] as String, c[2] as String?),
        },
      );
    }
  }
}
