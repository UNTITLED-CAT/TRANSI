import 'dart:math' as math;

import 'package:transit_core/transit_core.dart';

import 'cells.dart' show between;
import 'clock.dart';
import 'data.dart';
import 'engine.dart';
import 'online.dart';

/// A trip that is made on the same days of every week.
class Plan {
  const Plan(
    this.id,
    this.from,
    this.to,
    this.minute,
    this.days, {
    this.arrive = false,
    this.full = false,
    this.isOn = true,
    this.done = 0,
    this.takes,
  });

  factory Plan.fromJson(Map<String, dynamic> j) => Plan(
    j['id'] as int,
    PlaceRef.fromJson(j['from'] as Map<String, dynamic>),
    PlaceRef.fromJson(j['to'] as Map<String, dynamic>),
    j['minute'] as int,
    {for (final d in j['days'] as List<dynamic>) d as int},
    arrive: j['arrive'] == true,
    full: j['full'] == true,
    isOn: j['off'] != true,
    done: j['done'] as int? ?? 0,
    takes: j['takes'] as int?,
  );

  final int id;
  final PlaceRef from, to;

  /// Of the day, by the clock on the wall: the earliest departure, or with [arrive] the latest arrival.
  final int minute;
  final bool arrive;

  /// 1 is Monday.
  final Set<int> days;

  /// Everything is told as on any journey. Else only what goes wrong.
  final bool full;
  final bool isOn;

  /// The last day that is settled: the trip was followed, or left out.
  final int done;

  /// Seconds that it took the last time, from the time that was set or up to it.
  final int? takes;

  Plan copyWith({
    PlaceRef? from,
    PlaceRef? to,
    int? minute,
    Set<int>? days,
    bool? arrive,
    bool? full,
    bool? isOn,
    int? done,
    int? takes,
  }) => Plan(
    id,
    from ?? this.from,
    to ?? this.to,
    minute ?? this.minute,
    days ?? this.days,
    arrive: arrive ?? this.arrive,
    full: full ?? this.full,
    isOn: isOn ?? this.isOn,
    done: done ?? this.done,
    takes: takes ?? this.takes,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'from': from.toJson(),
    'to': to.toJson(),
    'minute': minute,
    'days': [...days]..sort(),
    if (arrive) 'arrive': true,
    if (full) 'full': true,
    if (!isOn) 'off': true,
    if (done > 0) 'done': done,
    'takes': ?takes,
  };

  int timeOn(int day) {
    final d = DateTime.fromMillisecondsSinceEpoch(day * 86400000, isUtc: true);
    return localTime(d.year, d.month, d.day, minute ~/ 60, minute % 60);
  }

  /// The next day of this trip. Null when it rests.
  int? next(int now) {
    if (!isOn) return null;
    final first = math.max(dayOf(now), done + 1);
    for (var d = first; d < first + 8; d++) {
      // The first of January 1970 was a Thursday.
      if (days.contains((d + 3) % 7 + 1) && timeOn(d) > now - (arrive ? 0 : 600)) return d;
    }
    return null;
  }

  Query query(int day, Filters filters) => Query(from, to, timeOn(day), filters, arrive: arrive);

  /// The way that fits best on [day]: the latest one that is there in time, or the first to be there.
  Journey? choose(int day, List<Journey> ways) {
    final time = timeOn(day), rides = ways.where((w) => w.rides.isNotEmpty);
    int order(Journey a, Journey b) => arrive
        ? (a.departure != b.departure ? b.departure - a.departure : a.arrival - b.arrival)
        : (a.arrival != b.arrival ? a.arrival - b.arrival : b.departure - a.departure);
    return ([...rides.where((w) => arrive ? w.arrival <= time : w.departure >= time - 60)]..sort(order)).firstOrNull;
  }

  /// See [takes].
  int lasts(int day, Journey way) => arrive ? timeOn(day) - way.departure : way.arrival - timeOn(day);
}

/// What a search for a plan has found. The [book] holds the trips of ways that came from the internet.
class Found {
  const Found(this.ways, [this.book]);

  final List<Journey> ways;
  final TripBook? book;
}

/// Looks on the phone, or on the internet. Null without an answer.
typedef Look = Future<Found?> Function(Query q);

/// Asks the internet for ways, in a form that can be followed.
Future<Found?> lookOnline(Online online, Query q) async {
  final answer = await online.get(
    planPath(q.from.lat, q.from.lon, q.to.lat, q.to.lon, q.time, arrive: q.arrive, options: q.filters.options),
  );
  if (answer == null) return null;
  final book = TripBook(q.time), found = readPlan(answer, q.from.name, q.to.name);
  for (final w in found) {
    book.addWay(w);
  }
  return Found([for (final w in found) ?book.bind(w)], book);
}

/// Whether the timetable on the phone knows everything between two places, see [AppModel.isInside].
bool isCovered(PlaceRef from, PlaceRef to, bool Function(double lat, double lon) hasAll) =>
    between(from.lat, from.lon, to.lat, to.lon).every((p) => hasAll(p.$1, p.$2));

/// A trip that lies ahead: a day of a [plan], or a journey that was chosen for [later].
class Due {
  const Due({this.plan, this.day = 0, this.later, this.way, this.book, this.isSilent = false, required this.start});

  final Plan? plan;
  final int day;
  final Followed? later;

  /// The way that is taken then. Null when there is none, or, [isSilent], when nobody answered.
  final Journey? way;
  final TripBook? book;
  final bool isSilent;

  /// When to set out, as far as that is known.
  final int start;

  /// From then on it is followed.
  int get watch => start - ahead;

  /// Long enough to leave earlier when something is wrong.
  static const ahead = 3600;
}

/// What lies ahead, the next first. Every plan comes with its next day.
Future<List<Due>> whatIsDue(List<Plan> plans, List<Followed> later, Filters filters, int now, Look look) async {
  final out = <Due>[
    for (final f in later)
      if (f.journey.departure > now - 600) Due(later: f, way: f.journey, start: f.journey.departure),
  ];
  for (final p in plans) {
    final day = p.next(now);
    if (day == null) continue;
    final time = p.timeOn(day), found = await look(p.query(day, filters));
    final way = found == null ? null : p.choose(day, found.ways);
    out.add(
      Due(
        plan: p,
        day: day,
        way: way,
        book: found?.book,
        isSilent: found == null,
        // How long it takes is not known yet: rather too early than too late.
        start: way?.departure ?? (p.arrive ? time - (p.takes ?? 3 * 3600) : time),
      ),
    );
  }
  return out..sort((a, b) => a.start - b.start);
}
