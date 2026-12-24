import 'dart:async';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:geolocator/geolocator.dart';
import 'package:transit_core/transit_core.dart';

import 'boards.dart';
import 'clock.dart';
import 'data.dart';
import 'engine.dart';
import 'follower.dart';
import 'online.dart';
import 'packs.dart';
import 'service.dart';
import 'settings.dart';
import 'squares.dart';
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
    this.reopen,
  }) : index = PlaceIndex(data.table),
       _usage = Usage.ofApp(store.file.parent) {
    cityNames = info.prefixes;
    service.onUpdate = _fromService;
    if (store.followed != null) _follow(store.followed!);
  }

  final RegionData data;
  final EngineDoor engine;
  final Store store;
  final Online online;
  final FollowService service;
  final PlaceIndex index;

  /// The region that is shown, and the others.
  final RegionInfo info;
  final Packs packs;

  /// Starts anew with the region that the store names. Null in tests.
  final Future<void> Function()? reopen;

  /// The ground of the map, if it is there.
  final Streets? streets;

  /// Fetches more of it where somebody looks.
  final MapSquares? squares;

  Timetable get table => data.table;
  Shapes get shapes => data.shapes;
  Filters get filters => store.filters;

  /// Delays of the whole region, when they were fetched.
  LiveState region = const LiveState.none();
  bool fetchingRegion = false;

  /// True on Wi-Fi and the like, where a few megabytes do not matter.
  bool wifi = false;

  /// How much may be fetched by itself in the present network.
  LiveMode get liveMode => store.live.mode(wifi: wifi);
  PlaceRef? here;

  Follower? follower;
  Timer? _regionTimer, _followTimer;
  StreamSubscription<List<ConnectivityResult>>? _network;

  // The region ----------------------------------------------------------------------------

  /// Called when the app comes to the front.
  Future<void> resume() async {
    _network ??= Connectivity().onConnectivityChanged.listen(_onNetwork);
    _onNetwork(await Connectivity().checkConnectivity());
    // After a long time nobody remembers what was on the screen: a new timetable may take over.
    if (_left != null && now() - _left! > 1800 && follower == null && packs.waiting(info.id) != null) {
      if (reopen case final again?) return again();
    }
    unawaited(locateMe(quietly: true));
    unawaited(_checkData());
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
    _applyMode(first ? null : before);
    notifyListeners();
  }

  bool _networkKnown = false;

  void _applyMode(LiveMode? before) {
    final mode = liveMode;
    online.allowed = mode != LiveMode.timetable;
    if (squares case final s?) {
      final allowed = store.live.mapAllowed(wifi: wifi);
      if (allowed && !s.allowed) {
        s
          ..allowed = true
          ..retry();
      }
      s.allowed = allowed;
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

  /// Where the map stood the last time, unless that was in another region.
  (double, double, double)? get lastCamera => switch (camera ?? store.camera) {
    final c? when info.contains(c.$1, c.$2) => c,
    _ => null,
  };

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

  Future<List<Journey?>> backups(List<Journey> ways, PlaceRef from, PlaceRef to) =>
      engine.ask(_backups(ways, from, to, store.filters, now()));
  static List<Journey?> Function(Engine) _backups(List<Journey> ways, PlaceRef from, PlaceRef to, Filters f, int now) =>
      (e) => e.backups(ways, from, to, f, now);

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
  Future<List<List<BoardRow>>> mapBoards(List<PlaceRef> places, {int ask = 0}) async {
    // A few more than are shown: with delays from online the order changes.
    final t = now(), look = store.express, own = await engine.ask(_boards(places, t, look.rows + 5));
    if (!region.isFresh(t) && liveMode == LiveMode.full) {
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
    return [
      for (final (i, p) in places.indexed)
        boardRows(
          table,
          own[i],
          _calls[p]?.$2 ?? const [],
        ).where((r) => r.time >= t - 20 && r.time < t + look.within * 60).take(look.rows).toList(),
    ];
  }

  /// Where the lines go from a stop on the map.
  Directions directions(PlaceRef place) => _directions[place] ??= Directions.of(table, place.stops(index));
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

  // Beyond the region ---------------------------------------------------------------------

  /// Whether the region has this place with everything that leaves there.
  bool knows(PlaceRef place) => info.contains(place.lat, place.lon) && _has(place);

  /// Whether some trips of the timetable on the phone stop there.
  bool _has(PlaceRef place) => _stops[place] ??= place.stops(index).isNotEmpty;
  final _stops = <PlaceRef, bool>{};

  /// Whether the phone can find ways between these places. To where the traveller stands
  /// there may be a longer walk. Unless [knows] is true for both, it does not find all of them.
  bool covers(PlaceRef from, PlaceRef to) =>
      [from, to].every((p) => _has(p) || p == here && p.endpoint(index).stops.isNotEmpty);

  /// Whether nothing better can be found online than on the phone.
  bool isInside(PlaceRef from, PlaceRef to) => covers(from, to) && [from, to].every((p) => info.contains(p.lat, p.lon));

  /// Stops all over the country, or null without an answer.
  Future<List<PlaceRef>?> farPlaces(String text) async {
    final near = here ?? PlaceRef(info.name, info.lat, info.lon);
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

  void setExpress(ExpressLook look) {
    store.express = look;
    _keep();
  }

  void showLayer(MapLayer layer, {required bool on}) {
    on ? store.hidden.remove(layer) : store.hidden.add(layer);
    _keep();
  }

  /// A saved place under the name that it has in this region.
  PlaceRef named(PlaceRef p) => _named[p] ??= p.now(index);
  final _named = <PlaceRef, PlaceRef>{};

  bool isStarred(PlaceRef p) => store.stations.any((x) => named(x) == named(p));

  void toggleStar(PlaceRef p) {
    store.stations = isStarred(p)
        ? [
            for (final x in store.stations)
              if (named(x) != named(p)) x,
          ]
        : [...store.stations, p];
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

  Future<void> follow(Journey journey, PlaceRef from, PlaceRef to) async {
    final f = Followed(journey, from, to, store.filters);
    _follow(f);
    store.followed = f;
    _keep();
    await service.start();
    await _tick();
  }

  void _follow(Followed f) => follower = Follower(table, index, online, f);

  /// Goes on with another way.
  Future<void> switchTo(Journey way) async {
    final old = follower!;
    final f = old.followed.change(way);
    _follow(f);
    follower!
      ..trips.addAll(old.trips)
      ..fetched = old.fetched;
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
    _keep();
    await service.stop();
  }

  void _fromService(Map<dynamic, dynamic> m) {
    if (m['stopped'] == true) {
      store.followed = null;
      follower = null;
    } else {
      follower?.unpack(m);
    }
    notifyListeners();
  }

  /// Fetches by itself only while no service does it.
  Future<void> _tick() async {
    _followTimer?.cancel();
    final f = follower;
    if (f == null) return;
    if (!await service.running) await f.refresh(now());
    if (follower != f) return;
    final s = status;
    notifyListeners();
    if (s == null || s.finished) return;
    _followTimer = Timer(Duration(seconds: f.pause(s, now())), _tick);
  }

  /// Live state of a journey that is only looked at. Costs a few kilobytes per ride.
  Future<Follower> look(Journey journey, PlaceRef from, PlaceRef to) async {
    final f = Follower(table, index, online, Followed(journey, from, to, store.filters));
    await f.refresh(now());
    return f;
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
    super.dispose();
  }
}
