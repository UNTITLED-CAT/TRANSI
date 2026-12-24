import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path_provider/path_provider.dart';
import 'package:transit_core/transit_core.dart';

import 'boards.dart';
import 'cells.dart';
import 'clock.dart';
import 'data.dart';
import 'online.dart';
import 'words.dart';

/// A stop on the map that only the internet knows.
class FarPlace {
  const FarPlace(this.ref, this.calls);

  FarPlace.of(OnlinePlatforms p) : this(PlaceRef(p.name, p.lat, p.lon), _callsOf(p));

  factory FarPlace.fromJson(List<dynamic> j) =>
      FarPlace(PlaceRef(j[0] as String, (j[1] as num).toDouble(), (j[2] as num).toDouble()), j[3] as int);

  final PlaceRef ref;

  /// About as many departures as a stop of this kind has in the timetable of a region: the map
  /// shows the busy ones from farther away.
  final int calls;

  List<Object> toJson() => [ref.name, ref.lat, ref.lon, calls];

  static int _callsOf(OnlinePlatforms p) {
    if (p.modes.any((m) => m.isRail || m == Mode.subway)) return 5000;
    if (p.modes.contains(Mode.tram)) return p.count > 4 ? 3500 : 1500;
    return p.count > 4 ? 900 : 300;
  }
}

/// A vehicle that only the internet knows, under a number that no run of a timetable has.
typedef FarRun = ({Run run, OnlineRun online, RunMotion motion});

/// What runs where the phone has no timetable: the vehicles in the part of the map that somebody
/// looks at, the stops there and the next departures. All of it comes from the internet, in any
/// country that the source knows.
class Beyond {
  Beyond(this.online, this.dir);

  static Future<Beyond> open(Online online) async =>
      Beyond(online, Directory('${(await getApplicationSupportDirectory()).path}/stops'));

  final Online online;

  /// Keeps the stops, so that they are there without the internet too.
  final Directory dir;

  /// Told when there is something new.
  void Function()? onNews;

  /// Numbers of [Run] below this belong to trips of the source. -1 stands for any unknown one.
  static const _firstRun = -2;
  static bool isFar(Run run) => run <= _firstRun;

  /// From which zoom on vehicles and stops are fetched. Farther away there would be too many.
  /// Who wants to save data has to come closer.
  static const trafficFrom = 12.0, trafficSaving = 13.0, stopsFrom = 12.4;

  /// Seconds that an answer reaches ahead.
  static const _ahead = 900;

  /// So long an answer may be used before the next one, in seconds, when data are to be saved.
  static const _rest = 600;

  /// The cells without a timetable that the last answer is for.
  Set<Cell> cells = const {};
  List<FarRun> runs = const [];

  /// When the source was asked for [runs].
  int time = 0;

  /// The part of the map that the last answer is for.
  ({double south, double west, double north, double east})? _area;
  int _tried = 0;
  bool _busy = false;

  /// Changes with everything that is new here.
  int version = 0;

  final _numbers = <String, Run>{};
  final _tiles = <(int, int), List<FarPlace>>{};
  final _asked = <(int, int), int>{};
  Map<PlaceRef, List<BoardRow>> _rows = const {};
  Map<PlaceRef, Directions> _directions = const {};
  List<FarPlace> _places = const [];

  /// Stops in the [cells].
  List<FarPlace> get places => _places;

  /// Whether the delays are old by now.
  bool get isOld => now() - time > LiveState.maxAge;

  OnlineRun? find(Run run) => runs.where((r) => r.run == run).firstOrNull?.online;

  /// Whether the online source stands in for a timetable here. Shares of the world.
  bool isAt(double x, double y) => cells.contains(((x * 1024).floor(), (y * 1024).floor()));

  /// The next departures of a place, or null when it is not one of [places].
  List<BoardRow>? rows(PlaceRef place) => _rows[place];
  Directions? directions(PlaceRef place) => _directions[place];

  /// The map shows this part of the world, and the phone has nothing for the [missing] cells there.
  /// With [every] the delays are fetched anew after so many seconds.
  Future<void> look(
    double zoom,
    double west,
    double north,
    double east,
    double south,
    Set<Cell> missing, {
    required bool traffic,
    int? every,
  }) async {
    if (missing.isEmpty) {
      if (cells.isEmpty) return;
      cells = const {};
      runs = const [];
      _area = null;
      _arrange();
      return;
    }
    if (!online.allowed) {
      // The stops that were seen before.
      if (cells.length != missing.length || !cells.containsAll(missing)) {
        cells = missing;
        runs = const [];
        _area = null;
        if (zoom >= stopsFrom) await _stops(west, north, east, south, missing);
        _arrange();
      }
      return;
    }
    await Future.wait([
      if (zoom >= stopsFrom) _stops(west, north, east, south, missing),
      if (traffic && zoom >= (every == null ? trafficSaving : trafficFrom))
        _traffic(zoom, west, north, east, south, missing, every),
    ]);
  }

  Future<void> _traffic(
    double zoom,
    double west,
    double north,
    double east,
    double south,
    Set<Cell> missing,
    int? every,
  ) async {
    // Only as much as the missing cells need.
    double edge(Iterable<int> all, int Function(int, int) most) => all.reduce(most) / 1024;
    final w = math.max(west, edge(missing.map((c) => c.$1), math.min));
    final e = math.min(east, edge(missing.map((c) => c.$1 + 1), math.max));
    final n = math.max(north, edge(missing.map((c) => c.$2), math.min));
    final s = math.min(south, edge(missing.map((c) => c.$2 + 1), math.max));
    final t = now();
    final (up, left) = Streets.unproject(w, n);
    final (down, right) = Streets.unproject(e, s);
    final seen = switch (_area) {
      final a? => a.south <= down && a.west <= left && a.north >= up && a.east >= right && cells.containsAll(missing),
      null => false,
    };
    if (_busy || seen && t - time < (every ?? _rest)) return;
    // Also a failed try counts, or a phone without internet would try all the time.
    if (t - _tried < (seen || time < _tried ? 20 : 2)) return;
    _tried = t;
    _busy = true;
    // A little more than is seen, so that not every small step of the map asks again.
    final more = zoom < 13 ? .12 : .3, high = (up - down) * more, wide = (right - left) * more;
    final area = (south: down - high, west: left - wide, north: up + high, east: right + wide);
    final path = trafficPath(area.south, area.west, area.north, area.east, t - 150, t + _ahead);
    final found = await online.read(path, readTraffic);
    _busy = false;
    if (found == null) return;
    cells = missing;
    time = t;
    _area = area;
    runs = [
      for (final r in found)
        if (_number(r) case final run) (run: run, online: r, motion: r.motion(run)),
    ];
    _arrange();
  }

  Run _number(OnlineRun r) => _numbers['${r.trip} ${r.part}'] ??= _firstRun - _numbers.length;

  // Stops ---------------------------------------------------------------------------------

  static const _zoom = 12, _month = 30 * 86400;

  File _file((int, int) at) => File('${dir.path}/$_zoom-${at.$1}-${at.$2}.json');

  Future<void> _stops(double west, double north, double east, double south, Set<Cell> missing) async {
    const n = 1 << _zoom;
    final wanted = [
      for (var y = (north * n).floor(); y <= (south * n).floor(); y++)
        for (var x = (west * n).floor(); x <= (east * n).floor(); x++)
          if (missing.contains((x >> 2, y >> 2))) (x, y),
    ];
    var fresh = false;
    await Future.wait([
      for (final at in wanted)
        () async {
          if (_tiles[at] == null) {
            if (_read(at) case final had?) {
              _tiles[at] = had;
              fresh = true;
            }
          }
          final old = _tiles[at] == null || _ageOf(at) > _month;
          if (!old || !online.allowed || now() - (_asked[at] ?? 0) < 60) return;
          _asked[at] = now();
          final (up, left) = Streets.unproject(at.$1 / n, at.$2 / n);
          final (down, right) = Streets.unproject((at.$1 + 1) / n, (at.$2 + 1) / n);
          final found = await online.read(stopsPath(down, left, up, right), readStops);
          if (found == null) return;
          _tiles[at] = [for (final p in found) FarPlace.of(p)];
          _write(at, _tiles[at]!);
          fresh = true;
        }(),
    ]);
    if (!fresh) return;
    if (cells.isEmpty) cells = missing;
    _arrange();
  }

  int _ageOf((int, int) at) {
    final f = _file(at);
    return f.existsSync() ? now() - f.lastModifiedSync().millisecondsSinceEpoch ~/ 1000 : 0;
  }

  List<FarPlace>? _read((int, int) at) {
    final f = _file(at);
    if (!f.existsSync()) return null;
    try {
      return [for (final p in jsonDecode(f.readAsStringSync()) as List<dynamic>) FarPlace.fromJson(p as List<dynamic>)];
    } on Object {
      f.deleteSync();
      return null;
    }
  }

  void _write((int, int) at, List<FarPlace> places) {
    dir.createSync(recursive: true);
    _file(at).writeAsStringSync(jsonEncode([for (final p in places) p.toJson()]));
  }

  /// Bytes on the phone.
  int get size => dir.existsSync() ? dir.listSync().whereType<File>().fold(0, (a, f) => a + f.lengthSync()) : 0;

  void clear() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  }

  // Departures ----------------------------------------------------------------------------

  /// Puts the stops and what leaves there together.
  void _arrange() {
    final places = [
      for (final MapEntry(key: (x, y), value: some) in _tiles.entries)
        if (cells.contains((x >> 2, y >> 2))) ...some,
    ];
    // The places near a point, by squares of about 300 metres.
    (int, int) square(double lat, double lon) => ((lat * 360).floor(), (lon * 240).floor());
    final near = <(int, int), List<FarPlace>>{};
    void put(FarPlace p) => (near[square(p.ref.lat, p.ref.lon)] ??= []).add(p);
    places.forEach(put);
    FarPlace placeOf(OnlineStop s) {
      final (y, x) = square(s.lat, s.lon);
      FarPlace? best;
      var least = 250.0;
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          for (final p in near[(y + dy, x + dx)] ?? const <FarPlace>[]) {
            // The same name counts more than a few metres.
            final way = distance(s.lat, s.lon, p.ref.lat, p.ref.lon) * (p.ref.name == s.name ? .2 : 1);
            if (way < least) (best, least) = (p, way);
          }
        }
      }
      if (best != null) return best;
      final own = FarPlace(PlaceRef(s.name, s.lat, s.lon), 1500);
      places.add(own);
      put(own);
      return own;
    }

    final rows = <PlaceRef, List<BoardRow>>{}, ways = <PlaceRef, Map<(String, String), Compass>>{};
    for (final (:run, :online, motion: _) in runs) {
      final last = online.stops.length - 1, goal = online.stops[last];
      for (var i = 0; i < last; i++) {
        final s = online.stops[i];
        final (x, y) = Streets.project(s.lat, s.lon);
        if (!isAt(x, y)) continue;
        final place = placeOf(s).ref, planned = online.plannedDeparture[i];
        (rows[place] ??= []).add(
          BoardRow(
            Departure(
              run,
              online.line,
              goal.name,
              i,
              i,
              planned,
              online.departure[i] - planned,
              live: online.live,
              cancelled: false,
            ),
            null,
          ),
        );
        (ways[place] ??= {})[(online.line.name, goal.name)] = Compass.towards(
          goal.lat - s.lat,
          (goal.lon - s.lon) * math.cos(s.lat * math.pi / 180),
        );
      }
    }
    for (final some in rows.values) {
      some.sort((a, b) => a.time - b.time);
    }
    learnTown([for (final p in places) p.ref.name]);
    _places = places;
    _rows = {for (final p in places) p.ref: rows[p.ref] ?? const []};
    _directions = {for (final e in ways.entries) e.key: Directions(e.value)};
    version++;
    onNews?.call();
  }
}
