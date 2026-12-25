import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:transit_core/transit_core.dart';

import 'cells.dart';
import 'chain.dart';
import 'plans.dart';
import 'settings.dart';

/// Timetable and route shapes of the region.
class RegionData {
  RegionData(this.table, this.shapes);

  factory RegionData.parse(Uint8List pack, Uint8List shapes) {
    final table = Timetable.read(_unpack(pack));
    return RegionData(table, Shapes.read(table, _unpack(shapes)));
  }

  /// With the places around. Whatever has a number here keeps it.
  RegionData join(List<CellBytes> cells) {
    if (cells.isEmpty) return this;
    final more = [for (final c in cells) RegionData.parse(c.pack, c.shapes)];
    final (whole, stops) = Timetable.join(table, [for (final m in more) m.table]);
    return RegionData(whole, Shapes.join(shapes, [for (final m in more) m.shapes], stops));
  }

  /// All that the screen needs of the timetable, made beside it: that takes many frames.
  static Future<(RegionData, PlaceIndex)> open(Uint8List pack, Uint8List shapes, [List<CellBytes> cells = const []]) =>
      Isolate.run(() {
        final data = RegionData.parse(pack, shapes).join(cells);
        data.table.prepare();
        return (data, PlaceIndex(data.table));
      });

  /// The street map, which only the screen needs.
  static Future<Streets> streets(Uint8List packed) => Isolate.run(() => Streets.read(_unpack(packed)));

  static Uint8List _unpack(Uint8List b) => Uint8List.fromList(gzip.decode(b));

  final Timetable table;
  final Shapes shapes;
}

/// A place as it is saved. Stop numbers change with every timetable, names do not.
class PlaceRef {
  const PlaceRef(this.name, this.lat, this.lon, {this.label, this.isPoint = false});

  /// A place that is no stop, under the name that the traveller gives it.
  const PlaceRef.point(this.name, this.lat, this.lon) : label = null, isPoint = true;

  PlaceRef.of(Place p) : this(p.name, p.lat, p.lon);

  factory PlaceRef.fromJson(Map<String, dynamic> j) => PlaceRef(
    j['name'] as String,
    (j['lat'] as num).toDouble(),
    (j['lon'] as num).toDouble(),
    label: j['label'] as String?,
    isPoint: j['point'] == true,
  );

  final String name;
  final double lat, lon;

  /// What the traveller calls a stop, as "Работа". Only those with a star have one.
  final String? label;
  final bool isPoint;

  Map<String, Object> toJson() => {'name': name, 'lat': lat, 'lon': lon, 'label': ?label, if (isPoint) 'point': true};

  /// The same place called something else. Without a [text] a stop goes back to its own name.
  PlaceRef called(String text) =>
      isPoint ? PlaceRef.point(text, lat, lon) : PlaceRef(name, lat, lon, label: text.isEmpty ? null : text);

  /// Seconds on foot from here to [other], along streets.
  int walkTo(PlaceRef other) => walkTime(distance(lat, lon, other.lat, other.lon));

  /// Which of its names a place shows can change with a new timetable, so all of them count.
  Place? _place(PlaceIndex index) {
    if (isPoint) return null;
    final near = index.near(lat, lon, 1000);
    return near.where((p) => p.name == name).firstOrNull ??
        near.where((p) => p.stops.any((s) => index.table.stopNames[s] == name)).firstOrNull;
  }

  /// The place under the name that the timetable at hand shows, or as it was saved.
  PlaceRef now(PlaceIndex index) => switch (_place(index)) {
    final place? => PlaceRef.of(place),
    null => this,
  };

  /// The place as start or goal of a journey, with everything that can be reached on foot.
  Endpoint endpoint(PlaceIndex index) =>
      _place(index)?.endpoint(index.table) ?? Endpoint.at(index.table, name, lat, lon);

  /// The stops of the place itself. Where the timetable has no such place: those close to it.
  Iterable<int> stops(PlaceIndex index) =>
      _place(index)?.stops ??
      [
        for (final s in Endpoint.at(index.table, name, lat, lon).stops.entries)
          if (s.value <= 180) s.key,
      ];

  @override
  bool operator ==(Object other) =>
      other is PlaceRef && other.name == name && distance(lat, lon, other.lat, other.lon) < 300;

  @override
  int get hashCode => name.hashCode;
}

class SavedTrip {
  const SavedTrip(this.from, this.to);

  factory SavedTrip.fromJson(Map<String, dynamic> j) => SavedTrip(
    PlaceRef.fromJson(j['from'] as Map<String, dynamic>),
    PlaceRef.fromJson(j['to'] as Map<String, dynamic>),
  );

  final PlaceRef from, to;

  Map<String, Object> toJson() => {'from': from.toJson(), 'to': to.toJson()};

  @override
  bool operator ==(Object other) => other is SavedTrip && other.from == from && other.to == to;

  @override
  int get hashCode => Object.hash(from, to);
}

/// The kinds of transport as they are chosen, in the order in which they are shown.
enum ModeGroup {
  /// Light rail: what runs often within a city, on whatever track.
  city({Mode.tram, Mode.subway, Mode.suburban}),
  bus({Mode.bus}),
  regional({Mode.regional}),
  longDistance({Mode.longDistance}),

  /// Ferries, funiculars, cable cars.
  rest({Mode.ferry, Mode.other});

  const ModeGroup(this.modes);

  final Set<Mode> modes;
}

/// The filters as the traveller sets them. [options] turns them into rules for the search.
class Filters {
  const Filters({
    this.deutschlandticket = false,
    this.without = const {},
    this.maxTransfers = 4,
    this.margin = 0,
    this.maxWalk = anyWalk,
    this.pace = 1,
  });

  factory Filters.fromJson(Map<String, dynamic> j) => Filters(
    deutschlandticket: j['deutschlandticket'] as bool? ?? false,
    without: _whole({for (final m in j['without'] as List<dynamic>? ?? const []) ?Mode.values.asNameMap()[m]}),
    maxTransfers: j['maxTransfers'] as int? ?? 4,
    margin: j['margin'] as int? ?? 0,
    // Up to 0.16.4 there were 5, 10 and 20, and 20 was the usual.
    maxWalk: switch (j['maxWalk'] as int? ?? anyWalk) {
      <= 5 => 5,
      < 20 => 15,
      _ => anyWalk,
    },
    pace: (j['pace'] as num?)?.toDouble() ?? 1,
  );

  /// Up to 0.16.4 trams and the S-Bahn were chosen one by one, and there was no underground. A
  /// group of which only a part was off is on again.
  static Set<Mode> _whole(Set<Mode> off) => {
    for (final g in ModeGroup.values)
      if (off.containsAll(g.modes.difference({Mode.subway}))) ...g.modes,
  };

  /// Minutes on foot that count as no limit. More than an hour nobody walks to a stop.
  static const anyWalk = 60;

  final bool deutschlandticket;
  final Set<Mode> without;
  final int maxTransfers;

  /// Extra minutes for every change.
  final int margin;

  /// Longest walk to the first stop and from the last one, in minutes.
  final int maxWalk;

  /// Walks take this many times as long as usual: more than 1 for who walks slowly. It belongs
  /// to the traveller, not to one search, so it is no filter and stays when those are cleared.
  final double pace;

  /// The usual search. The stop on the way stays with [keepVia].
  Filters cleared() => Filters(pace: pace);

  Filters copyWith({
    bool? deutschlandticket,
    Set<Mode>? without,
    int? maxTransfers,
    int? margin,
    int? maxWalk,
    double? pace,
  }) => Filters(
    deutschlandticket: deutschlandticket ?? this.deutschlandticket,
    without: without ?? this.without,
    maxTransfers: maxTransfers ?? this.maxTransfers,
    margin: margin ?? this.margin,
    maxWalk: maxWalk ?? this.maxWalk,
    pace: pace ?? this.pace,
  );

  /// Whether any of these is used.
  bool uses(ModeGroup group) => !options.avoid.containsAll(group.modes);

  /// With a group of transport or without it. Long-distance trains and the Deutschlandticket rule
  /// each other out, so asking for the trains takes the ticket away.
  Filters withGroup(ModeGroup group, {required bool on}) => copyWith(
    deutschlandticket: deutschlandticket && !(on && group == ModeGroup.longDistance),
    without: on ? without.difference(group.modes) : without.union(group.modes),
  );

  Map<String, Object> toJson() => {
    'deutschlandticket': deutschlandticket,
    'without': [for (final m in without) m.name],
    'maxTransfers': maxTransfers,
    'margin': margin,
    'maxWalk': maxWalk,
    if (pace != 1) 'pace': pace,
  };

  SearchOptions get options => SearchOptions(
    avoid: {...without, if (deutschlandticket) Mode.longDistance},
    maxTransfers: maxTransfers,
    extraTransferTime: margin * 60,
    maxWalk: maxWalk * 60,
    walkFactor: pace,
  );

  /// How many filters differ from the usual search.
  int get count =>
      [deutschlandticket, without.isNotEmpty, maxTransfers < 4, margin > 0, maxWalk < anyWalk].where((x) => x).length;
}

/// A journey that is being followed, as it is kept on the phone.
class Followed {
  Followed(
    this.journey,
    this.from,
    this.to,
    this.filters, {
    this.aboard,
    this.missed,
    this.isFar = false,
    this.plan,
    this.by,
    this.isQuiet = false,
  });

  factory Followed.fromJson(Map<String, dynamic> j) => Followed(
    Journey.fromJson(j['journey'] as Map<String, dynamic>),
    PlaceRef.fromJson(j['from'] as Map<String, dynamic>),
    PlaceRef.fromJson(j['to'] as Map<String, dynamic>),
    Filters.fromJson(j['filters'] as Map<String, dynamic>),
    aboard: j['aboard'] as int?,
    missed: j['missed'] as int?,
    isFar: j['far'] == true,
    plan: j['plan'] as int?,
    by: j['by'] as int?,
    isQuiet: j['quiet'] == true,
  );

  final Journey journey;
  final PlaceRef from, to;
  final Filters filters;

  /// What the traveller said: the ride they are on, or the one they missed.
  final int? aboard, missed;

  /// Its trips are not in the timetable of the phone but in a [TripBook] of its own.
  final bool isFar;

  /// The number of the plan that it comes from, and when the traveller wants to be there.
  final int? plan, by;

  /// Only what goes wrong is told.
  final bool isQuiet;

  Map<String, Object> toJson() => {
    'journey': journey.toJson(),
    'from': from.toJson(),
    'to': to.toJson(),
    'filters': filters.toJson(),
    'aboard': ?aboard,
    'missed': ?missed,
    if (isFar) 'far': true,
    'plan': ?plan,
    'by': ?by,
    if (isQuiet) 'quiet': true,
  };

  Followed say({int? aboard, int? missed}) => _with(journey, aboard, missed, isQuiet);

  /// The same, told like any other journey.
  Followed aloud() => _with(journey, aboard, missed, false);

  Followed _with(Journey j, int? aboard, int? missed, bool isQuiet) => Followed(
    j,
    from,
    to,
    filters,
    aboard: aboard,
    missed: missed,
    isFar: isFar,
    plan: plan,
    by: by,
    isQuiet: isQuiet,
  );

  /// The same trip with another way to go on.
  Followed change(Journey way) => _with(way, aboard, null, isQuiet);
}

/// What can be taken off the map, besides the kinds of transport: the streets, and vehicles
/// without live data.
enum MapLayer { streets, unsure }

/// Small file on the phone with everything the app has to remember.
class Store {
  Store(this.file);

  static Future<Store> open() async {
    final dir = await getApplicationSupportDirectory();
    return Store(File('${dir.path}/state.json'))..load(first: true);
  }

  final File file;

  List<SavedTrip> trips = [];
  List<SavedChain> chains = [];
  List<PlaceRef> recent = [];

  /// Places with a star: stops, and points on the map that have a name.
  List<PlaceRef> stations = [];

  /// Stops without a star that the traveller has given a name of their own.
  List<PlaceRef> names = [];
  Filters filters = const Filters();
  Followed? followed;

  /// Trips that are made every week, and journeys that are followed when their time comes.
  List<Plan> plans = [];
  List<Followed> later = [];

  /// The region that is shown, and when its data were last compared with the source.
  String region = 'karlsruhe';
  int dataChecked = 0;

  /// When a newer version of the app was looked for, and the version that the traveller put off.
  int updateChecked = 0;
  String? updateLater;

  /// The app was never used on this phone: it says hello first.
  bool isNew = false;

  /// Where the map stood last: latitude, longitude and zoom. Null: the middle of the region.
  (double, double, double)? camera;

  /// How much is fetched by itself, what is told on the way, and how the vehicles and the
  /// express mode look.
  LiveSettings live = const LiveSettings();
  NoticeSettings notices = const NoticeSettings();
  VehicleLook vehicles = const VehicleLook();
  ExpressLook express = const ExpressLook();

  /// The next departures stand above the stops on the map.
  bool mapBoards = false;

  /// The nearest saved trip over the menu of the map: only for those who ask for it.
  TripBarMode tripBar = TripBarMode.never;

  /// What the traveller took off the map.
  Set<MapLayer> hidden = {};
  Set<Mode> hiddenModes = {};

  /// Only transport for which the Deutschlandticket is valid is on the map.
  bool ticketOnly = false;

  bool shows(Mode mode) => !hiddenModes.contains(mode) && !(ticketOnly && mode == Mode.longDistance);
  bool get showsVehicles => Mode.values.any(shows);

  /// With [first] a phone without the file counts as one that the app is new to.
  void load({bool first = false}) {
    if (!file.existsSync()) {
      isNew = first;
      return;
    }
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      trips = [for (final t in j['trips'] as List<dynamic>) SavedTrip.fromJson(t as Map<String, dynamic>)];
      chains = [
        for (final c in j['chains'] as List<dynamic>? ?? const []) SavedChain.fromJson(c as Map<String, dynamic>),
      ];
      recent = [for (final p in j['recent'] as List<dynamic>) PlaceRef.fromJson(p as Map<String, dynamic>)];
      filters = Filters.fromJson(j['filters'] as Map<String, dynamic>);
      _takePlans(j);
      Map<String, dynamic> part(String key) => j[key] as Map<String, dynamic>? ?? const {};
      region = j['region'] as String? ?? region;
      dataChecked = j['dataChecked'] as int? ?? 0;
      updateChecked = j['updateChecked'] as int? ?? 0;
      updateLater = j['updateLater'] as String?;
      isNew = j['isNew'] as bool? ?? false;
      camera = switch (j['camera']) {
        [final num lat, final num lon, final num zoom] => (lat.toDouble(), lon.toDouble(), zoom.toDouble()),
        _ => null,
      };
      live = LiveSettings.fromJson(part('live'));
      notices = NoticeSettings.fromJson(part('notices'));
      vehicles = VehicleLook.fromJson(part('vehicles'));
      express = ExpressLook.fromJson(part('express'));
      mapBoards = j['mapBoards'] as bool? ?? false;
      // 0.16.0 and 0.16.1 kept "tripBar", also when nobody had chosen it.
      tripBar = TripBarMode.values.asNameMap()[j['savedTripBar']] ?? TripBarMode.never;
      stations = [
        for (final p in j['stations'] as List<dynamic>? ?? const []) PlaceRef.fromJson(p as Map<String, dynamic>),
      ];
      names = [for (final p in j['names'] as List<dynamic>? ?? const []) PlaceRef.fromJson(p as Map<String, dynamic>)];
      final off = j['hidden'] as List<dynamic>? ?? const [];
      hidden = {for (final n in off) ?MapLayer.values.asNameMap()[n]};
      hiddenModes = {
        for (final n in j['hiddenModes'] as List<dynamic>? ?? const []) ?Mode.values.asNameMap()[n],
        // Up to 0.16.4 there were only the buses and everything.
        if (off.contains('buses')) Mode.bus,
        if (off.contains('vehicles')) ...Mode.values,
      };
      ticketOnly = j['ticketOnly'] as bool? ?? false;
    } on Object {
      // A damaged file must not keep the app from starting.
      file.renameSync('${file.path}.damaged');
    }
  }

  /// What the app and the service both change. Each tells the other.
  Map<String, Object> _plansJson() => {
    'followed': ?followed?.toJson(),
    if (plans.isNotEmpty) 'plans': [for (final p in plans) p.toJson()],
    if (later.isNotEmpty) 'later': [for (final f in later) f.toJson()],
  };

  String get shared => jsonEncode(_plansJson());
  void share(String shared) => _takePlans(jsonDecode(shared) as Map<String, dynamic>);

  void _takePlans(Map<String, dynamic> j) {
    List<T> all<T>(String key, T Function(Map<String, dynamic>) read) => [
      for (final x in j[key] as List<dynamic>? ?? const []) read(x as Map<String, dynamic>),
    ];
    followed = j['followed'] == null ? null : Followed.fromJson(j['followed'] as Map<String, dynamic>);
    plans = all('plans', Plan.fromJson);
    later = all('later', Followed.fromJson);
  }

  void save() {
    final part = File('${file.path}.part')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'trips': [for (final t in trips) t.toJson()],
          if (chains.isNotEmpty) 'chains': [for (final c in chains) c.toJson()],
          'recent': [for (final p in recent) p.toJson()],
          'filters': filters.toJson(),
          ..._plansJson(),
          'region': region,
          'dataChecked': dataChecked,
          'updateChecked': updateChecked,
          'updateLater': ?updateLater,
          if (isNew) 'isNew': true,
          if (camera case (final lat, final lon, final zoom)) 'camera': [lat, lon, zoom],
          'live': live.toJson(),
          'notices': notices.toJson(),
          'vehicles': vehicles.toJson(),
          'express': express.toJson(),
          'mapBoards': mapBoards,
          if (tripBar != TripBarMode.never) 'savedTripBar': tripBar.name,
          'stations': [for (final p in stations) p.toJson()],
          if (names.isNotEmpty) 'names': [for (final p in names) p.toJson()],
          'hidden': [for (final l in hidden) l.name],
          if (hiddenModes.isNotEmpty) 'hiddenModes': [for (final m in hiddenModes) m.name],
          if (ticketOnly) 'ticketOnly': true,
        }),
        flush: true,
      );
    part.renameSync(file.path);
  }
}
