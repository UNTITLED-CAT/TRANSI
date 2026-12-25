import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:transit_core/transit_core.dart';

import 'beyond.dart';
import 'boards.dart';
import 'cells.dart';
import 'chain.dart';
import 'clock.dart';
import 'data.dart';
import 'engine.dart';
import 'book_file.dart';
import 'follower.dart';
import 'news.dart';
import 'online.dart';
import 'packs.dart';
import 'plans.dart';
import 'service.dart';
import 'settings.dart';
import 'squares.dart';
import 'told_file.dart';
import 'updates.dart';
import 'usage.dart';
import 'words.dart';

/// What the screens show and what they can ask for. It knows nothing about how they look.
class AppModel extends ChangeNotifier {
  AppModel(
    this.data,
    this.engine,
    this.store,
    this.online,
    this.service, {
    required this.info,
    required this.packs,
    this.streets,
    this.squares,
    this.cells,
    this.beyond,
    this.base,
    List<CellBytes> joined = const [],
    this.reopen,
    Updates? updates,
  }) : updates = updates ?? Updates.of(store.file.parent),
       index = PlaceIndex(data.table),
       _usage = Usage.ofApp(store.file.parent),
       news = News.of(store.file.parent) {
    for (final c in joined) {
      _joined[c.at] = c;
    }
    cityNames = info.prefixes;
    beyond?.onNews = () {
      if (!_gone) notifyListeners();
    };
    service.onUpdate = _fromService;
    if (store.followed case final f?) _follow(f, f.isFar ? _bookFile.read() : null);
  }

  RegionData data;
  final EngineDoor engine;
  final Store store;
  final Online online;
  final FollowService service;
  PlaceIndex index;

  /// The region that is shown, and the others.
  final RegionInfo info;
  final Packs packs;

  /// Starts anew with the region that the store names. Null in tests.
  final Future<void> Function()? reopen;

  /// The ground of the map, if it is there.
  final Streets? streets;

  /// Fetches more of it where somebody looks.
  final MapSquares? squares;

  /// Has the timetable of the places around.
  final CellStore? cells;

  /// What the internet knows where there is no timetable.
  final Beyond? beyond;

  /// The files of the region, to begin with when places around come to it.
  final ({Uint8List pack, Uint8List shapes})? base;

  Timetable get table => data.table;
  Shapes get shapes => data.shapes;
  Filters get filters => store.filters;

  /// Delays of the whole region, when they were fetched.
  LiveState region = const LiveState.none();
  bool fetchingRegion = false;

  /// True on Wi-Fi and the like, where a few megabytes do not matter.
  bool wifi = false;

  /// Whether the phone has any network at all.
  bool connected = true;

  /// How much may be fetched by itself in the present network.
  LiveMode get liveMode => store.live.mode(wifi: wifi);
  PlaceRef? here;

  Follower? follower;
  late final _bookFile = BookFile.of(store);
  Timer? _regionTimer, _followTimer;
  StreamSubscription<List<ConnectivityResult>>? _network;

  // The region ----------------------------------------------------------------------------

  /// Called when the app comes to the front.
  Future<void> resume() async {
    _network ??= Connectivity().onConnectivityChanged.listen(_onNetwork);
    _onNetwork(await Connectivity().checkConnectivity());
    // What was fetched before the app left the screen has grown old: do not wait for the next turn.
    if (region.age(now()) >= store.live.every(wifi: wifi)) unawaited(refreshRegion());
    // After a long time nobody remembers what was on the screen: a new timetable may take over.
    if (_left != null && now() - _left! > 1800 && follower == null && packs.waiting(info.id) != null) {
      if (reopen case final again?) return again();
    }
    unawaited(locateMe(quietly: true));
    unawaited(_checkData());
    unawaited(_checkNews());
    unawaited(checkUpdate());
    unawaited(replan());
    // The trips that are made often start with everything at hand.
    unawaited(
      reachPlaces([
        for (final t in store.trips) ...[t.from, t.to],
      ]),
    );
    _nextRegion();
    if (follower != null) {
      // The system may have stopped the service, as after an update of the app.
      if (!(status?.finished ?? true) && !await service.running) await service.start(ask: false);
      await service.ask();
      unawaited(_tick());
    }
  }

  /// Called when the app leaves the screen: only the service works on.
  void pause() {
    _left = now();
    _usage.note(wifi: wifi);
    if (camera != null && camera != store.camera) {
      store
        ..camera = camera
        ..save();
    }
    _regionTimer?.cancel();
    _regionTimer = null;
    _followTimer?.cancel();
    _followTimer = null;
  }

  void _onNetwork(List<ConnectivityResult> now) {
    final before = liveMode, first = !_networkKnown;
    _networkKnown = true;
    _usage.note(wifi: wifi);
    wifi = Online.isWifi(now);
    connected = now.any((r) => r != ConnectivityResult.none);
    _applyMode(first ? null : before);
    notifyListeners();
  }

  bool _networkKnown = false;

  void _applyMode(LiveMode? before) {
    final mode = liveMode;
    online.allowed = mode != LiveMode.timetable;
    if (squares case final s?) {
      s.isThrifty = mode != LiveMode.full;
      final allowed = store.live.mapAllowed(wifi: wifi);
      if (allowed && !s.allowed) {
        s
          ..allowed = true
          ..retry();
      }
      s.allowed = allowed;
    }
    if (cells case final c?) {
      final allowed = store.live.mapAllowed(wifi: wifi);
      if (allowed && !c.allowed) c.retry();
      c.allowed = allowed;
    }
    if (mode == before) return;
    if (mode == LiveMode.full) unawaited(refreshRegion());
    if (mode == LiveMode.timetable && region.time != 0) {
      region = const LiveState.none();
      unawaited(engine.ask(_forget));
    }
  }

  int? _left;

  final Usage _usage;

  /// Bytes received this month.
  ({int wifi, int mobile}) get usage {
    _usage.note(wifi: wifi);
    return Usage.total(store.file.parent);
  }

  /// Where the map stands: latitude, longitude and zoom. It is kept when the app is left.
  (double, double, double)? camera;

  /// Where the map stood the last time. Null: it begins in the middle of the region.
  (double, double, double)? get lastCamera => camera ?? store.camera;

  // The data of the regions ---------------------------------------------------------------

  /// The regions at the source, once they were asked for.
  List<RegionInfo>? catalog;

  /// What is being downloaded, and how much of it is there.
  (String id, double share)? downloading;

  /// The last day of the timetable is close, or over.
  bool get isEnding => table.validity.$2 - now() < 3 * 86400;

  /// Once a day the source is asked for a newer timetable of this region. On mobile data that is
  /// done only when the present one ends, and never in the mode without the internet.
  Future<void> _checkData() async {
    final hurry = isEnding && liveMode != LiveMode.timetable;
    if (!wifi && !hurry || now() - store.dataChecked < (hurry ? 6 : 24) * 3600) return;
    final found = await askCatalog();
    if (found == null) return;
    store
      ..dataChecked = now()
      ..save();
    final next = found.where((r) => r.id == info.id).firstOrNull;
    if (next == null || !next.isNewerThan(packs.waiting(info.id) ?? info)) return;
    final size = (await packs.missing(next)).fold(0, (a, f) => a + f.size);
    if (wifi || size < 2 << 20) await install(next);
  }

  /// Newer versions of the app.
  final Updates updates;

  /// The version that the first screen tells of.
  Release? get newVersion => updates.next?.version == store.updateLater ? null : updates.next;

  /// At every start and return, a few hundred bytes, but not twice within ten minutes. [asked]: the
  /// traveller wants to know now. False without an answer.
  Future<bool> checkUpdate({bool asked = false}) async {
    if (!asked && (liveMode == LiveMode.timetable || now() - store.updateChecked < 600)) return true;
    if (!await updates.check() || _gone) return false;
    store.updateChecked = now();
    _keep();
    return true;
  }

  Future<void> installUpdate() => updates.install(
    onChange: () {
      if (!_gone) notifyListeners();
    },
  );

  void putOffUpdate() {
    store.updateLater = updates.next?.version;
    _keep();
  }

  /// Works and closures.
  final News news;
  int _newsAsked = 0;

  /// Once an hour, 15 KB.
  Future<void> _checkNews() async {
    if (liveMode == LiveMode.timetable || now() - _newsAsked < 3600) return;
    _newsAsked = now();
    final body = await packs.fetch(News.name);
    if (body != null && news.take(body) && !_gone) notifyListeners();
  }

  /// What is written about a station for today and the week to come.
  List<WorkNotice> newsAt(PlaceRef place) {
    final today = dayOf(now());
    return news.at(table, place.stops(index), today, today + 7);
  }

  /// What is written about the rides of a journey on their days.
  List<WorkNotice> newsOn(Iterable<Ride> rides) => {
    for (final r in rides)
      // Trips that came from the internet have no place in the timetable.
      if (r.run >= 0) ...news.on(table, table.patternOf(r.run), r.board, r.alight, dayOf(r.from.departure)),
  }.toList();

  Future<List<RegionInfo>?> askCatalog() async {
    final found = await packs.catalog();
    if (found != null) {
      catalog = found;
      notifyListeners();
    }
    return found;
  }

  /// Downloads a region. The one that is shown is only put ready.
  Future<bool> install(RegionInfo r) async {
    if (downloading != null) return false;
    void tell(double share) {
      // With every piece that arrives would be hundreds of times a second.
      if (downloading case (_, final last) when (last * 100).floor() == (share * 100).floor()) return;
      downloading = (r.id, share);
      notifyListeners();
    }

    tell(0);
    final done = await packs.install(r, later: r.id == info.id, progress: tell);
    downloading = null;
    notifyListeners();
    return done;
  }

  /// Shows another region, or this one with its new data.
  Future<void> openRegion(String id) async {
    if (id != info.id) store.camera = null;
    store
      ..region = id
      ..save();
    await reopen?.call();
  }

  static bool _forget(Engine e) {
    e.live = const LiveState.none();
    return true;
  }

  /// One look after the other, as far apart as the settings say.
  void _nextRegion() {
    _regionTimer?.cancel();
    _regionTimer = Timer(Duration(seconds: store.live.every(wifi: wifi)), () {
      unawaited(refreshRegion());
      unawaited(_checkNews());
      _nextRegion();
    });
  }

  /// [asked]: the traveller pressed the button, so the size is no matter.
  Future<void> refreshRegion({bool asked = false}) async {
    if (fetchingRegion || liveMode == LiveMode.timetable || !asked && liveMode != LiveMode.full) return;
    fetchingRegion = true;
    notifyListeners();
    final (state, size) = await engine.ask(_fetchRegion);
    // The engine counts for itself: its isolate has its own memory.
    if (engine is IsolateEngine) Online.received += size;
    _usage.note(wifi: wifi);
    // The mode may have changed meanwhile.
    if (state != null && liveMode != LiveMode.timetable) region = state;
    fetchingRegion = false;
    notifyListeners();
  }

  static Future<(LiveState?, int)> _fetchRegion(Engine e) async {
    final before = Online.received, state = await e.refreshRegion();
    if (state != null) e.live = state;
    return (state, Online.received - before);
  }

  // Searches ------------------------------------------------------------------------------

  Future<List<Journey>> search(Query q) => engine.ask(_search(q));
  static List<Journey> Function(Engine) _search(Query q) =>
      (e) => e.search(q);

  Future<ChainPlan> chain(Draft d) => engine.ask(_chain(d, now(), store.filters));
  static ChainPlan Function(Engine) _chain(Draft d, int now, Filters f) =>
      (e) => e.chain(d, now, f);

  Future<List<Journey>> choices(Draft d, int link, int from, int until) =>
      engine.ask(_choices(d, link, from, until, now(), store.filters));
  static List<Journey> Function(Engine) _choices(Draft d, int link, int from, int until, int now, Filters f) =>
      (e) => e.choices(d, link, from, until, now, f);

  Future<List<Place>> places(String text) => engine.ask(_places(text, here?.lat ?? info.lat, here?.lon ?? info.lon));
  static List<Place> Function(Engine) _places(String text, double lat, double lon) =>
      (e) => e.places(text, lat, lon);

  /// The next departures of every saved trip that can still be reached from here.
  Future<List<List<Journey>>> nextOfSaved() {
    final t = now();
    return engine.ask(_next(store.trips, [for (final s in store.trips) t + (walkTo(s.from) ?? 0)], store.filters));
  }

  static List<List<Journey>> Function(Engine) _next(List<SavedTrip> trips, List<int> from, Filters f) =>
      (e) => e.next(trips, from, f);

  /// Seconds on foot to a place, when it is known where the traveller is and that is near.
  int? walkTo(PlaceRef place) {
    final h = here;
    if (h == null) return null;
    return h.walkTo(place) <= nearby ? onFoot(h, place) : null;
  }

  /// Seconds from one place to the other for this traveller.
  int onFoot(PlaceRef from, PlaceRef to) => (from.walkTo(to) * filters.pace).round();

  /// Farther than this nobody goes on foot to a stop, in seconds at the usual pace.
  static const nearby = 25 * 60;

  /// The saved trips, those that start near the traveller first: they are the likely ones now.
  List<SavedTrip> get tripsFromHere {
    final h = here, trips = [...store.trips];
    // Those that the region does not have come last: nothing is known of them beforehand.
    final order = {for (final t in trips) t: (h?.walkTo(t.from) ?? 0) + (covers(t.from, t.to) ? 0 : 1 << 30)};
    // Trips from the same stop keep the order in which they were saved.
    final at = {for (final (i, t) in trips.indexed) t: i};
    return trips..sort((a, b) => order[a] != order[b] ? order[a]! - order[b]! : at[a]! - at[b]!);
  }

  /// The runs that are under way in a part of the map, see [runsNear].
  Future<List<Run>> vehicles(double south, double west, double north, double east) =>
      engine.ask(_vehicles(now(), south, west, north, east));
  static List<Run> Function(Engine) _vehicles(int now, double s, double w, double n, double e) =>
      (x) => x.vehicles(now, s, w, n, e);

  Future<List<Departure>> board(PlaceRef place) => engine.ask(_board(place, now()));
  static List<Departure> Function(Engine) _board(PlaceRef place, int now) =>
      (e) => e.board(place, now);

  /// The next departures of several places at once, for the map. Where the delays of the
  /// region are not at hand, the first [ask] places are asked for online, once a minute each.
  /// [rows] departures of each, within so many minutes: without them as the express mode is set.
  Future<List<List<BoardRow>>> mapBoards(List<PlaceRef> places, {int ask = 0, int? rows, int? within}) async {
    // A few more than are shown: with delays from online the order changes.
    final t = now(), look = store.express, far = [for (final p in places) beyond?.rows(p)];
    // What only the internet knows has its departures already.
    final all = places, rowsOf = <PlaceRef, List<BoardRow>>{};
    places = [
      for (final (i, p) in all.indexed)
        if (far[i] == null) p,
    ];
    final own = places.isEmpty
        ? const <List<Departure>>[]
        : await engine.ask(_boards(places, t, (rows ?? look.rows) + 5));
    if (!region.isFresh(t) && liveMode != LiveMode.timetable) {
      await Future.wait([
        for (final p in places.take(ask))
          if (t - (_calls[p]?.$1 ?? 0) >= 60)
            () async {
              // Also a failed try counts, or a phone without internet would try all the time.
              _calls[p] = (t, _calls[p]?.$2 ?? const []);
              final calls = await onlineBoard(p, count: 15);
              if (calls != null) _calls[p] = (t, calls);
            }(),
      ]);
    }
    _calls.removeWhere((_, c) => t - c.$1 > 300);
    for (final (i, p) in places.indexed) {
      rowsOf[p] = boardRows(table, own[i], _calls[p]?.$2 ?? const []);
    }
    return [
      for (final (i, p) in all.indexed)
        (far[i] ?? rowsOf[p]!)
            .where((r) => r.time >= t - 20 && r.time < t + (within ?? look.within) * 60)
            .take(rows ?? look.rows)
            .toList(),
    ];
  }

  /// The stops in a part of the map, and about how many departures each has.
  Iterable<(PlaceRef, int)> stopsIn(double south, double west, double north, double east) sync* {
    bool seen(double lat, double lon) => lat < north && lat > south && lon < east && lon > west;
    for (final p in index.places) {
      if (seen(p.lat, p.lon) && !isBeyond(p.lat, p.lon)) yield (PlaceRef.of(p), p.calls);
    }
    for (final p in beyond?.places ?? const <FarPlace>[]) {
      if (seen(p.ref.lat, p.ref.lon) && isBeyond(p.ref.lat, p.ref.lon)) yield (p.ref, p.calls);
    }
  }

  /// From which zoom on the internet is asked for vehicles.
  double get beyondFrom => liveMode == LiveMode.full ? Beyond.trafficFrom : Beyond.trafficSaving;

  /// Whether the internet stands in for a timetable here.
  bool isBeyond(double lat, double lon) {
    final b = beyond;
    if (b == null || b.cells.isEmpty) return false;
    final (x, y) = Streets.project(lat, lon);
    return isBeyondAt(x, y);
  }

  /// The same for shares of the world.
  bool isBeyondAt(double x, double y) {
    if (!(beyond?.isAt(x, y) ?? false)) return false;
    final (lat, lon) = Streets.unproject(x, y);
    return !isInGermany(lat, lon) || !info.hasAll(lat, lon) && !_joined.containsKey(cellAt(lat, lon));
  }

  /// Where the lines go from a stop on the map.
  Directions directions(PlaceRef place) => beyond?.directions(place) ?? _own(place);
  Directions _own(PlaceRef place) => _directions[place] ??= Directions.of(table, place.stops(index));
  final _directions = <PlaceRef, Directions>{};

  final _calls = <PlaceRef, (int, List<OnlineCall>)>{};

  static List<List<Departure>> Function(Engine) _boards(List<PlaceRef> places, int from, int limit) =>
      (e) => [for (final p in places) e.board(p, from, limit: limit)];

  /// The stop beside the traveller, when it is one of [places].
  PlaceRef? nearest(List<PlaceRef> places) {
    PlaceRef? best;
    for (final p in places) {
      final walk = walkTo(p);
      if (walk != null && walk <= 15 * 60 && (best == null || walk < walkTo(best)!)) best = p;
    }
    return best;
  }

  /// Departures with platforms and delays from the internet, or null without a connection.
  Future<List<OnlineCall>?> onlineBoard(PlaceRef place, {int count = 40}) async {
    final own = place.stops(index).toSet(), near = place.endpoint(index).stops.keys;
    var reach = 0.0, trams = false;
    for (final s in own) {
      reach = math.max(reach, distance(place.lat, place.lon, table.lat[s], table.lon[s]));
      trams |= table.calls[s].any((c) => !table.patterns[c.$1].line.mode.isRail);
    }
    final radius = (reach + 60).clamp(150, 400).round();
    final answer = await online.get(
      departuresPath(place.lat, place.lon, now() - 60, count: count, radius: radius, trainsOnly: !trams),
    );
    if (answer == null) return null;
    final seen = <String>{};
    return [
      for (final c in readDepartures(answer))
        // Neighbouring stops lie inside the circle too, and two sources list some trains twice.
        if (own.contains(_closest(near, c.lat, c.lon)) &&
            seen.add('${c.name.split(' (').first} ${c.plannedDeparture} ${c.track}'))
          c,
    ];
  }

  int? _closest(Iterable<int> stops, double lat, double lon) {
    int? best;
    var least = 200.0;
    for (final s in stops) {
      final d = distance(table.lat[s], table.lon[s], lat, lon);
      if (d < least) (best, least) = (s, d);
    }
    return best;
  }

  /// What is known of a stop that is closed for works, or null for any other.
  ClosedStop? closed(PlaceRef place) => streets?.closed
      .where((s) => s.name == place.name && distance(s.lat, s.lon, place.lat, place.lon) < 300)
      .firstOrNull;

  // The places around ---------------------------------------------------------------------

  /// The cells that were put behind the region, in this order.
  final _joined = <Cell, CellBytes>{};
  Future<void> _reaching = Future.value();
  bool _gone = false;

  /// With more trips than this the places that were seen before have to go: the phone needs memory
  /// for other things too. Karlsruhe has 26 000, with Stuttgart 80 000.
  static int mostTrips = 200000;

  /// Whether nothing is open but the map, so that the app may start anew under it.
  bool Function()? isIdle;

  /// Makes room for more. Trips and stops are known by their numbers, so nothing can be taken out of
  /// the middle: the app begins again at this place of the map, with the region and what is near.
  Future<void> _renew() async {
    if (_joined.isEmpty || follower != null || reopen == null || !(isIdle?.call() ?? false)) return;
    _gone = true;
    store
      ..camera = camera ?? store.camera
      ..save();
    await reopen!();
  }

  /// Fetches the timetable of these cells, if there is one, and puts it behind the region. Trips and
  /// stops that the screens hold stay valid.
  Future<void> reach(Iterable<Cell> wanted) async {
    if (cells == null || base == null || wanted.every(_joined.containsKey)) return;
    await (_reaching = _reaching.then((_) => _reach({...wanted})));
  }

  Future<void> _reach(Set<Cell> wanted) async {
    if (_gone) return;
    wanted.removeWhere(_joined.containsKey);
    final found = (await Future.wait(wanted.map(cells!.load))).nonNulls.toList();
    if (found.isEmpty || _gone) return;
    // Now they are on the phone, and at hand after a new start.
    if (table.tripIds.length > mostTrips) return _renew();
    try {
      // The screen first: whatever the engine finds then is known here.
      final (whole, places) = await _build(base!.pack, base!.shapes, [..._joined.values, ...found]);
      if (_gone) return;
      data = whole;
      index = places;
      await engine.ask(_join(found));
    } on Object {
      for (final c in found) {
        cells!.drop(c.at);
      }
      return;
    }
    for (final c in found) {
      _joined[c.at] = c;
    }
    _stops.clear();
    _named.clear();
    _directions.clear();
    if (store.followed case final f? when !f.isFar && follower?.journey == null) _follow(f);
    if (!_gone) notifyListeners();
  }

  static Future<(RegionData, PlaceIndex)> _build(Uint8List pack, Uint8List shapes, List<CellBytes> cells) =>
      Isolate.run(() {
        final data = RegionData.parse(pack, shapes).join(cells);
        data.table.prepare();
        return (data, PlaceIndex(data.table));
      });

  static bool Function(Engine) _join(List<CellBytes> cells) => (e) {
    e.join(cells);
    return true;
  };

  Timer? _soon;

  /// The map shows this part of the world: its timetable is fetched when the map rests there.
  void show(double zoom, double west, double north, double east, double south) {
    final before = _view;
    _view = (zoom, west, north, east, south);
    if (before == _view) return;
    _soon?.cancel();
    if (cells == null && beyond == null || zoom < 11.5) return;
    _soon = Timer(const Duration(milliseconds: 700), () => unawaited(lookAround()));
  }

  (double, double, double, double, double)? _view;

  /// Fetches the timetable of what the map shows. Where there is none, the internet has to do.
  Future<void> lookAround() async {
    final view = _view;
    if (view == null) return;
    final (zoom, west, north, east, south) = view;
    final seen = _unknown(west, north, east, south);
    if (seen.isNotEmpty) await reach(seen);
    final b = beyond;
    if (b == null || _gone || _view != view) return;
    final missing = <Cell>{};
    for (final c in _unknown(west, north, east, south)) {
      if (!(await cells?.has(c) ?? false)) missing.add(c);
    }
    // Across the border the timetable has only a few trains.
    missing.addAll([
      for (final (x, y) in cellsIn(west, north, east, south))
        if (_corners(x, y, west, north, east, south).any((p) => !isInGermany(p.$1, p.$2))) (x, y),
    ]);
    if (_gone) return;
    await b.look(
      zoom,
      west,
      north,
      east,
      south,
      missing,
      traffic: store.mapBoards || store.showsVehicles,
      every: liveMode == LiveMode.full ? math.max(60, store.live.every(wifi: wifi)) : null,
    );
  }

  /// The corners of what is seen of a cell, as latitude and longitude.
  static List<(double, double)> _corners(int x, int y, double west, double north, double east, double south) => [
    for (final v in [math.max(north, y / 1024), math.min(south, (y + 1) / 1024)])
      for (final u in [math.max(west, x / 1024), math.min(east, (x + 1) / 1024)]) Streets.unproject(u, v),
  ];

  /// The cells in a part of the map that neither the region nor a cell on the phone covers.
  List<Cell> _unknown(double west, double north, double east, double south) => [
    for (final (x, y) in cellsIn(west, north, east, south))
      if (!_joined.containsKey((x, y)) &&
          !_corners(x, y, west, north, east, south).every((p) => info.hasAll(p.$1, p.$2)))
        (x, y),
  ];

  static Iterable<Cell> _cellsOf(RegionInfo info, Iterable<(double, double)> points) => {
    for (final (lat, lon) in points)
      if (!info.hasAll(lat, lon)) cellAt(lat, lon),
  };

  /// Fetches what these places need, and what lies between two of them that are not far apart.
  Future<void> reachPlaces(Iterable<PlaceRef> places) =>
      reach(_cellsOf(info, [for (final p in places) (p.lat, p.lon)]));

  Future<void> reachWay(PlaceRef from, PlaceRef to) => distance(from.lat, from.lon, to.lat, to.lon) < 70000
      ? reach(_cellsOf(info, between(from.lat, from.lon, to.lat, to.lon)))
      : reachPlaces([from, to]);

  /// The cells that have the trips of a journey.
  static Iterable<Cell> cellsOf(RegionInfo info, Journey j) =>
      _cellsOf(info, [for (final r in j.rides) (r.from.lat, r.from.lon)]);

  /// Whether the phone has everything that stops here.
  bool _hasAll(double lat, double lon) =>
      (info.contains(lat, lon) || _joined.containsKey(cellAt(lat, lon))) && isInGermany(lat, lon);

  // Beyond the region ---------------------------------------------------------------------

  /// Whether the phone has this place with everything that leaves there.
  bool knows(PlaceRef place) => _hasAll(place.lat, place.lon) && _has(place);

  /// Whether some trips of the timetable on the phone stop there.
  bool _has(PlaceRef place) => _stops[place] ??= place.stops(index).isNotEmpty;
  final _stops = <PlaceRef, bool>{};

  /// Whether the phone can find ways between these places. To where the traveller stands, and to a
  /// place of their own, there may be a longer walk. Unless [knows] is true for both, it does not find all of them.
  bool covers(PlaceRef from, PlaceRef to) =>
      [from, to].every((p) => _has(p) || (p.isPoint || p == here) && p.endpoint(index).stops.isNotEmpty);

  /// Whether nothing better can be found online than on the phone.
  bool isInside(PlaceRef from, PlaceRef to) =>
      covers(from, to) && between(from.lat, from.lon, to.lat, to.lon).every((p) => _hasAll(p.$1, p.$2));

  /// Stops all over the country, or null without an answer.
  Future<List<PlaceRef>?> farPlaces(String text) async {
    // Who looks at another town means a stop there.
    final near = switch (camera) {
      (final lat, final lon, _) when isBeyond(lat, lon) => PlaceRef('', lat, lon),
      _ => here ?? PlaceRef(info.name, info.lat, info.lon),
    };
    final answer = await online.get(placesPath(text, near.lat, near.lon));
    if (answer == null) return null;
    return [
      for (final p in readPlaces(answer['list'] as List<dynamic>? ?? const []))
        if (PlaceRef(p.full, p.lat, p.lon) case final place when !knows(place)) place,
    ];
  }

  /// Ways between places that the region does not have, or null without an answer.
  Future<List<OnlineJourney>?> farWays(Query q) async {
    final path = planPath(
      q.from.lat,
      q.from.lon,
      q.to.lat,
      q.to.lon,
      q.time,
      arrive: q.arrive,
      options: q.filters.options,
    );
    final answer = await online.get(path);
    return answer == null ? null : readPlan(answer, q.from.name, q.to.name);
  }

  /// A trip that no timetable on the phone has, with all its stops, or null without an answer.
  Future<OnlineWhole?> farTrip(String id) async {
    final answer = await online.get(tripPath(id));
    return answer == null ? null : readWhole(answer, id);
  }

  /// Departures at a place that the region does not have, or null without an answer.
  Future<List<OnlineCall>?> farBoard(PlaceRef place) async {
    final answer = await online.get(departuresPath(place.lat, place.lon, now() - 60, count: 40, radius: 200));
    return answer == null ? null : readDepartures(answer);
  }

  // What is remembered --------------------------------------------------------------------

  void setFilters(Filters f) {
    store.filters = f;
    _keep();
  }

  void setLive(LiveSettings live) {
    final before = liveMode;
    store.live = live;
    _applyMode(before);
    if (_regionTimer != null) _nextRegion();
    _keep();
    // The service reads the store by itself.
    if (follower != null) unawaited(service.reload());
  }

  void setVehicles(VehicleLook look) {
    store.vehicles = look;
    _keep();
  }

  void setNotices(NoticeSettings notices) {
    store.notices = notices;
    _keep();
    if (follower != null) unawaited(service.reload());
  }

  /// The traveller has read the welcome.
  void begin() {
    store.isNew = false;
    _keep();
  }

  void setMapBoards(bool on) {
    store.mapBoards = on;
    _keep();
  }

  void setTripBar(TripBarMode mode) {
    store.tripBar = mode;
    _keep();
  }

  void setExpress(ExpressLook look) {
    store.express = look;
    _keep();
  }

  void showLayer(MapLayer layer, {required bool on}) {
    on ? store.hidden.remove(layer) : store.hidden.add(layer);
    _keep();
  }

  /// Shows these kinds of transport on the map, or takes them off it. As in the filters, asking for
  /// long-distance trains takes the Deutschlandticket away.
  void showModes(Iterable<Mode> modes, {required bool on}) {
    on ? store.hiddenModes.removeAll(modes) : store.hiddenModes.addAll(modes);
    if (on && modes.contains(Mode.longDistance)) store.ticketOnly = false;
    _keep();
  }

  void showTicketOnly(bool on) {
    store.ticketOnly = on;
    _keep();
  }

  /// A saved place under the name that it has in this region.
  PlaceRef named(PlaceRef p) => _named[p] ??= p.now(index);
  final _named = <PlaceRef, PlaceRef>{};

  bool isStarred(PlaceRef p) => _star(p) != null;

  PlaceRef? _star(PlaceRef p) => store.stations.where((x) => x == p || named(x) == named(p)).firstOrNull;

  /// What the traveller calls a place, or else its short name.
  String titleOf(PlaceRef p) => labelOf(p) ?? shortName(p.name);

  String? labelOf(PlaceRef p) => (_star(p) ?? _ownName(p))?.label;

  /// A stop without a star that the traveller has named.
  PlaceRef? _ownName(PlaceRef p) => store.names.where((x) => x == p || named(x) == named(p)).firstOrNull;

  /// The stops and places that the traveller has names for.
  Iterable<PlaceRef> get namedPlaces => [...store.stations.where((p) => p.label != null || p.isPoint), ...store.names];

  /// Gives a place another name, with a star or without. An empty one takes it away again.
  void callPlace(PlaceRef p, String label) {
    final old = _star(p);
    if (old == null) {
      if (p.isPoint) return;
      store.names = [
        for (final x in store.names)
          if (named(x) != named(p)) x,
        if (label.isNotEmpty) p.called(label),
      ];
      return _keep();
    }
    if (old.isPoint && label.isEmpty) return;
    final next = old.called(label);
    store
      ..stations = [for (final x in store.stations) identical(x, old) ? next : x]
      // A point has no other name, so it changes wherever it is kept.
      ..recent = [for (final x in store.recent) old.isPoint && x == old ? next : x]
      ..trips = [
        for (final t in store.trips)
          old.isPoint ? SavedTrip(t.from == old ? next : t.from, t.to == old ? next : t.to) : t,
      ];
    _keep();
  }

  /// The name of a stop stays with it, whether it has a star or not.
  void toggleStar(PlaceRef p) {
    final star = _star(p), name = labelOf(p);
    store
      ..stations = star != null
          ? [
              for (final x in store.stations)
                if (named(x) != named(p)) x,
            ]
          : [...store.stations, name == null ? p : p.called(name)]
      ..names = [
        for (final x in store.names)
          if (named(x) != named(p)) x,
        if (star != null && !star.isPoint && name != null) star,
      ];
    _keep();
  }

  SavedTrip _namedTrip(SavedTrip t) => SavedTrip(named(t.from), named(t.to));

  bool isSaved(SavedTrip t) => store.trips.any((x) => _namedTrip(x) == _namedTrip(t));

  void toggleSaved(SavedTrip t) {
    store.trips = isSaved(t)
        ? [
            for (final x in store.trips)
              if (_namedTrip(x) != _namedTrip(t)) x,
          ]
        : [...store.trips, t];
    _keep();
  }

  bool isKept(SavedChain c) => store.chains.contains(c);

  void toggleChain(SavedChain c) {
    store.chains = isKept(c)
        ? [
            for (final x in store.chains)
              if (x != c) x,
          ]
        : [...store.chains, c];
    _keep();
  }

  void visited(PlaceRef p) {
    store.recent = [p, ...store.recent.where((x) => x != p)].take(8).toList();
    _keep();
  }

  void _keep() {
    store.save();
    notifyListeners();
  }

  // Following -----------------------------------------------------------------------------

  TrackStatus? get status => follower?.check(now(), region: region);

  /// Follows [journey]. Its trips lie in [book] when the timetable of the phone does not have them.
  Future<void> follow(Journey journey, PlaceRef from, PlaceRef to, {TripBook? book}) async {
    final f = Followed(journey, from, to, store.filters, isFar: book != null);
    if (book != null) _bookFile.write(book, anew: true);
    _follow(f, book);
    store.followed = f;
    // What was planned and is followed already does not wait any longer.
    bool same(Followed x) => x.journey.departure == journey.departure;
    for (final x in store.later.where(same)) {
      _bookFile.later(x).drop();
    }
    store.later = [...store.later.where((x) => !same(x))];
    ahead = [...ahead.where((d) => d.later == null || !same(d.later!))];
    _keep();
    await service.start();
    await _tick();
  }

  /// Without its [book] a journey in other places cannot be followed.
  void _follow(Followed f, [TripBook? book]) => follower = !f.isFar
      ? Follower(table, index, online, f)
      : book == null
      ? null
      : Follower.far(book, online, f);

  /// Goes on with another way.
  Future<void> switchTo(Journey way) async {
    final old = follower!;
    final f = old.followed.change(way);
    _follow(f, old.book);
    follower!.takeOver(old);
    store.followed = f;
    _keep();
    await service.reload();
    await _tick();
  }

  /// The traveller says where they are: on ride [aboard], or that ride [missed] left without them.
  Future<void> say({int? aboard, int? missed}) async {
    final f = follower!.followed.say(aboard: aboard, missed: missed);
    follower!.followed = f;
    store.followed = f;
    _keep();
    await service.reload();
  }

  Future<void> stopFollowing() async {
    _followTimer?.cancel();
    _followTimer = null;
    follower = null;
    store.followed = null;
    _bookFile.drop();
    ToldFile.of(store).drop();
    _keep();
    await service.stop();
    await replan();
  }

  /// Tells everything about the journey, not only what goes wrong.
  Future<void> followAloud() async {
    follower!.followed = store.followed = follower!.followed.aloud();
    _keep();
    await service.reload();
  }

  // What lies ahead -----------------------------------------------------------------------

  /// The trips of every week and the journeys for later, each with its next day.
  List<Due> ahead = const [];
  Object? _planning;

  /// Works out anew what lies ahead, and when the phone has to wake up for it.
  Future<void> replan() async {
    final mine = _planning = Object();
    if (store.plans.isEmpty && store.later.isEmpty && ahead.isEmpty) return;
    final found = await whatIsDue(store.plans, store.later, filters, now(), _lookFor);
    if (_gone || !identical(mine, _planning)) return;
    ahead = found;
    notifyListeners();
    // The service sets its alarms itself.
    if (await service.running) return service.reload();
    final next = found.firstOrNull;
    await service.schedule(next == null ? null : math.max(next.watch, now() + 5));
  }

  Future<Found?> _lookFor(Query q) async {
    await reachWay(q.from, q.to);
    return isInside(q.from, q.to) ? Found(await search(q)) : lookOnline(online, q);
  }

  /// Puts a trip of every week into its place, or a new one behind the others.
  Future<void> setPlan(Plan p) async {
    final at = store.plans.indexWhere((x) => x.id == p.id);
    store.plans = at < 0 ? [...store.plans, p] : ([...store.plans]..[at] = p);
    _keep();
    if (p.isOn) await service.allowNotices();
    await replan();
  }

  Future<void> removePlan(Plan p) async {
    store.plans = [
      for (final x in store.plans)
        if (x.id != p.id) x,
    ];
    _keep();
    await replan();
  }

  /// Whether a journey can be followed before or after the one under way.
  bool fitsLater(Journey j) {
    final own = follower?.journey;
    return own != null && (j.departure >= own.arrival || j.arrival <= own.departure);
  }

  /// Follows a journey when its time comes.
  Future<void> followLater(Journey journey, PlaceRef from, PlaceRef to, {TripBook? book}) async {
    final f = Followed(journey, from, to, filters, isFar: book != null);
    if (book != null) _bookFile.later(f).write(book, anew: true);
    store.later = [
      for (final x in store.later)
        if (x.journey.departure != journey.departure) x,
      f,
    ];
    _keep();
    await replan();
  }

  /// The trips of a journey for later that the timetable of the phone does not have.
  TripBook? bookOf(Followed f) => f.isFar ? _bookFile.later(f).read() : null;

  Future<void> dropLater(Followed f) async {
    _bookFile.later(f).drop();
    store.later = [
      for (final x in store.later)
        if (x.journey.departure != f.journey.departure) x,
    ];
    _keep();
    await replan();
  }

  void _fromService(Map<dynamic, dynamic> m) {
    if (m['shared'] case final String shared) {
      // The service has begun another journey, or ended one, or has taken another way.
      final before = store.followed;
      store.share(shared);
      final f = store.followed, old = follower;
      if (f == null) {
        follower = null;
      } else if (old == null || jsonEncode(before?.toJson()) != jsonEncode(f.toJson())) {
        _follow(f, f.isFar ? _bookFile.read() : null);
        if (old != null) follower?.takeOver(old);
        unawaited(_tick());
      }
      unawaited(replan());
    } else {
      final f = follower;
      // The service has found more ways on.
      if (f?.book case final had? when m['book'] is int && m['book'] != had.version) {
        if (_bookFile.read() case final book?) {
          _follow(f!.followed, book);
          follower!.takeOver(f);
        }
      }
      follower?.unpack(m);
    }
    notifyListeners();
  }

  /// Fetches by itself only while no service does it.
  Future<void> _tick() async {
    _followTimer?.cancel();
    final f = follower;
    if (f == null) return;
    if (!await service.running) {
      await f.refresh(now());
      if (follower == f && f.book != null) _bookFile.write(f.book!);
    }
    if (follower != f) return;
    final s = status;
    notifyListeners();
    if (s == null || s.finished) return;
    _followTimer = Timer(Duration(seconds: f.pause(s, now())), _tick);
  }

  /// Live state of a journey that is only looked at. Costs a few kilobytes per ride.
  Future<Follower> look(Journey journey, PlaceRef from, PlaceRef to, {TripBook? book}) async {
    final f = looked(journey, from, to, book: book);
    await f.refresh(now(), ahead: false);
    return f;
  }

  /// The same without asking anybody.
  Follower looked(Journey journey, PlaceRef from, PlaceRef to, {TripBook? book}) {
    final f = Followed(journey, from, to, store.filters, isFar: book != null);
    return book == null ? Follower(table, index, online, f) : Follower.far(book, online, f);
  }

  // Place ---------------------------------------------------------------------------------

  /// Asks for the permission when needed. Null when the phone does not say. With [quietly]
  /// nothing is asked: the place is only read when that was allowed before.
  Future<PlaceRef?> locateMe({bool quietly = false}) async {
    try {
      var allowed = await Geolocator.checkPermission();
      if (allowed == LocationPermission.denied && !quietly) allowed = await Geolocator.requestPermission();
      if (allowed == LocationPermission.denied || allowed == LocationPermission.deniedForever) return null;
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(timeLimit: Duration(seconds: 12)),
      );
      here = PlaceRef('Моё место', p.latitude, p.longitude);
      notifyListeners();
      return here;
    } on Object {
      return null;
    }
  }

  @override
  void dispose() {
    pause();
    unawaited(_network?.cancel());
    engine.close();
    squares?.dispose();
    _gone = true;
    _soon?.cancel();
    super.dispose();
  }
}
