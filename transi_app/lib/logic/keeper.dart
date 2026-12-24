import 'dart:async';
import 'dart:math' as math;

import 'package:transit_core/transit_core.dart';
import 'package:watch/watch.dart';

import 'book_file.dart';
import 'cells.dart';
import 'clock.dart';
import 'data.dart';
import 'engine.dart';
import 'follower.dart';
import 'online.dart';
import 'packs.dart';
import 'plans.dart';
import 'told_file.dart';
import 'words.dart';

/// Keeps an eye on the journeys while the app is closed: follows the one under way, begins the next
/// one when its time comes, and lets the phone sleep in between. The service of Android asks it to
/// [look] every few seconds.
class Keeper {
  Keeper(
    this.store,
    this.info,
    this._region,
    this.cells,
    this.online, {
    required this.allowed,
    required this.tell,
    required this.stop,
    this.watch = const Watch(),
    this.colour = _grey,
  }) : books = BookFile.of(store),
       _told = ToldFile.of(store);

  final Store store;
  final RegionInfo info;
  final RegionData _region;
  final CellStore? cells;
  final Online online;
  final Watch watch;

  /// Whether the internet may be used at the moment.
  final Future<bool> Function() allowed;

  /// Sends the app what has changed.
  final void Function(Map<String, Object> news) tell;

  /// Ends the service: there is nothing to do before the alarm.
  final Future<void> Function() stop;

  /// The colour of a ride in the bar of the notification.
  final int Function(Shapes shapes, Ride ride) colour;
  static int _grey(Shapes _, Ride _) => 0xFF5B6770;

  final BookFile books;
  final ToldFile _told;
  RegionData? _data;
  Follower? follower;
  int _nextLook = 0;
  bool _busy = false, _isOver = false, _lateTold = false;

  /// When the last urgent notice has had its time.
  int? _urgentUntil;

  /// The ways that a button stands for.
  final _offers = <String, Journey>{};

  static const line = 7, _urgent = 1, _quiet = 2;

  /// Reads what is to be followed. What was known of the same journey stays.
  Future<void> load({bool read = true}) async {
    if (read) store.load();
    final f = store.followed, book = f?.isFar ?? false ? books.read() : null;
    final more = await cells?.following(f, info, _region.table) ?? const <CellBytes>[];
    final table = (_data = more.isEmpty ? _region : _region.join(more)).table, old = follower;
    final next = follower = f == null
        ? null
        : book != null
        ? Follower.far(book, online, f)
        : Follower(table, PlaceIndex(table), online, f);
    if (old != null && next != null) {
      next.takeOver(old);
      // The same plan: what was already told is not told again.
      if (next.isSameWay(old)) {
        next.policy = old.policy;
      } else {
        _lateTold = false;
        await _clear();
      }
    } else if (next?.way case final way?) {
      if (_told.read(way) case final told?) _takeUp(next!, told);
    }
    next?.policy
      ?..leaveAhead = store.notices.leaveAhead
      ..getOffAhead = store.notices.getOffAhead;
    _nextLook = 0;
    _due = null;
  }

  /// Goes on where the service was before it was started anew.
  void _takeUp(Follower f, Map<String, dynamic> told) {
    try {
      f.policy.restore(told['policy'] as Map<String, dynamic>);
      _lateTold = told['late'] as bool;
      _urgentUntil = told['urgentUntil'] as int?;
    } on Object {
      // Of another version: then it is told once more.
      f.policy = NoticePolicy(f.policy.options);
    }
  }

  void _remember(Follower f) {
    if (f.way case final way?) {
      _told.write(way, {'policy': f.policy.toJson(), 'late': _lateTold, 'urgentUntil': ?_urgentUntil});
    }
  }

  /// The app has changed the store.
  Future<void> reload() async {
    await load();
    await look();
  }

  /// The app has come back and wants to know what is known.
  void answer() {
    tell({'shared': store.shared});
    if (follower case final f? when f.fetched > 0) tell(f.pack());
  }

  /// The service ends.
  Future<void> close() async {
    _isOver = true;
    // Stopped by the traveller in the app, not by the system.
    if (follower != null && (store..load()).followed == null) await _clear();
    follower = null;
  }

  Future<void> look() async {
    if (_busy || _isOver || now() < _nextLook) return;
    _busy = true;
    try {
      online.allowed = await allowed();
      final waits = await _begin();
      final f = follower;
      if (f == null && waits) {
        _nextLook = now() + 120;
        return;
      }
      if (f == null) return await _rest();
      await f.refresh(now());
      if (f != follower) return;
      if (f.book case final book?) books.write(book);
      final s = f.check(now());
      if (s == null || s.finished) {
        return await _finish(s == null ? 'Рейсов этой поездки больше нет в расписании' : null);
      }
      // Long before the start the phone may sleep until it is woken.
      final rest = f.restUntil(s, now()), next = _watchAt;
      final wake = rest == null ? next : math.min(rest, next ?? rest);
      final sleeps = await watch.wakeAt(wake) && rest != null;
      await watch.hold(!sleeps);
      _nextLook = sleeps ? wake! : now() + f.pause(s, now()) - 5;
      await _notify(f, s);
      tell(f.pack());
    } finally {
      _busy = false;
    }
  }

  // What is told --------------------------------------------------------------------------

  Future<void> _notify(Follower f, TrackStatus s) async {
    _offers.removeWhere((_, w) => w.rides.isEmpty || w.rides.last.from.departure < now());
    final (title, text) = statusLine(f, s, now());
    final until = nextMoment(s, now());
    await watch.show(
      Note(
        line,
        'follow',
        'Слежение за поездкой',
        title,
        text,
        stays: true,
        until: until != null && until - now() < 5400 ? until : null,
        buttons: [
          if (s.broken) ?_offer(s.options.firstOrNull),
          ('stop', f.followed.plan != null && s.stage == Stage.before ? 'Сегодня не еду' : 'Закончить'),
        ],
        parts: _bar(f, s),
        at: (now() - _startOf(s)).clamp(0, 1 << 30),
      ),
    );
    if (_urgentUntil case final until? when now() > until) {
      await watch.cancel(_urgent);
      _urgentUntil = null;
    }
    for (final n in f.policy.decide(s, now: now(), trips: f.trips)) {
      if (!store.notices.tells(n.kind) || f.followed.isQuiet && !_isWrong(n.kind)) continue;
      if (noticeText(n) case (final title, final body)?) {
        final offer = n.kind == NoticeKind.broken ? _offer(n.ways.firstOrNull) : null;
        await _say(title, body, urgent: n.urgent, offer: offer);
        if (n.urgent) _urgentUntil = usefulUntil(n.kind, s, now());
      }
    }
    await _checkGoal(f, s);
    if (f == follower) _remember(f);
  }

  static bool _isWrong(NoticeKind k) =>
      const {NoticeKind.broken, NoticeKind.tight, NoticeKind.track, NoticeKind.recovered}.contains(k);

  /// The plan holds, but not in time for what the traveller has set.
  Future<void> _checkGoal(Follower f, TrackStatus s) async {
    final by = f.followed.by;
    if (by == null || _lateTold || s.broken || s.stage != Stage.before || s.arrival < by + 120) return;
    _lateTold = true;
    Journey? way;
    if (f.book == null) {
      final all = Engine(_data!).search(Query(f.followed.from, f.followed.to, by, f.followed.filters, arrive: true));
      way = all.where((w) => w.departure > now() + 60 && w.rides.isNotEmpty).lastOrNull;
    }
    await _say(
      'К ${clock(by)} не успеть: на месте в ${clock(s.arrival)}',
      way == null ? 'Более раннего пути нет.' : 'Успеть можно так: ${ridesText(way)}.',
      urgent: true,
      offer: _offer(way),
    );
  }

  (String, String)? _offer(Journey? way) {
    if (way == null || way.rides.isEmpty) return null;
    final key = 'way ${way.rides.map((r) => '${r.run}.${r.board}.${r.alight}').join(' ')}';
    _offers[key] = way;
    return (key, 'Ехать запасным путём');
  }

  Future<void> _say(String title, String text, {required bool urgent, (String, String)? offer}) => watch.show(
    Note(
      urgent ? _urgent : _quiet,
      urgent ? 'urgent' : 'quiet',
      urgent ? 'Важное в поездке' : 'Изменения в поездке',
      title,
      text,
      rings: urgent,
      buttons: [?offer],
    ),
  );

  static int _startOf(TrackStatus s) =>
      s.rides.isEmpty ? s.journey.departure : s.rides.first.departure - s.journey.walkTo(0);

  /// The way as it is made: on foot, in each ride, and what lies between them.
  List<(int, int)> _bar(Follower f, TrackStatus s) {
    const foot = 0xFFB4BDC4;
    final out = <(int, int)>[], shapes = _data!.shapes;
    var at = _startOf(s);
    void add(int until, int colour) {
      if (until <= at) return;
      out.add((until - at, colour));
      at = until;
    }

    for (final r in s.rides) {
      add(r.departure, foot);
      add(r.arrival, colour(shapes, r.ride));
    }
    add(s.arrival, foot);
    return out;
  }

  /// Takes away what was told about a journey that nobody follows any more.
  Future<void> _clear() async {
    _told.drop();
    _urgentUntil = null;
    _offers.clear();
    await watch.cancel(_urgent);
    await watch.cancel(_quiet);
  }

  /// A button of a notification was pressed.
  Future<void> press(String id) async {
    final f = follower;
    if (f == null) return;
    if (id == 'stop') return _finish();
    final way = _offers[id];
    if (way == null) return;
    store
      ..load()
      ..followed = f.followed.change(way);
    _keep();
    await _clear();
    await load(read: false);
    await look();
  }

  void _keep() {
    store.save();
    tell({'shared': store.shared});
  }

  Future<void> _finish([String? why]) async {
    await _clear();
    if (why != null) await _say('Слежение остановлено', why, urgent: false);
    store
      ..load()
      ..followed = null;
    follower = null;
    books.drop();
    _keep();
    _due = null;
    _nextLook = 0;
    // Another one may have its time already.
    if (!await _begin() && follower == null) await _rest();
  }

  Future<void> _rest() async {
    await watch.wakeAt(_watchAt);
    _isOver = true;
    await stop();
  }

  // What comes next -----------------------------------------------------------------------

  List<Due>? _due;
  int _dueAt = 0;
  int? _watchAt;

  Future<List<Due>> _ahead() async {
    if (_due == null || now() - _dueAt > 1800) {
      _dueAt = now();
      _due = await whatIsDue(store.plans, store.later, store.filters, now(), _look);
    }
    // One without a way that is known yet is asked for again soon.
    _watchAt = _due!.where((d) => d.watch > now()).map((d) => d.watch).firstOrNull;
    return _due!;
  }

  /// Looks on the phone where it has everything, else on the internet.
  Future<Found?> _look(Query q) async {
    final near = distance(q.from.lat, q.from.lon, q.to.lat, q.to.lon) < 70000;
    final wanted = {
      for (final (lat, lon) in near ? between(q.from.lat, q.from.lon, q.to.lat, q.to.lon) : const <(double, double)>[])
        if (!info.hasAll(lat, lon)) cellAt(lat, lon),
    };
    final got = <CellBytes>[for (final c in wanted) ?await cells?.load(c)];
    final here = {for (final c in got) c.at};
    final covered = isCovered(
      q.from,
      q.to,
      (lat, lon) => (info.contains(lat, lon) || here.contains(cellAt(lat, lon))) && isInGermany(lat, lon),
    );
    if (covered) return Found(Engine(got.isEmpty ? _region : _region.join(got)).search(q));
    return lookOnline(online, q);
  }

  /// Begins to follow the next one when it is time. True when it did, or when it has to try again soon
  /// because the internet did not answer.
  Future<bool> _begin() async {
    final own = follower?.journey, d = (await _ahead()).firstOrNull;
    if (d == null || d.watch > now()) return false;
    // Who is under way does nothing else, and what starts first comes first.
    if (own != null && (own.departure <= d.start || follower!.check(now())?.stage != Stage.before)) return false;
    if (d.isSilent) {
      // Again in a few minutes, as long as it makes sense.
      _due = null;
      return true;
    }
    store.load();
    final plan = d.plan, way = d.way;
    if (plan != null) {
      final takes = way == null ? null : plan.lasts(d.day, way);
      store.plans = [for (final p in store.plans) p.id == plan.id ? p.copyWith(done: d.day, takes: takes) : p];
      if (way == null) {
        await _say(
          'Сегодня не нашёлся путь: ${shortName(plan.to.name)}',
          'От ${shortName(plan.from.name)} ${plan.arrive ? 'к' : 'в'} ${clock(plan.timeOn(d.day))} ничего не едет.',
          urgent: true,
        );
        _due = null;
        _keep();
        return false;
      }
      if (takes! > (plan.takes ?? takes) + 480) {
        await _say(
          'Сегодня дольше: ${minutes(takes)} вместо ${minutes(plan.takes!)}',
          '${ridesText(way)}. На месте в ${clock(way.arrival)}.',
          urgent: true,
        );
      }
    }
    // Only one journey can be followed: the one that starts later waits.
    final old = store.followed;
    store.later = [
      for (final f in store.later)
        if (!identical(f, d.later) && f.journey.departure != d.later?.journey.departure) f,
      if (own != null) ?old,
    ];
    if (own != null && old != null && old.isFar) books.moveTo(books.later(old));
    final next = d.later;
    if (next != null) {
      if (next.isFar) books.later(next).moveTo(books);
      store.followed = next;
    } else {
      if (d.book != null) books.write(d.book!, anew: true);
      store.followed = Followed(
        way!,
        plan!.from,
        plan.to,
        store.filters,
        isFar: d.book != null,
        plan: plan.id,
        by: plan.arrive ? plan.timeOn(d.day) : null,
        isQuiet: !plan.full,
      );
    }
    _keep();
    await load(read: false);
    return true;
  }
}
