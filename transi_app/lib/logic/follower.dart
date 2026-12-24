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
  Follower(this.table, this.index, this.online, this.followed)
    : journey = followed.journey.rebind(table),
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

  final Timetable table;
  final PlaceIndex index;
  final Online online;

  Followed followed;

  /// Null when the timetable at hand has no such trips any more.
  Journey? journey;
  final TrackOptions _options;
  late final Tracker _tracker;
  late NoticePolicy policy;

  /// What the online source said about the rides, by run.
  final trips = <Run, OnlineTrip>{};
  int fetched = 0;

  /// Asks for the rides that still matter. Trips far ahead have no live data yet.
  Future<void> refresh(int now) async {
    final j = journey;
    if (j == null) return;
    var any = false;
    for (final ride in j.rides) {
      final late = trips[ride.run]?.live?.arrival[ride.alight] ?? 0;
      if (ride.to.arrival + late < now - 60 || ride.from.departure > now + 3 * 3600) continue;
      final t = await online.trip(table, ride, id: trips[ride.run]?.id);
      if (t == null) continue;
      trips[ride.run] = t;
      any = true;
    }
    if (any) fetched = now;
  }

  /// The delays to reckon with: [region] where it is known, and the rides themselves.
  LiveState live(LiveState region, int now) {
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
