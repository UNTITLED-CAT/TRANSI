import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/app_model.dart';
import '../logic/beyond.dart';
import '../logic/boards.dart';
import '../logic/clock.dart';
import '../logic/data.dart';
import 'map_boards.dart';
import 'map_layers.dart';
import 'parts.dart';
import 'street_layer.dart';
import 'theme.dart';
import 'vehicles.dart';

/// What the map is about at the moment: a station, a run, a journey, or nothing special.
class MapShow {
  const MapShow({
    this.station,
    this.run,
    this.board,
    this.alight,
    this.journey,
    this.book,
    this.live,
    this.far,
    this.farRun,
    this.followed = false,
    this.around = false,
  });

  final PlaceRef? station;

  /// One run, of which the traveller uses the part from [board] to [alight].
  final Run? run;
  final int? board, alight;
  final Journey? journey;

  /// Has the trips of the [journey] when the timetable of the phone does not.
  final TripBook? book;

  /// The delays to draw the own runs with. Without it those of the region count.
  final LiveState? live;

  /// A trip that only the internet knows, and its number while its vehicle is on the map.
  final OnlineWhole? far;
  final Run? farRun;

  /// The journey is under way.
  final bool followed;

  /// The rest of the traffic stays on the map, pale.
  final bool around;

  /// What the camera goes to. As long as it stays the same, the map stays where it is.
  Object? get target {
    if (journey case final j?) {
      return j.rides.map((r) => '${r.tripId}:${r.from.departure}:${r.to.arrival}').join(',');
    }
    if (far case final f?) return f.id;
    return run != null ? (run, alight) : station;
  }

  /// Only the own rides are on the map.
  bool get alone => (journey != null || run != null || far != null) && !around;

  /// The runs that matter.
  Set<Run> get runs => {?run, ?farRun, ...?journey?.rides.map((r) => book == null ? r.run : _ofBook - r.run)};

  /// Runs of a book have other numbers on the map than those of the timetable and of the internet.
  static const _ofBook = -1 << 40;

  /// The trip of the book that has the number [run] on the map.
  BookTrip? trip(Run run) => book == null || run > _ofBook ? null : book!.trips[(_ofBook - run) >> 6];

  /// The vehicles of the book, moving with the delays that are known.
  List<(BookTrip, RunMotion)> motions() => [
    if (book case final b?)
      for (final r in journey?.rides ?? const <Ride>[])
        (b.trips[r.run >> 6], RunMotion.of(b.table, r.run, b.wayOf(r.run), live: live?[r.run], as: _ofBook - r.run)),
  ];

  Pattern _pattern(AppModel m, Run run) => (book?.table ?? m.table).patternOf(run);

  /// The ways of the traveller, one for every ride.
  List<(Line, List<Point>)> ways(AppModel m) => [
    if (run case final r?)
      () {
        final p = m.table.patternOf(r);
        return (p.line, m.shapes.along(m.table, p, board ?? 0, alight ?? p.length - 1));
      }(),
    if (far case final f?) (f.line, f.way),
    for (final r in journey?.rides ?? const <Ride>[])
      () {
        final p = _pattern(m, r.run);
        return (p.line, book?.along(r.run, r.board, r.alight) ?? m.shapes.along(m.table, p, r.board, r.alight));
      }(),
  ];

  /// Everything that has to be seen.
  List<LatLng> points(AppModel m) => [
    if (station case final p?) LatLng(p.lat, p.lon),
    for (final (_, way) in ways(m))
      for (final p in way) toMap(p),
  ];
}

/// The map: the ground, the stops and the vehicles, which the phone computes itself, and what
/// [show] asks for.
class TransitMap extends StatefulWidget {
  const TransitMap({
    required this.controller,
    this.show = const MapShow(),
    this.covered = 0,
    this.boards = false,
    this.idle,
    this.busy,
    required this.resting,
    this.onStop,
    this.onVehicle,
    super.key,
  });

  final MapController controller;
  final MapShow show;

  /// Share of the height that a panel hides at the bottom.
  final double covered;

  /// The next departures stand beside the stops, without a tap.
  final bool boards;

  /// True while nobody can see the map: then nothing is computed for it.
  final bool Function()? idle;

  /// True while something else moves over the map: new streets are drawn afterwards.
  final bool Function()? busy;

  /// True while the traveller looks at the map itself. Where a station or a journey takes it is
  /// no place to come back to when the app starts again.
  final bool Function() resting;
  final ValueChanged<PlaceRef>? onStop;
  final ValueChanged<Run>? onVehicle;

  @override
  State<TransitMap> createState() => _TransitMapState();
}

class _TransitMapState extends State<TransitMap> {
  Timer? _timer, _frame;

  /// The vehicles, which move by themselves between two looks at the timetable.
  final scene = VehicleScene();
  bool _asking = false, _again = false;

  /// Something new was to be shown while nobody could see the map.
  bool _missed = false;

  /// What is loaded: the part of the map, and the delays that were reckoned with.
  LatLngBounds? _loaded;
  LiveState? _loadedLive;
  Timetable? _loadedTable;
  int? _loadedFar;

  // Boards in the express mode.
  final _rows = <PlaceRef, List<BoardRow>>{};
  List<MapBoard> _boards = const [];
  MapCamera? _boardsAt;
  Timer? _boardsSoon, _placeSoon;

  /// The stops whose departures are kept at hand, with or without a board.
  List<PlaceRef> _candidatesNow = const [];
  int _boardsLoaded = 0;

  /// Where stops and boards stand: names of streets give way to them.
  final _taken = ValueNotifier<List<Rect>>(const []);

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
    _frame = Timer(Duration.zero, _move);
  }

  @override
  void didUpdateWidget(TransitMap old) {
    super.didUpdateWidget(old);
    if (old.boards != widget.boards || old.covered != widget.covered) _boardsAt = null;
    if (old.show.target != widget.show.target || old.show.alone != widget.show.alone) {
      _boardsAt = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _frame?.cancel();
    _boardsSoon?.cancel();
    _placeSoon?.cancel();
    _taken.dispose();
    scene.dispose();
    super.dispose();
  }

  /// Asked for many times a second, so it is looked up only once.
  ModalRoute<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _route = ModalRoute.of(context);
  }

  /// Whether anybody can see the map. While a journey is followed the app lives on in the
  /// background: no frames, no work.
  bool get _awake =>
      mounted &&
      SchedulerBinding.instance.framesEnabled &&
      (_route?.isCurrent ?? true) &&
      !(widget.idle?.call() ?? false);

  /// Moves the vehicles, as often as it makes a difference at this zoom.
  void _move() {
    final awake = _awake;
    if (awake) scene.advance(exactNow());
    if (awake && _missed) unawaited(_refresh());
    _frame = Timer(Duration(milliseconds: awake ? (scene.pause * 1000).round() : 300), _move);
  }

  /// New vehicles set out, departures pass.
  Future<void> _refresh() async {
    _missed = !_awake;
    if (_missed) return;
    if (widget.boards && _boardsSoon == null && now() - _boardsLoaded >= ModelScope.read(context).store.express.every) {
      _boardsSoon = Timer(Duration.zero, _loadBoards);
    }
    if (_asking) {
      _again = true;
      return;
    }
    // Where the internet stands in for a timetable its answers grow old.
    unawaited(ModelScope.read(context).lookAround());
    _asking = true;
    try {
      do {
        _again = false;
        final m = ModelScope.read(context), b = _around(m.store.vehicles.keep), region = m.region, table = m.table;
        final runs = await m.vehicles(b.south, b.west, b.north, b.east), beyond = m.beyond;
        await scene.prepare(table, m.shapes, runs);
        if (!mounted) return;
        final own = {...widget.show.runs.where((r) => !Beyond.isFar(r))},
            live = widget.show.live,
            fresh = region.isFresh(now());
        final others = fresh ? region : const LiveState.none();
        scene.load(
          m.table,
          m.shapes,
          {...own, ...runs},
          (r) => own.contains(r) ? live ?? others : others,
          exactNow(),
          far: beyond?.runs ?? const [],
          farTime: beyond?.time ?? 0,
          booked: widget.show.motions(),
          bookedTime: live?.time ?? 0,
        );
        _loadedFar = beyond?.version;
        _loaded = b;
        _loadedLive = region;
        _loadedTable = table;
        setState(() {});
      } while (_again);
    } finally {
      _asking = false;
    }
  }

  /// What is seen and at least [metres] around its middle: coming closer unloads nothing.
  LatLngBounds _around(double metres) {
    final b = widget.controller.camera.visibleBounds, c = b.center;
    final up = metres / 111200, side = up / math.cos(c.latitude * math.pi / 180);
    final high = math.max(up, b.north - b.south), wide = math.max(side, b.east - b.west);
    return LatLngBounds.unsafe(
      north: c.latitude + high,
      south: c.latitude - high,
      east: c.longitude + wide,
      west: c.longitude - wide,
    );
  }

  /// Loads at once what the map was moved to, and new delays.
  void _keepLoaded(AppModel m, MapCamera camera) {
    final seen = camera.visibleBounds, had = _loaded;
    final (west, north) = Streets.project(seen.north, seen.west);
    final (east, south) = Streets.project(seen.south, seen.east);
    if (!m.store.hidden.contains(MapLayer.streets)) m.squares?.show(camera.zoom, west, north, east, south);
    m.show(camera.zoom, west, north, east, south);
    if (had == null || _asking) return;
    if (identical(m.region, _loadedLive) &&
        identical(m.table, _loadedTable) &&
        m.beyond?.version == _loadedFar &&
        had.containsBounds(seen)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  bool Function(VehicleMark) _filter(AppModel m, double zoom) {
    final own = widget.show.runs, alone = widget.show.alone, store = m.store, look = m.store.vehicles;
    return (v) {
      if (own.contains(v.run)) return true;
      final mode = v.line.mode;
      // Farther away only those from before would be there, in one place.
      if (Beyond.isFar(v.run) && zoom < m.beyondFrom) return false;
      if (alone || !store.shows(mode)) return false;
      if (store.hidden.contains(MapLayer.unsure) && !v.live) return false;
      if (mode == Mode.bus) return zoom >= look.busesFrom;
      return zoom >= look.railsFrom || mode == Mode.longDistance;
    };
  }

  // Stops ---------------------------------------------------------------------------------

  /// From how many departures on a stop is worth showing at this zoom.
  static int _busy(double zoom) => zoom < 14 ? 3000 : (zoom < 15 ? 600 : 0);

  List<MapStop> _stops(AppModel m, MapCamera camera, Set<PlaceRef> boards) {
    final show = widget.show, out = <MapStop>[], seen = <PlaceRef>{};
    void add(PlaceRef p, {bool strong = false, Color color = Hue.soft}) {
      if (seen.add(p)) out.add(MapStop(p, strong: strong, color: color));
    }

    PlaceRef call(Pattern p, int i) {
      final s = p.stops[i], table = show.book?.table ?? m.table;
      return PlaceRef(table.stopNames[s], table.lat[s], table.lon[s]);
    }

    if (show.station case final p?) add(p, strong: true, color: Hue.accent);
    final rides = [
      if (show.run case final r?) (r, show.board ?? 0, show.alight ?? m.table.patternOf(r).length - 1),
      for (final r in show.journey?.rides ?? const <Ride>[]) (r.run, r.board, r.alight),
    ];
    for (final (run, a, b) in rides) {
      final p = show._pattern(m, run);
      for (final i in [a, b]) {
        add(call(p, i), strong: true, color: Hue.text);
      }
    }
    for (final (run, a, b) in rides) {
      final p = show._pattern(m, run), color = colorOf(m.shapes, p.line);
      if (camera.zoom < 11.5) continue;
      for (var i = a + 1; i < b; i++) {
        add(call(p, i), color: color);
      }
    }
    if (show.far case final f?) {
      for (final (i, c) in f.calls.indexed) {
        final end = i == 0 || i == f.calls.length - 1;
        if (end || camera.zoom >= 11.5) {
          add(PlaceRef(c.place, c.lat, c.lon), strong: end, color: end ? Hue.text : colorOf(m.shapes, f.line));
        }
      }
    }
    if (show.alone) return out;
    for (final p in m.store.stations) {
      add(m.named(p), color: Hue.accent);
    }
    boards.forEach(add);
    if (camera.zoom < 13) return out;
    if (camera.zoom >= 14) {
      for (final s in m.streets?.closed ?? const <ClosedStop>[]) {
        final p = PlaceRef(s.name, s.lat, s.lon);
        if (seen.add(p)) out.add(MapStop(p, closed: true, color: Hue.closed));
      }
    }
    final box = camera.visibleBounds, busy = _busy(camera.zoom);
    final places = [
      for (final p in m.stopsIn(box.south, box.west, box.north, box.east))
        if (p.$2 >= busy) p,
    ]..sort((a, b) => b.$2 - a.$2);
    for (final (p, _) in places.take(120)) {
      add(p);
    }
    return out;
  }

  /// Where the traveller stands on the screen.
  static Rect? _mine(AppModel m, MapCamera camera) => switch (m.here) {
    null => null,
    final p => Rect.fromCircle(center: camera.latLngToScreenOffset(LatLng(p.lat, p.lon)), radius: 11),
  };

  // Boards --------------------------------------------------------------------------------

  /// What floats over the map, and what the panel leaves free.
  (Rect, List<Rect>) _room(BuildContext context, Size size) {
    final top = MediaQuery.paddingOf(context).top, text = MediaQuery.textScalerOf(context).scale(1);
    final bottom = size.height * (1 - widget.covered);
    return (
      Rect.fromLTRB(4, top + 4, size.width - 4, bottom - 4),
      [
        Rect.fromLTRB(size.width - 66, 0, size.width, top + 122),
        Rect.fromLTRB(0, 0, math.min(size.width, 12 + 214 * text), top + 60),
        Rect.fromLTRB(0, bottom - 74, 50 + 96 * text, bottom),
      ],
    );
  }

  /// The stops that may get a board: the one beside the traveller first, those that have one
  /// already, then the nearest to the middle of what can be seen.
  List<(PlaceRef, Offset)> _candidates(AppModel m, MapCamera camera, Rect free) {
    final had = {for (final b in _boards) b.place}, busy = _busy(camera.zoom + 1), seen = camera.visibleBounds;
    final near = _besideMe(m);
    double rank((PlaceRef, Offset) x) =>
        x.$1 == near ? -1 : (x.$2 - free.center).distance + (had.contains(x.$1) ? 0 : 1e5);
    return [
      for (final (place, calls) in m.stopsIn(seen.south, seen.west, seen.north, seen.east))
        if ((calls >= busy || place == near || m.isStarred(place)) && place != widget.show.station)
          if (camera.latLngToScreenOffset(LatLng(place.lat, place.lon)) case final at when free.contains(at))
            (place, at),
    ]..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  /// While the map moves the boards go with their stops. Now and then, and when it stands, they
  /// are placed anew.
  void _placeBoards(BuildContext context, AppModel m, MapCamera camera, double scale) {
    final look = m.store.express;
    if (!widget.boards || camera.zoom < look.from) {
      _boards = const [];
      _boardsAt = null;
      return;
    }
    if (identical(camera, _boardsAt)) return;
    if (_boardsAt != null && _boards.isNotEmpty) {
      _boards = [for (final b in _boards) b.to(camera.latLngToScreenOffset(LatLng(b.place.lat, b.place.lon)))];
      _boardsAt = camera;
      _placeSoon ??= Timer(const Duration(milliseconds: 250), () {
        _placeSoon = null;
        if (mounted) setState(() => _boardsAt = null);
      });
      return;
    }
    final (free, floating) = _room(context, camera.nonRotatedSize);
    final stops = _candidates(m, camera, free);
    _boards = MapBoard.arrange(
      stops: stops,
      rows: {for (final e in _rows.entries) e.key: e.value.length},
      free: free,
      busy: [...floating, ?_mine(m, camera)],
      scale: scale,
      most: look.most,
      had: {for (final b in _boards) b.place: b},
    );
    _boardsAt = camera;
    _candidatesNow = [for (final (p, _) in stops.take(look.most * 3 ~/ 2)) p];
    if (_candidatesNow.any((p) => !_rows.containsKey(p))) {
      _boardsSoon ??= Timer(const Duration(milliseconds: 100), _loadBoards);
    }
  }

  /// The stop nearest to the traveller, unless hardly anything runs there.
  PlaceRef? _besideMe(AppModel m) {
    final here = m.here, of = (here, m.beyond?.version);
    if (of == _nearOf) return _near;
    _nearOf = of;
    return _near = here == null
        ? null
        : m.nearest([
            for (final (p, calls) in m.stopsIn(here.lat - .03, here.lon - .05, here.lat + .03, here.lon + .05))
              if (calls >= 100) p,
          ]);
  }

  PlaceRef? _near;
  (PlaceRef?, int?)? _nearOf;

  Future<void> _loadBoards() async {
    if (!mounted) return;
    // Those that are seen come first: only a few are asked for online.
    final places = {for (final b in _boards) b.place, ..._candidatesNow}.toList();
    _boardsLoaded = now();
    final rows = await ModelScope.read(context).mapBoards(places, ask: 3);
    _boardsSoon = null;
    if (!mounted) return;
    setState(() {
      _rows
        ..clear()
        ..addAll({for (final (i, p) in places.indexed) p: rows[i]});
      // The map may have moved on meanwhile.
      _boardsAt = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), show = widget.show, ways = show.ways(m), last = m.lastCamera;
    return FlutterMap(
      mapController: widget.controller,
      options: MapOptions(
        initialCenter: last == null
            ? LatLng(m.info.lat - .005 - widget.covered * .028, m.info.lon - .004)
            : LatLng(last.$1, last.$2),
        initialZoom: last?.$3 ?? 13.4,
        onPositionChanged: (c, _) {
          if (widget.resting()) m.camera = (c.center.latitude, c.center.longitude, c.zoom);
        },
        minZoom: 8,
        maxZoom: 18,
        backgroundColor: Hue.land,
        backgroundGridOptions: null,
        interactionOptions: const InteractionOptions(flags: InteractiveFlag.all & ~InteractiveFlag.rotate),
        onMapReady: () => WidgetsBinding.instance.addPostFrameCallback((_) => _refresh()),
      ),
      children: [
        _Ground(on: !m.store.hidden.contains(MapLayer.streets), taken: _taken, busy: widget.busy),
        if (ways.isNotEmpty) PolylineLayer(polylines: _lines(m, show, ways)),
        Builder(builder: (context) => _overlay(context, m)),
        if (m.here case final here?) IgnorePointer(child: MarkerLayer(markers: [_me(here)])),
      ],
    );
  }

  /// Everything that depends on where the camera is.
  Widget _overlay(BuildContext context, AppModel m) {
    final camera = MapCamera.of(context), size = camera.nonRotatedSize;
    final scale = (MediaQuery.textScalerOf(context).scale(10) / 10).clamp(1.0, 1.35);
    _placeBoards(context, m, camera, scale);
    // While the map moves another load may have dropped the departures of a board.
    final boards = [
      for (final b in _boards)
        if (_rows[b.place]?.isNotEmpty ?? false) b,
    ];
    final taken = [for (final b in boards) b.box], kept = {for (final b in boards) b.place};
    final stops = PlacedStop.all(
      camera,
      _stops(m, camera, kept),
      taken: taken,
      kept: kept,
      here: _mine(m, camera),
      scale: scale,
    );
    _taken.value = [
      ...taken,
      for (final s in stops) ...[s.dot, ?s.name],
    ];
    _keepLoaded(m, camera);
    scene.show(
      VehicleView(
        camera: camera,
        free: Rect.fromLTRB(2, 2, size.width - 2, size.height * (1 - widget.covered)),
        shapes: m.shapes,
        look: m.store.vehicles,
        on: _filter(m, camera.zoom),
        own: widget.show.runs,
        // A number must not hide a stop or what the screen is about, nor lie below a button.
        taken: [
          ...taken,
          ..._room(context, size).$2,
          for (final s in stops) ...[
            s.dot,
            if (s.stop.strong || kept.contains(s.stop.place) || m.isStarred(s.stop.place)) ?s.name,
          ],
        ],
        names: [for (final s in stops) ?s.name],
        isBeyond: (m.beyond?.cells.isEmpty ?? true) ? null : m.isBeyondAt,
      ),
      exactNow(),
    );
    return Stack(
      children: [
        VehiclesLayer(scene),
        StopsLayer(stops, scale: scale, onStop: widget.onStop),
        LabelsLayer(scene, onVehicle: widget.onVehicle),
        BoardsLayer(
          boards: boards,
          rows: _rows,
          screen: (p) => camera.latLngToScreenOffset(LatLng(p.lat, p.lon)),
          scale: scale,
          glide: m.store.express.glide,
          onTap: (p) => widget.onStop?.call(p),
        ),
        Positioned(
          right: 6,
          bottom: size.height * widget.covered + 4,
          child: IgnorePointer(child: _Sources(m)),
        ),
      ],
    );
  }

  /// The way of the traveller in the colours of the lines, dots where it goes on foot. Of a
  /// single run the rest is there too, pale.
  static List<Polyline> _lines(AppModel m, MapShow show, List<(Line, List<Point>)> ways) => [
    if (show.run case final r?)
      () {
        final p = m.table.patternOf(r);
        return Polyline(
          points: [for (final q in m.shapes.along(m.table, p, 0, p.length - 1)) toMap(q)],
          color: Color.lerp(colorOf(m.shapes, p.line), Colors.white, .6)!,
          strokeWidth: 4,
        );
      }(),
    for (final (i, (_, way)) in ways.indexed)
      if (i > 0)
        Polyline(
          points: [toMap(ways[i - 1].$2.last), toMap(way.first)],
          color: Hue.soft,
          strokeWidth: 4,
          pattern: const StrokePattern.dotted(),
        ),
    for (final (line, way) in ways)
      Polyline(
        points: [for (final p in way) toMap(p)],
        color: Color.alphaBlend(Colors.white30, colorOf(m.shapes, line)),
        strokeWidth: 5,
        borderStrokeWidth: 1,
        borderColor: Colors.white,
      ),
  ];

  static Marker _me(PlaceRef here) => Marker(
    point: LatLng(here.lat, here.lon),
    width: 34,
    height: 34,
    child: const DecoratedBox(
      decoration: BoxDecoration(color: Color(0x331A73E8), shape: BoxShape.circle),
      child: Center(
        child: SizedBox.square(
          dimension: 18,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Color(0xFF1A73E8),
              shape: BoxShape.circle,
              border: Border.fromBorderSide(BorderSide(color: Colors.white, width: 3)),
            ),
          ),
        ),
      ),
    ),
  );
}

/// Who made the map. Pieces of others may arrive while it is on the screen.
class _Sources extends StatefulWidget {
  const _Sources(this.model);

  final AppModel model;

  @override
  State<_Sources> createState() => _SourcesState();
}

class _SourcesState extends State<_Sources> {
  void _look((double, double, double, double) _, Set<int>? _) => setState(() {});

  @override
  void initState() {
    super.initState();
    widget.model.streets?.listeners.add(_look);
  }

  @override
  void dispose() {
    widget.model.streets?.listeners.remove(_look);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.model;
    return Text(
      [
        '© OpenStreetMap',
        if (m.squares?.isOpenSeen ?? false) OpenTiles.attribution else if (m.streets != null) 'Overture Maps',
      ].join(', '),
      textScaler: TextScaler.noScaling,
      style: TextStyle(fontSize: 10.5, color: Hue.soft, background: Paint()..color = const Color(0xB3FFFFFF)),
    );
  }
}

/// The ground under everything else: streets, or only the network of rails when the traveller
/// wants no streets.
class _Ground extends StatelessWidget {
  const _Ground({required this.on, required this.taken, this.busy});

  final bool on;
  final ValueListenable<List<Rect>> taken;
  final bool Function()? busy;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.read(context), streets = m.streets;
    return on && streets != null
        ? StreetLayer(streets: streets, taken: taken, busy: busy)
        : PolylineLayer(polylines: _network(m), simplificationTolerance: .6);
  }

  static List<Polyline>? _tracks;
  static Timetable? _tracksOf;

  /// Every stretch of track once.
  static List<Polyline> _network(AppModel m) {
    if (identical(_tracksOf, m.table)) return _tracks!;
    final seen = <(int, int)>{}, out = <Polyline>[];
    for (final p in m.table.patterns) {
      if (p.line.mode == Mode.bus || p.line.mode == Mode.longDistance) continue;
      for (var i = 0; i + 1 < p.length; i++) {
        final a = p.stops[i], b = p.stops[i + 1];
        if (!seen.add((math.min(a, b), math.max(a, b)))) continue;
        final way = m.shapes.between(a, b);
        if (way == null && distance(m.table.lat[a], m.table.lon[a], m.table.lat[b], m.table.lon[b]) > 1500) continue;
        out.add(
          Polyline(
            points: [
              for (final q in way ?? [(m.table.lat[a], m.table.lon[a]), (m.table.lat[b], m.table.lon[b])]) toMap(q),
            ],
            color: Hue.rails,
            strokeWidth: 2,
          ),
        );
      }
    }
    _tracksOf = m.table;
    return _tracks = out;
  }
}
