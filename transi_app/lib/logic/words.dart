import 'dart:math' as math;

import 'package:transit_core/transit_core.dart';

import 'clock.dart';
import 'data.dart';
import 'follower.dart';
import 'news.dart';

/// All sentences that both the screens and the notifications say.

String minutes(int seconds) {
  final m = (seconds / 60).floor();
  if (m < 60) return '$m мин';
  return m % 60 == 0 ? '${m ~/ 60} ч' : '${m ~/ 60} ч ${m % 60} мин';
}

/// How long it is from one time to the other as both are printed, without their seconds.
String lasting(int from, int to) => minutes((to ~/ 60 - from ~/ 60) * 60);

/// What a card says about the changes of a journey.
enum SpareNote { walk, direct, enough, wait, tight }

(SpareNote, String) spareNote(Journey j) {
  if (j.rides.isEmpty) return (SpareNote.walk, 'Пешком');
  if (j.transfers == 0) return (SpareNote.direct, 'Без пересадок');
  final all = [for (var i = 1; i < j.rides.length; i++) (j.spareBefore(i), j.staysBefore(i).isNotEmpty)];
  final least = all.map((c) => c.$1).reduce(math.min), tight = all.where((c) => c.$1 < tightSpare).length;
  if (tight > 1) return (SpareNote.tight, '${transfersText(tight)} впритык');
  final spare = least < 60 ? 'Запаса нет' : 'Запас ${all.length > 1 && tight == 0 ? 'от ' : ''}${minutes(least)}';
  if (tight == 1) return (SpareNote.tight, spare);
  // A pause is what the traveller wanted, not a wait.
  final longest = all.fold(0, (a, c) => c.$2 ? a : math.max(a, c.$1));
  return longest >= longWait ? (SpareNote.wait, 'Ждать ${minutes(longest)}') : (SpareNote.enough, spare);
}

/// From this many seconds to spare on a change is one where the traveller sits and waits.
const longWait = 900;

/// "800 м", "3 км"
String kilometres(double metres) => metres < 950 ? '${(metres / 100).ceil() * 100} м' : '${(metres / 1000).round()} км';

/// "сейчас", "через 5 мин", or nothing when it has left.
String until(int time, int now) {
  final left = time - now;
  if (left < -30) return 'ушёл';
  return left < 60 ? 'сейчас' : 'через ${minutes(left)}';
}

String delayText(int seconds, {required bool live}) {
  if (!live) return 'по расписанию';
  final m = (seconds / 60).round();
  if (m == 0) return 'вовремя';
  return m > 0 ? 'опаздывает на $m мин' : 'раньше на ${-m} мин';
}

String transfersText(int n) => switch (n) {
  0 => 'без пересадок',
  1 => '1 пересадка',
  < 5 => '$n пересадки',
  _ => '$n пересадок',
};

/// "1 пересадка, 1 пауза". Where the traveller wants to stay for a while, it is no change.
String changesText(Journey j) {
  final pauses = [for (var i = 1; i < j.rides.length; i++) j.staysBefore(i).length].where((n) => n > 0).length;
  final changes = j.transfers - pauses;
  return [
    if (changes > 0 || pauses == 0) transfersText(changes),
    if (pauses > 0) pauses == 1 ? '1 пауза' : (pauses < 5 ? '$pauses паузы' : '$pauses пауз'),
  ].join(', ');
}

/// Without the name of the city, which every stop there carries.
String shortName(String full) {
  // Some sources name the town twice: "Pforzheim Turnplatz,Pforzheim".
  final name = full.replaceFirstMapped(RegExp(r'^(\S+) (.+?), ?\1$'), (m) => '${m[1]} ${m[2]}');
  for (final (before, after) in [?_city, ?_beyond]) {
    final s = name.replaceFirst(before, '').replaceFirst(after, '');
    // "Hbf" alone says too little: a station keeps the name of its town.
    if (s != name && s.isNotEmpty) return _station.hasMatch(s) ? name : s;
  }
  return name;
}

final _station = RegExp(r'^(Hbf|Hauptbahnhof|Hauptbf|Bahnhof|Bf)(?![A-Za-zÄÖÜäöüß])');

/// Learns from the stops of a town beyond the region how their names carry it: "Berlin, Frobenstr."
/// and "Alexanderstr. (Berlin)".
void learnTown(Iterable<String> stops) {
  final all = stops.toList(), often = <String, int>{};
  final town = RegExp(r'^([A-ZÄÖÜ][^ ,()]+),? (?=[A-ZÄÖÜ0-9])|\(([A-ZÄÖÜ][^()]+)\)$');
  for (final s in all) {
    if (town.firstMatch(s) case final m?) often.update(m[1] ?? m[2]!, (n) => n + 1, ifAbsent: () => 1);
  }
  final found = {
    for (final MapEntry(:key, :value) in often.entries)
      if (value >= 8 && value * 4 > all.length) key,
  };
  if (_learnt.containsAll(found)) return;
  final any = (_learnt..addAll(found)).map(RegExp.escape).join('|');
  _beyond = (RegExp('^($any),? +(?=[A-ZÄÖÜ0-9])'), RegExp('(, ($any)| \\(($any)\\))\$'));
}

final _learnt = <String>{};
(RegExp, RegExp)? _beyond;

/// Says how the stops of the city begin, such as "Karlsruhe" and "KA".
set cityNames(List<String> names) {
  final any = names.map(RegExp.escape).join('|');
  _city = names.isEmpty ? null : (RegExp('^($any)[ -]+(?=[A-ZÄÖÜ])'), RegExp(', ($any)\$'));
}

(RegExp, RegExp)? _city;

/// "2 остановки"
String stopsText(int n) => switch (n % 100) {
  11 || 12 || 13 || 14 => '$n остановок',
  _ => switch (n % 10) {
    1 => '$n остановка',
    2 || 3 || 4 => '$n остановки',
    _ => '$n остановок',
  },
};

/// "+4 мин", as short as a delay can be said.
String delaySign(int seconds) {
  final m = (seconds / 60).round();
  return m == 0 ? 'вовремя' : (m > 0 ? '+$m мин' : '−${-m} мин');
}

String modeName(Mode m) => switch (m) {
  Mode.tram => 'Трамвай',
  Mode.subway => 'Метро',
  Mode.suburban => 'S-Bahn',
  Mode.regional => 'RE и RB',
  Mode.longDistance => 'ICE и IC',
  Mode.bus => 'Автобус',
  Mode.ferry => 'Паром',
  Mode.other => 'Другое',
};

String groupName(ModeGroup g) => switch (g) {
  ModeGroup.city => 'ЛРТ',
  ModeGroup.bus => 'Автобус',
  ModeGroup.regional => 'RE и RB',
  ModeGroup.longDistance => 'ICE и IC',
  ModeGroup.rest => 'Остальное',
};

String dayText(int time, int now) {
  final days = dayOf(time) - dayOf(now);
  if (days == 0) return 'сегодня';
  if (days == 1) return 'завтра';
  final d = DateTime.fromMillisecondsSinceEpoch((time + localOffset(time)) * 1000, isUtc: true);
  const week = ['пн', 'вт', 'ср', 'чт', 'пт', 'сб', 'вс'];
  return '${week[d.weekday - 1]}, ${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';
}

String sizeText(int bytes) => bytes < 1 << 20
    ? '${(bytes / 1024).round()} КБ'
    : '${(bytes / 1048576).toStringAsFixed(1).replaceAll('.', ',')} МБ';

/// When works are, as far as that is known.
String noticeDays(WorkNotice n, int now) {
  final today = dayOf(now), year = DateTime.fromMillisecondsSinceEpoch(today * 86400000, isUtc: true).year;
  String name(int day) {
    final d = DateTime.fromMillisecondsSinceEpoch(day * 86400000, isUtc: true);
    return '${'${d.day}'.padLeft(2, '0')}.${'${d.month}'.padLeft(2, '0')}${d.year == year ? '' : '.${d.year}'}';
  }

  return switch ((n.from, n.to)) {
    (final a?, final b?) when a == b => a == today ? 'сегодня' : name(a),
    (final a?, final b?) => 'с ${name(a)} по ${name(b)}',
    (final a?, null) => 'с ${name(a)}',
    (null, final b?) => 'по ${name(b)}',
    _ => '',
  };
}

/// The line that stays among the notifications: a title and what comes next.
(String, String) statusLine(Follower f, TrackStatus s, int now) {
  final goal = shortName(f.followed.to.name);
  String track(int ride, {required bool leaving}) {
    final r = s.rides[ride].ride, t = f.trips[r.run]?.tracks[leaving ? r.board : r.alight];
    return t == null ? '' : ', путь ${t.$1}';
  }

  if (s.rides.isEmpty) return ('Пешком до $goal', 'На месте в ${clock(s.arrival)}');
  if (s.finished) return ('Вы на месте: $goal', 'Слежение закончено');
  if (s.broken) {
    return (
      brokenTitle(s),
      s.options.isEmpty
          ? 'Других вариантов пока нет'
          : 'Есть другой путь, на месте в ${clock(s.options.first.arrival)}',
    );
  }
  final r = s.rides[s.current], line = r.ride.line, there = 'на месте в ${clock(s.arrival)}';
  final change = s.changes.firstOrNull;
  if (s.stage == Stage.aboard) {
    final off = shortName(r.ride.to.name);
    return (
      '$line: выйти в ${clock(r.arrival)}, $off${track(s.current, leaving: false)}',
      change == null
          ? '${_first(delayText(r.arrivalDelay, live: r.live))}, $there'
          : '${pauseText(change)}Дальше ${s.rides[change.index + 1].ride.line} в ${clock(change.departure)}${track(change.index + 1, leaving: true)}, ${spareText(change)}. ${_first(there)}',
    );
  }
  if (s.current >= s.rides.length - 1 && now >= s.rides.last.arrival) return ('Пешком до $goal', _first(there));
  // This line may stand there for hours without a change, so it never says how long until then.
  final run = '$line в ${clock(r.departure)}${track(s.current, leaving: true)}', stop = shortName(r.ride.from.name);
  final day = r.departure - now >= 5400 ? '${_first(dayText(r.departure, now))}. ' : '';
  final walk = s.stage == Stage.before ? s.journey.walkTo(s.current) : 0, go = r.departure - walk;
  final about = '${_first(delayText(r.departureDelay, live: r.live))}. ${_first(there)}';
  return walk >= 60 && now < go ? ('Выйти в ${clock(go)}: $run', '$day$stop. $about') : ('$run, $stop', '$day$about');
}

/// When the traveller has to do something next, or is there. Null when the plan does not hold.
int? nextMoment(TrackStatus s, int now) {
  if (s.finished || s.broken) return null;
  if (s.rides.isEmpty) return s.arrival;
  final r = s.rides[s.current];
  if (s.stage == Stage.aboard) return r.arrival;
  final go = r.departure - (s.stage == Stage.before ? s.journey.walkTo(s.current) : 0);
  return [go, r.departure, s.arrival].where((t) => t > now).firstOrNull;
}

/// "S1 в 07:31, затем 2 в 07:50".
String ridesText(Journey j) => j.rides.map((r) => '${r.line} в ${clock(r.from.departure)}').join(', затем ');

/// What the traveller does next, as short as can be: a lead, the deed, and how long until then.
({String lead, String deed, String left}) nextStep(Follower f, TrackStatus s, int now) {
  final goal = shortName(f.followed.to.name);
  String left(int time) => time - now < 60 ? 'сейчас' : (time - now < 3600 ? minutes(time - now) : clock(time));
  String track(RideStatus r, int at) => switch (f.trips[r.ride.run]?.tracks[at]) {
    null => '',
    (final now, _) => ', путь $now',
  };
  if (s.finished) return (lead: 'Поездка закончена', deed: 'Вы на месте', left: '');
  if (s.broken) return (lead: 'План изменился', deed: brokenTitle(s), left: '');
  if (s.rides.isEmpty) return (lead: 'На месте в ${clock(s.arrival)}', deed: 'Пешком до $goal', left: left(s.arrival));
  final r = s.rides[s.current];
  if (s.stage == Stage.aboard) {
    return (
      lead: '${r.ride.line}, ${delayText(r.arrivalDelay, live: r.live)}',
      deed: 'Выйти: ${shortName(r.ride.to.name)}${track(r, r.ride.alight)}',
      left: left(r.arrival),
    );
  }
  if (s.current >= s.rides.length - 1 && now >= s.rides.last.arrival) {
    return (lead: 'На месте в ${clock(s.arrival)}', deed: 'Пешком до $goal', left: left(s.arrival));
  }
  final pause = s.journey.staysBefore(s.current).lastOrNull;
  final walk = s.stage == Stage.before || pause != null ? s.journey.walkTo(s.current) : 0;
  if (pause != null && now < r.departure - walk - 60) {
    return (
      lead: 'Дальше ${r.ride.line} в ${clock(r.departure)}${track(r, r.ride.board)}',
      deed: 'Пауза до ${clock(r.departure - walk)}: ${shortName(pause.place)}',
      left: left(r.departure - walk),
    );
  }
  if (walk >= 60 && now < r.departure - walk) {
    return (
      lead: '${r.ride.line} в ${clock(r.departure)}${track(r, r.ride.board)}',
      deed: 'Выйти к ${shortName(r.ride.from.name)}',
      left: left(r.departure - walk),
    );
  }
  return (
    lead: '${shortName(r.ride.from.name)}, ${delayText(r.departureDelay, live: r.live)}',
    deed: '${r.ride.line} в ${clock(r.departure)}${track(r, r.ride.board)}',
    left: left(r.departure),
  );
}

/// "Пауза 40 мин. ", or nothing where the traveller only changes.
String pauseText(ChangeStatus c) => c.stays.isEmpty ? '' : 'Пауза ${minutes(pauseOf(c))}. ';

/// How long the pause gets as things stand, in seconds.
int pauseOf(ChangeStatus c) => c.stays.fold(0, (sum, s) => sum + s.seconds) + (c.spare < 0 ? 0 : c.spare);

String spareText(ChangeStatus c) {
  final m = (c.spare / 60).floor();
  return m < 0 ? 'не хватает ${minutes(-c.spare + 59)}' : (m == 0 ? 'запаса нет' : 'запас $m мин');
}

String brokenTitle(TrackStatus s) {
  final off = s.rides.where((r) => r.cancelled).firstOrNull;
  if (off != null) return '${off.ride.line} в ${clock(off.ride.from.departure)} отменён';
  final c = s.changes.where((c) => c.risk == Risk.broken).firstOrNull;
  if (c == null) return '${s.rides[s.current].ride.line} уже ушёл';
  if (c.stays.firstOrNull case final stay?) return 'Не успеть после паузы: ${shortName(stay.place)}';
  return 'Пересадка сорвётся: ${shortName(s.rides[c.index].ride.to.name)}';
}

/// A title and a text, or null when the notice only changes the screen.
(String, String)? noticeText(Notice n) {
  final way = n.ways.firstOrNull;
  final r = n.ride, track = n.platform == null ? '' : ', путь ${n.platform}';
  return switch (n.kind) {
    NoticeKind.leave => (
      'Выходите в ${clock(r!.departure - n.status.journey.walkTo(n.status.current))}: ${r.ride.line} в ${clock(r.departure)}$track',
      '${shortName(r.ride.from.name)}, ${delayText(r.departureDelay, live: r.live)}.',
    ),
    NoticeKind.getOff => ('Скоро выходить: ${shortName(r!.ride.to.name)}', _afterGettingOff(n.status, r, track)),
    NoticeKind.track => (
      '${r!.ride.line} отправится с пути ${n.platform}',
      '${shortName(r.ride.from.name)}, в ${clock(r.departure)}.',
    ),
    NoticeKind.broken => (
      brokenTitle(n.status),
      way == null
          ? 'Других вариантов на ближайшие часы нет.'
          : 'Можно так: ${ridesText(way)}. На месте в ${clock(way.arrival)}.',
    ),
    NoticeKind.tight => (
      '${n.change!.stays.isEmpty ? 'Пересадка' : 'Пауза'} впритык: ${spareText(n.change!)}',
      way == null ? 'Запасного варианта нет.' : 'Если не успеть: ${ridesText(way)}, на месте в ${clock(way.arrival)}.',
    ),
    NoticeKind.recovered => ('План снова держится', 'На месте в ${clock(n.status.arrival)}.'),
    NoticeKind.faster => ('Есть путь быстрее', '${_first(ridesText(way!))}. На месте в ${clock(way.arrival)}.'),
    NoticeKind.timetableOnly || NoticeKind.liveAgain => null,
  };
}

String _afterGettingOff(TrackStatus s, RideStatus r, String track) {
  final next = s.rides.indexOf(r) + 1, there = 'Прибытие в ${clock(r.arrival)}$track.';
  if (next >= s.rides.length) return there;
  if (s.journey.staysBefore(next).firstOrNull case final stay?) {
    return '$there Там пауза: ${shortName(stay.place)}. Потом ${s.rides[next].ride.line} в ${clock(s.rides[next].departure)}.';
  }
  return '$there Дальше ${s.rides[next].ride.line} в ${clock(s.rides[next].departure)}.';
}

String _first(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
