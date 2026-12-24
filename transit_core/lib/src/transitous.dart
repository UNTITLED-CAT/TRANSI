import 'dart:math' as math;
import 'dart:typed_data';

import 'journey.dart';
import 'live.dart';
import 'router.dart' show SearchOptions;
import 'timetable.dart';

/// Reads answers of the Transitous API: https://transitous.org. It knows what the offline
/// pack does not: platforms, train numbers, and the delays of a few chosen trips for a few
/// kilobytes. This file holds no network code, it only names paths and reads answers.

/// Departures around a point. About 4 KB for 20 of them. With [trainsOnly] trams and buses are
/// left out: beside a large station they would take nearly all the places in the answer.
String departuresPath(double lat, double lon, int from, {int count = 20, int radius = 250, bool trainsOnly = false}) =>
    '/api/v6/stoptimes?center=${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}'
    '&radius=$radius&n=$count&time=${isoTime(from)}${trainsOnly ? '&mode=RAIL' : ''}';

/// One whole trip. About 7 KB.
String tripPath(String id) => '/api/v6/trip?tripId=${Uri.encodeQueryComponent(id)}';

String isoTime(int time) =>
    '${DateTime.fromMillisecondsSinceEpoch(time * 1000, isUtc: true).toIso8601String().substring(0, 19)}Z';

int? timeOf(Object? s) {
  final t = s is String ? DateTime.tryParse(s) : null;
  return t == null ? null : t.millisecondsSinceEpoch ~/ 1000;
}

/// A line that only the online source knows, with its own colour: the same number stands for
/// another line in every city.
class OnlineLine extends Line {
  OnlineLine(String name, this.kind, this.colour, [String operator = '']) : super(name, -1, operator);

  final Mode kind;

  /// 0xRRGGBB as the operator uses it, or null.
  final int? colour;

  @override
  Mode get mode => kind;
}

/// A departure or a call of a trip as the online source sees it.
class OnlineCall {
  OnlineCall._(
    Map<String, dynamic> place, {
    this.tripId = '',
    this.name = '',
    this.headsign = '',
    this.kind = '',
    this.colour,
    this.live = false,
    bool off = false,
  }) : place = place['name'] as String? ?? '',
       stopId = place['stopId'] as String? ?? '',
       stationId = place['parentId'] as String? ?? '',
       lat = (place['lat'] as num).toDouble(),
       lon = (place['lon'] as num).toDouble(),
       plannedArrival = timeOf(place['scheduledArrival']),
       arrival = timeOf(place['arrival']),
       plannedDeparture = timeOf(place['scheduledDeparture']),
       departure = timeOf(place['departure']),
       plannedTrack = place['scheduledTrack'] as String?,
       track = place['track'] as String?,
       cancelled = off || place['cancelled'] == true;

  final String tripId;

  /// Such as "RE1 (19677)" or "ICE 267": trains carry their number.
  final String name;
  final String headsign;

  /// Kind of transport in the words of the source: TRAM, BUS, REGIONAL_RAIL and so on.
  final String kind;

  /// 0xRRGGBB as the operator uses it, or null.
  final int? colour;

  /// Name of the stop.
  final String place;

  /// The stop and its station as the source calls them, or empty.
  final String stopId, stationId;
  final double lat, lon;
  final int? plannedArrival, arrival, plannedDeparture, departure;
  final String? plannedTrack, track;

  /// The source follows this trip now. False: its times are planned ones.
  final bool live;
  final bool cancelled;

  bool get trackChanged => track != null && plannedTrack != null && track != plannedTrack;

  /// Whether this may be a line of the pack. Long-distance trains go by line number in the
  /// pack and by train number here, so only their kind is compared.
  bool isLine(String line, Mode mode) {
    final mine = _plain(line), other = _plain(name.replaceFirst(RegExp(r'\s*\(.*'), ''));
    if (mine == other) return true;
    return mode == Mode.longDistance && _kind(mine) == _kind(other) && _kind(mine).isNotEmpty;
  }

  static String _plain(String s) => s.replaceAll(' ', '').toUpperCase();
  static String _kind(String s) => RegExp('^[A-Z]+').stringMatch(s) ?? '';
}

List<OnlineCall> readDepartures(Map<String, dynamic> answer) => [
  for (final s in answer['stopTimes'] as List<dynamic>? ?? const [])
    if (s case {'place': final Map<String, dynamic> place, 'tripId': final String id})
      OnlineCall._(
        place,
        tripId: id,
        name: s['displayName'] as String? ?? '',
        headsign: s['headsign'] as String? ?? '',
        kind: s['mode'] as String? ?? '',
        colour: int.tryParse(s['routeColor'] as String? ?? '', radix: 16),
        live: s['realTime'] == true,
        off: s['cancelled'] == true || s['tripCancelled'] == true,
      ),
];

/// Departures that may be [ride], the likeliest first. Two trains of one kind can leave
/// within a minute, so [readTrip] has the last word.
List<OnlineCall> candidates(List<OnlineCall> calls, Ride ride) {
  final from = ride.from;
  (int, double) off(OnlineCall c) =>
      (((c.plannedDeparture ?? 0) - from.departure).abs() ~/ 30, distance(c.lat, c.lon, from.lat, from.lon));
  final out = [
    for (final c in calls)
      if (c.isLine(ride.line, ride.mode) && off(c).$1 <= 3 && off(c).$2 < 400) c,
  ];
  out.sort((a, b) {
    final x = off(a), y = off(b);
    return x.$1 != y.$1 ? x.$1 - y.$1 : x.$2.compareTo(y.$2);
  });
  return out;
}

/// What the online source says about one trip of the pack.
class OnlineTrip {
  OnlineTrip(this.id, this.name, this.live, this.tracks);

  final String id, name;

  /// Null when the source does not follow the trip now, for instance hours before it starts.
  final RunLive? live;

  /// Platform now and as planned, by position in the pattern of the pack.
  final Map<int, (String now, String? planned)> tracks;
}

/// The number of a train as the station announces it: "19677" of "RE1 (19677)", "267" of
/// "ICE 267". Null for trams and buses.
String? trainNumber(String name) {
  final m = RegExp(r'\((\d+)\)$|^(?:ICE|IC|EC|ECE|TGV|NJ|EN|RJX?) (\d+)$').firstMatch(name);
  return m?[1] ?? m?[2];
}

/// All stops of one leg in the answer to [tripPath].
List<OnlineCall> readCalls(Map<String, dynamic> leg) => [
  for (final p in [leg['from'], ...(leg['intermediateStops'] as List<dynamic>? ?? const []), leg['to']])
    OnlineCall._(p as Map<String, dynamic>, live: leg['realTime'] == true, off: leg['cancelled'] == true),
];

/// Lays a trip of the online source over [ride]. Null when it is another trip: it has to
/// call where the traveller gets on and off, at the planned times.
OnlineTrip? readTrip(Map<String, dynamic> answer, Timetable table, Ride ride, {String id = ''}) {
  final legs = answer['legs'] as List<dynamic>? ?? const [];
  if (legs.isEmpty) return null;
  final leg = legs.first as Map<String, dynamic>;
  return _lay(
    readCalls(leg),
    ride,
    id,
    leg['displayName'] as String? ?? '',
    live: leg['realTime'] == true,
    off: leg['cancelled'] == true,
  );
}

OnlineTrip? _lay(
  List<OnlineCall> calls,
  Ride ride,
  String id,
  String name, {
  required bool live,
  required bool off,
  bool isPart = false,
}) {
  final n = ride.calls.length, found = <int, OnlineCall>{};
  var next = 0;
  for (var i = 0; i < n; i++) {
    final c = ride.calls[i];
    for (var k = next; k < calls.length; k++) {
      final o = calls[k];
      final apart = [
        if (o.plannedDeparture case final t?) (t - c.departure).abs(),
        if (o.plannedArrival case final t?) (t - c.arrival).abs(),
      ].fold(1 << 30, math.min);
      if (apart <= 90 && distance(o.lat, o.lon, c.lat, c.lon) < 600) {
        found[i] = o;
        next = k + 1;
        break;
      }
    }
  }
  if (isPart ? found.length < 2 : !found.containsKey(ride.board) || !found.containsKey(ride.alight)) return null;

  RunLive? state;
  if (live || off || found.values.any((c) => c.cancelled)) {
    final arr = Int32List(n), dep = Int32List(n), skip = Uint8List(n);
    final first = found[found.keys.first]!;
    var late = _late(first.plannedDeparture, first.departure) ?? _late(first.plannedArrival, first.arrival) ?? 0;
    var last = -1 << 40;
    for (var i = 0; i < n; i++) {
      final o = found[i], c = ride.calls[i];
      if (o != null && o.cancelled) skip[i] = 1;
      var a = late = _late(o?.plannedArrival, o?.arrival) ?? late;
      var d = late = _late(o?.plannedDeparture, o?.departure) ?? late;
      // Times may not run backwards, whatever the source says.
      if (c.arrival + a < last) a = last - c.arrival;
      last = c.arrival + a;
      if (c.departure + d < last) d = last - c.departure;
      last = c.departure + d;
      arr[i] = a;
      dep[i] = d;
    }
    state = RunLive(arr, dep, skip, cancelled: off || skip.every((s) => s == 1));
  }
  return OnlineTrip(id, name, state, {
    for (final e in found.entries)
      if (e.value.track case final track?) e.key: (track, e.value.plannedTrack),
  });
}

int? _late(int? planned, int? real) => planned == null || real == null ? null : real - planned;

// Places and ways beyond the pack -----------------------------------------------------------

/// Stops by name, all over the country. About 1.5 KB. The nearest to [lat], [lon] come first.
String placesPath(String text, double lat, double lon) =>
    '/api/v1/geocode?text=${Uri.encodeQueryComponent(text)}&type=STOP&language=de'
    '&place=${lat.toStringAsFixed(3)},${lon.toStringAsFixed(3)}';

/// A stop that the online source knows.
class OnlinePlace {
  const OnlinePlace(this.name, this.city, this.lat, this.lon);

  final String name;

  /// The town, which the name of a stop often leaves out. May be empty.
  final String city;
  final double lat, lon;

  /// The name that says where it is: "Rathaus, Hamburg".
  String get full {
    final first = city.split(RegExp('[ ,(]')).first;
    return city.isEmpty || name.contains(first) ? name : '$name, $city';
  }
}

List<OnlinePlace> readPlaces(List<dynamic> answer) {
  final out = <OnlinePlace>[];
  for (final p in answer.whereType<Map<String, dynamic>>()) {
    final city = [
      for (final a in p['areas'] as List<dynamic>? ?? const [])
        if (a case {'default': true, 'name': final String name}) name,
    ].firstOrNull;
    final place = OnlinePlace(
      p['name'] as String,
      city ?? '',
      (p['lat'] as num).toDouble(),
      (p['lon'] as num).toDouble(),
    );
    // One station often has several entries.
    if (out.any((o) => o.full == place.full || distance(o.lat, o.lon, place.lat, place.lon) < 60)) continue;
    out.add(place);
  }
  return out;
}

/// Kinds of transport in the words of the source.
const _kinds = {
  Mode.tram: ['TRAM'],
  Mode.subway: ['SUBWAY'],
  Mode.suburban: ['SUBURBAN'],
  Mode.regional: ['REGIONAL_RAIL', 'REGIONAL_FAST_RAIL'],
  Mode.longDistance: ['HIGHSPEED_RAIL', 'LONG_DISTANCE', 'NIGHT_RAIL', 'COACH'],
  Mode.bus: ['BUS'],
  Mode.ferry: ['FERRY'],
  Mode.other: ['FUNICULAR', 'AERIAL_LIFT'],
};

Mode modeOf(String kind) =>
    _kinds.entries.where((e) => e.value.contains(kind)).map((e) => e.key).firstOrNull ?? Mode.other;

/// Ways from place to place, all over the country. 4-10 KB.
String planPath(
  double fromLat,
  double fromLon,
  double toLat,
  double toLon,
  int time, {
  bool arrive = false,
  SearchOptions options = const SearchOptions(),
  int count = 5,
}) {
  String at(double lat, double lon) => '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';
  final kinds = [
    for (final e in _kinds.entries)
      if (!options.avoid.contains(e.key)) ...e.value,
  ];
  return '/api/v6/plan?fromPlace=${at(fromLat, fromLon)}&toPlace=${at(toLat, toLon)}&time=${isoTime(time)}'
      '&arriveBy=$arrive&numItineraries=$count&maxTransfers=${options.maxTransfers}'
      '${options.avoid.isEmpty ? '' : '&transitModes=${kinds.join(',')}'}'
      '${options.extraTransferTime > 0 ? '&additionalTransferTime=${options.extraTransferTime ~/ 60}' : ''}'
      '&maxPreTransitTime=${options.maxWalk}&maxPostTransitTime=${options.maxWalk}'
      '${options.walkFactor == 1 ? '' : '&pedestrianSpeed=${(1.2 / options.walkFactor).toStringAsFixed(2)}'}'
      '&detailedLegs=false&detailedTransfers=false';
}

/// A ride of an online way.
class OnlineRide {
  OnlineRide._(this.ride, this.name, this.line, this.calls, this.live, this.cancelled);

  /// Its run is -1: the pack does not know it. Of its stops only the first and the last are there.
  final Ride ride;

  /// "RE1 (19677)", where the [line] is only "RE1".
  final String name;
  final OnlineLine line;

  /// From where the traveller gets on to where they get off.
  final List<OnlineCall> calls;
  OnlineCall get from => calls.first;
  OnlineCall get to => calls.last;
  final bool live, cancelled;

  int get departure => from.departure ?? ride.from.departure;
  int get arrival => to.arrival ?? to.departure ?? ride.to.arrival;

  /// What this says about [other], the same trip in a timetable, where it may have more stops.
  OnlineTrip? over(Ride other) => _lay(calls, other, ride.tripId, name, live: live, off: cancelled, isPart: true);
}

/// A way that was found online. Its trips are not in the pack: a [TripBook] takes them in.
class OnlineJourney {
  OnlineJourney(this.way, this.rides);

  /// The same as a way from the pack, with the delays in its start and end.
  final Journey way;
  final List<OnlineRide> rides;
}

/// Reads the ways from [from] to [to]: the source calls them START and END.
List<OnlineJourney> readPlan(Map<String, dynamic> answer, String from, String to) {
  final out = <OnlineJourney>[];
  for (final i in (answer['itineraries'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>()) {
    final legs = <Leg>[], rides = <OnlineRide>[];
    var spare = Journey.noChange, walked = 0;
    for (final l in (i['legs'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final a = l['from'] as Map<String, dynamic>, b = l['to'] as Map<String, dynamic>;
      if (l['mode'] == 'WALK') {
        walked = (l['duration'] as num? ?? 0).toInt();
        String name(Map<String, dynamic> p) => switch (p['name']) {
          'START' => from,
          'END' => to,
          final n => n as String? ?? '',
        };
        // A change on the spot has no length.
        if (walked > 0) legs.add(Walk(walked, name(a), name(b)));
        continue;
      }
      final live = l['realTime'] == true, name = (l['displayName'] ?? l['routeShortName'] ?? '?') as String;
      final all = readCalls(l), start = all.first, end = all.last;
      final line = OnlineLine(
        name.replaceFirst(RegExp(r' \(\d+\)$'), ''),
        modeOf(l['mode'] as String),
        int.tryParse(l['routeColor'] as String? ?? '', radix: 16),
        l['agencyName'] as String? ?? '',
      );
      Call call(OnlineCall c) {
        final at = c.plannedDeparture ?? c.plannedArrival!;
        return Call(c.place, c.lat, c.lon, c.plannedArrival ?? at, at);
      }

      final ride = OnlineRide._(
        Ride(
          -1,
          l['tripId'] as String? ?? '',
          '',
          line.name,
          line.mode,
          l['headsign'] as String? ?? '',
          0,
          1,
          [call(start), call(end)],
          departure: start.departure,
          arrival: end.arrival ?? end.departure,
          own: line,
        ),
        name,
        line,
        all,
        live,
        l['cancelled'] == true,
      );
      if (rides.isNotEmpty) spare = math.min(spare, ride.departure - rides.last.arrival - walked);
      walked = 0;
      rides.add(ride);
      legs.add(ride.ride);
    }
    if (legs.isEmpty) continue;
    out.add(OnlineJourney(Journey(legs, timeOf(i['startTime'])!, timeOf(i['endTime'])!, spare: spare), rides));
  }
  return out;
}
