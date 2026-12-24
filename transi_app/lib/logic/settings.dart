import 'package:transit_core/transit_core.dart';

import 'boards.dart';

/// Everything that can be set about how the app looks and what it fetches, in one place. The
/// store keeps what differs from the usual, so a better usual value reaches everybody. The
/// screen for it is lib/ui/settings_page.dart; what is not there can only be changed here.

/// How the vehicles stand on the map.
class VehicleLook {
  const VehicleLook({
    this.length = 1,
    this.minLength = 40,
    this.maxLength = 1000,
    this.width = 5,
    this.sides = true,
    this.side = 4,
    this.lanes = 4,
    this.railsFrom = 11,
    this.busesFrom = 14,
    this.keep = 12000,
    this.glide = 2.5,
  });

  factory VehicleLook.fromJson(Map<String, dynamic> j) {
    const usual = VehicleLook();
    double number(String key, double or) => (j[key] as num?)?.toDouble() ?? or;
    return VehicleLook(
      length: number('length', usual.length),
      minLength: number('minLength', usual.minLength),
      maxLength: number('maxLength', usual.maxLength),
      width: number('width', usual.width),
      sides: j['sides'] as bool? ?? usual.sides,
      side: number('side', usual.side),
      lanes: j['lanes'] as int? ?? usual.lanes,
      railsFrom: number('railsFrom', usual.railsFrom),
      busesFrom: number('busesFrom', usual.busesFrom),
      keep: number('keep', usual.keep),
      glide: number('glide', usual.glide),
    );
  }

  /// The strip covers where the vehicle can be: 1 all of that, 0.5 half of it.
  final double length;

  /// Limits of a strip in metres.
  final double minLength, maxLength;

  /// How broad a strip is, in points of the screen.
  final double width;

  /// Each direction has its own side of the track, [side] points away from its middle.
  final bool sides;
  final double side;

  /// So many strips stand side by side at most where vehicles are close together.
  final int lanes;

  /// The zoom from which trams and trains are shown, and buses.
  final double railsFrom, busesFrom;

  /// Vehicles this many metres around what is seen stay loaded, however close the map is.
  final double keep;

  /// Seconds in which a vehicle slides to its new place when its delay changes.
  final double glide;

  VehicleLook copyWith({double? length, double? maxLength, double? width, bool? sides, double? busesFrom}) =>
      VehicleLook(
        length: length ?? this.length,
        minLength: minLength,
        maxLength: maxLength ?? this.maxLength,
        width: width ?? this.width,
        sides: sides ?? this.sides,
        side: side,
        lanes: lanes,
        railsFrom: railsFrom,
        busesFrom: busesFrom ?? this.busesFrom,
        keep: keep,
        glide: glide,
      );

  StripRule get rule => StripRule(factor: length, least: minLength, most: maxLength);

  Map<String, Object> toJson() {
    const usual = VehicleLook();
    return {
      if (length != usual.length) 'length': length,
      if (minLength != usual.minLength) 'minLength': minLength,
      if (maxLength != usual.maxLength) 'maxLength': maxLength,
      if (width != usual.width) 'width': width,
      if (sides != usual.sides) 'sides': sides,
      if (side != usual.side) 'side': side,
      if (lanes != usual.lanes) 'lanes': lanes,
      if (railsFrom != usual.railsFrom) 'railsFrom': railsFrom,
      if (busesFrom != usual.busesFrom) 'busesFrom': busesFrom,
      if (keep != usual.keep) 'keep': keep,
      if (glide != usual.glide) 'glide': glide,
    };
  }
}

/// The letters for north, east, south and west, in the order of [Compass].
enum CompassLetters {
  russian('Русские', 'СВЮЗ'),
  german('Немецкие', 'NOSW'),
  english('Английские', 'NESW');

  const CompassLetters(this.title, this._letters);

  final String title, _letters;

  String of(Compass side) => _letters[side.index];

  /// All four, as they are read out loud: north, south, west, east.
  String get all => [Compass.north, Compass.south, Compass.west, Compass.east].map(of).join(' ');
}

/// The express mode: the next departures beside the stops on the map.
class ExpressLook {
  const ExpressLook({
    this.letters = CompassLetters.russian,
    this.rows = 4,
    this.within = 60,
    this.most = 24,
    this.from = 12,
    this.every = 10,
    this.glide = .25,
  });

  factory ExpressLook.fromJson(Map<String, dynamic> j) {
    const usual = ExpressLook();
    double number(String key, double or) => (j[key] as num?)?.toDouble() ?? or;
    return ExpressLook(
      letters: CompassLetters.values.asNameMap()[j['letters']] ?? usual.letters,
      rows: j['rows'] as int? ?? usual.rows,
      within: j['within'] as int? ?? usual.within,
      most: j['most'] as int? ?? usual.most,
      from: number('from', usual.from),
      every: j['every'] as int? ?? usual.every,
      glide: number('glide', usual.glide),
    );
  }

  /// How the sides of the world are written.
  final CompassLetters letters;

  /// Departures beside a stop at most.
  final int rows;

  /// Only what leaves within so many minutes is shown: a board has room for two digits.
  final int within;

  /// Boards on the screen at most.
  final int most;

  /// The zoom from which there are boards.
  final double from;

  /// Seconds from one look at the departures to the next.
  final int every;

  /// Seconds in which a board comes, goes or moves to another side of its stop.
  final double glide;

  ExpressLook copyWith({CompassLetters? letters, int? rows, int? within, int? most, double? from}) => ExpressLook(
    letters: letters ?? this.letters,
    rows: rows ?? this.rows,
    within: within ?? this.within,
    most: most ?? this.most,
    from: from ?? this.from,
    every: every,
    glide: glide,
  );

  Map<String, Object> toJson() {
    const usual = ExpressLook();
    return {
      if (letters != usual.letters) 'letters': letters.name,
      if (rows != usual.rows) 'rows': rows,
      if (within != usual.within) 'within': within,
      if (most != usual.most) 'most': most,
      if (from != usual.from) 'from': from,
      if (every != usual.every) 'every': every,
      if (glide != usual.glide) 'glide': glide,
    };
  }
}

/// How much is fetched from the internet by itself.
enum LiveMode {
  /// The delays of the whole city, again and again.
  full,

  /// Only what is open or followed: a station, a run, a journey.
  saving,

  /// Nothing: the timetable on the phone has to do.
  timetable,
}

/// How long the nearest saved trip stands over the menu of the map.
enum TripBarMode {
  always,

  /// After the start of the app, until the traveller goes on to something else.
  once,
  never,
}

class LiveSettings {
  const LiveSettings({
    this.onWifi = LiveMode.full,
    this.onMobile = LiveMode.saving,
    this.everyOnWifi = 120,
    this.everyOnMobile = 120,
    this.mapOnMobile = true,
  });

  factory LiveSettings.fromJson(Map<String, dynamic> j) {
    const usual = LiveSettings();
    LiveMode mode(String key, LiveMode or) => LiveMode.values.asNameMap()[j[key]] ?? or;
    return LiveSettings(
      onWifi: mode('onWifi', usual.onWifi),
      onMobile: mode('onMobile', usual.onMobile),
      everyOnWifi: j['everyOnWifi'] as int? ?? usual.everyOnWifi,
      everyOnMobile: j['everyOnMobile'] as int? ?? usual.everyOnMobile,
      mapOnMobile: j['mapOnMobile'] as bool? ?? usual.mapOnMobile,
    );
  }

  final LiveMode onWifi, onMobile;

  /// Seconds from one look at the delays of the city to the next. The source has new ones about
  /// every 30 seconds. A station and a journey that are open are asked for apart from that, more often.
  final int everyOnWifi, everyOnMobile;

  /// Whether more of the map is fetched over mobile data too. Never in [LiveMode.timetable].
  final bool mapOnMobile;

  bool mapAllowed({required bool wifi}) => mode(wifi: wifi) != LiveMode.timetable && (wifi || mapOnMobile);
  LiveMode mode({required bool wifi}) => wifi ? onWifi : onMobile;
  int every({required bool wifi}) => wifi ? everyOnWifi : everyOnMobile;

  LiveSettings copyWith({
    LiveMode? onWifi,
    LiveMode? onMobile,
    int? everyOnWifi,
    int? everyOnMobile,
    bool? mapOnMobile,
  }) => LiveSettings(
    onWifi: onWifi ?? this.onWifi,
    onMobile: onMobile ?? this.onMobile,
    everyOnWifi: everyOnWifi ?? this.everyOnWifi,
    everyOnMobile: everyOnMobile ?? this.everyOnMobile,
    mapOnMobile: mapOnMobile ?? this.mapOnMobile,
  );

  Map<String, Object> toJson() {
    const usual = LiveSettings();
    return {
      if (onWifi != usual.onWifi) 'onWifi': onWifi.name,
      if (onMobile != usual.onMobile) 'onMobile': onMobile.name,
      if (everyOnWifi != usual.everyOnWifi) 'everyOnWifi': everyOnWifi,
      if (everyOnMobile != usual.everyOnMobile) 'everyOnMobile': everyOnMobile,
      if (mapOnMobile != usual.mapOnMobile) 'mapOnMobile': mapOnMobile,
    };
  }
}

/// What the phone tells during a journey, and how early.
class NoticeSettings {
  const NoticeSettings({this.leaveAhead = 300, this.getOffAhead = 150, this.off = const {}});

  factory NoticeSettings.fromJson(Map<String, dynamic> j) {
    const usual = NoticeSettings();
    return NoticeSettings(
      leaveAhead: j['leaveAhead'] as int? ?? usual.leaveAhead,
      getOffAhead: j['getOffAhead'] as int? ?? usual.getOffAhead,
      off: {for (final n in j['off'] as List<dynamic>? ?? const []) ?NoticeKind.values.asNameMap()[n]},
    );
  }

  /// Seconds before it is time to set out, and to get off.
  final int leaveAhead, getOffAhead;

  /// What is not told. That a plan does not work any more is always told.
  final Set<NoticeKind> off;

  bool tells(NoticeKind kind) => kind == NoticeKind.broken || !off.contains(kind);

  NoticeSettings copyWith({int? leaveAhead, int? getOffAhead}) =>
      NoticeSettings(leaveAhead: leaveAhead ?? this.leaveAhead, getOffAhead: getOffAhead ?? this.getOffAhead, off: off);

  NoticeSettings turn(NoticeKind kind, {required bool on}) => NoticeSettings(
    leaveAhead: leaveAhead,
    getOffAhead: getOffAhead,
    off: on ? ({...off}..remove(kind)) : {...off, kind},
  );

  Map<String, Object> toJson() {
    const usual = NoticeSettings();
    return {
      if (leaveAhead != usual.leaveAhead) 'leaveAhead': leaveAhead,
      if (getOffAhead != usual.getOffAhead) 'getOffAhead': getOffAhead,
      if (off.isNotEmpty) 'off': [for (final k in off) k.name],
    };
  }
}
