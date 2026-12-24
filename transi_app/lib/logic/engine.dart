import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

import 'cells.dart';
import 'chain.dart';
import 'data.dart';
import 'online.dart';

/// One search as the traveller asked for it.
class Query {
  const Query(this.from, this.to, this.time, this.filters, {this.arrive = false});

  final PlaceRef from, to;
  final int time;
  final Filters filters;

  /// The time is the latest arrival instead of the departure.
  final bool arrive;

  Query copyWith({int? time, bool? arrive, Filters? filters}) =>
      Query(from, to, time ?? this.time, filters ?? this.filters, arrive: arrive ?? this.arrive);
}

/// Everything slow. It lives in an isolate of its own, so that the screen never waits.
class Engine {
  Engine(this.data) : index = PlaceIndex(data.table);

  RegionData data;
  PlaceIndex index;

  /// Puts more places behind those that are there.
  void join(List<CellBytes> cells) {
    data = data.join(cells);
    _table.prepare();
    index = PlaceIndex(_table);
  }

  final _feed = RegionFeed();
  LiveState live = const LiveState.none();

  Timetable get _table => data.table;

  List<Journey> search(Query q) {
    final from = q.arrive ? q.time - 8 * 3600 : q.time;
    final options = q.filters.options, via = q.filters.via;
    final a = q.from.endpoint(index), b = q.to.endpoint(index);
    final router = Router(
      Network.build(_table, from, q.time + (q.arrive ? 0 : 12 * 3600), live: _fresh(q.time)),
      options,
    );
    if (q.arrive) return router.searchArriving(a, b, q.time);
    // Late at night the next departure may be hours away.
    for (final window in const [3600, 3 * 3600, 8 * 3600]) {
      final ways = via == null
          ? router.search(a, b, q.time, q.time + window)
          : router.searchVia(a, [(via.endpoint(index), 0)], b, q.time, q.time + window);
      if (ways.isNotEmpty) return ways;
    }
    return const [];
  }

  /// The next departures of each saved trip, up to [_each], none when there is none for hours.
  List<List<Journey>> next(List<SavedTrip> trips, List<int> from, Filters filters) => [
    for (final (i, t) in trips.indexed)
      _soonest(search(Query(t.from, t.to, from[i], filters.copyWith(via: () => null)))),
  ];

  static const _each = 3;

  static List<Journey> _soonest(List<Journey> ways) {
    final seen = <int>{}, sorted = [...ways]..sort((a, b) => a.departure - b.departure);
    return [
      for (final w in sorted)
        if (seen.add(w.departure)) w,
    ].take(_each).toList();
  }

  /// The rides of a chain, found around those that were chosen by hand.
  ChainPlan chain(Draft d, int now, Filters filters) => _solver(filters, now).solve(chainOf(d, now, index));

  /// The ways of one link of a chain that leave between two moments.
  List<Journey> choices(Draft d, int link, int from, int until, int now, Filters filters) =>
      _solver(filters, now).choices(chainOf(d, now, index), link, from, until);

  ChainSolver _solver(Filters f, int now) => ChainSolver(_table, f.options, live: _fresh(now));

  /// For each way with a change that may fail: how to go on then. Null where nothing is at risk.
  List<Journey?> backups(List<Journey> ways, PlaceRef from, PlaceRef to, Filters filters, int now) {
    final tracker = Tracker(_table, from.endpoint(index), to.endpoint(index), TrackOptions(search: filters.options));
    return [
      for (final w in ways)
        if (w.transfers == 0 || w.spare >= 300)
          null
        else
          tracker
              .check(w, now, _fresh(now))
              .changes
              .where((c) => c.backup != null)
              .fold<ChangeStatus?>(null, (a, c) => a == null || c.spare < a.spare ? c : a)
              ?.backup,
    ];
  }

  List<Place> places(String text, double? lat, double? lon) => index.search(text, lat: lat, lon: lon, limit: 12);

  List<Run> vehicles(int now, double south, double west, double north, double east) =>
      runsNear(_table, now, south, west, north, east, live: _fresh(now));

  /// Only what leaves at the place itself: the trams on a forecourt are not those of the station.
  List<Departure> board(PlaceRef place, int from, {int limit = 60}) =>
      departures(_table, place.stops(index), from, live: _fresh(from), limit: limit);

  Future<LiveState?> refreshRegion() async => await _feed.fetch(_table) ?? (live.time == 0 ? null : live);

  LiveState _fresh(int now) => live.isFresh(now) ? live : const LiveState.none();
}

/// A draft with the stops of its places.
Chain chainOf(Draft d, int now, PlaceIndex index) => Chain(
  [for (final p in d.places) p.endpoint(index)],
  d.time ?? now,
  stays: d.stays,
  pins: d.pins,
  arrive: d.arrive && d.time != null,
);

/// The door to the [Engine]. Requests are functions; they must not hold on to the screen.
abstract class EngineDoor {
  Future<T> ask<T>(FutureOr<T> Function(Engine engine) work);
  void close() {}
}

/// Works at once and in the same isolate. For tests.
class DirectEngine extends EngineDoor {
  DirectEngine(this.engine);

  final Engine engine;

  @override
  Future<T> ask<T>(FutureOr<T> Function(Engine engine) work) async => work(engine);
}

class IsolateEngine extends EngineDoor {
  IsolateEngine._(this._isolate, this._port, this._answers) {
    _answers.listen((m) {
      final (int id, Object? value, String? error) = m as (int, Object?, String?);
      final waiting = _waiting.remove(id);
      error == null ? waiting?.complete(value) : waiting?.completeError(StateError(error));
    });
  }

  static Future<IsolateEngine> start(Uint8List pack, Uint8List shapes, [List<CellBytes> cells = const []]) async {
    final ready = ReceivePort(), answers = ReceivePort();
    final isolate = await Isolate.spawn(_run, (ready.sendPort, answers.sendPort, pack, shapes, cells));
    final port = await ready.first as SendPort;
    return IsolateEngine._(isolate, port, answers);
  }

  static void _run((SendPort, SendPort, Uint8List, Uint8List, List<CellBytes>) start) {
    final (ready, answers, pack, shapes, cells) = start;
    final engine = Engine(RegionData.parse(pack, shapes).join(cells));
    final inbox = ReceivePort();
    ready.send(inbox.sendPort);
    inbox.listen((m) async {
      final (int id, Function work) = m as (int, Function);
      try {
        answers.send((id, await (work as dynamic)(engine), null));
      } on Object catch (e) {
        answers.send((id, null, '$e'));
      }
    });
  }

  final Isolate _isolate;
  final SendPort _port;
  final ReceivePort _answers;
  final _waiting = <int, Completer<Object?>>{};
  int _last = 0;

  @override
  Future<T> ask<T>(FutureOr<T> Function(Engine engine) work) async {
    final done = _waiting[++_last] = Completer<Object?>();
    _port.send((_last, work));
    return await done.future as T;
  }

  @override
  void close() {
    _answers.close();
    _isolate.kill(priority: Isolate.immediate);
  }
}
