import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/app_model.dart';
import '../../logic/chain.dart';
import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/engine.dart';
import '../../logic/plans.dart';
import '../../logic/words.dart';
import '../about_page.dart';
import '../filters_sheet.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../plan_sheet.dart';
import '../shell.dart';
import '../theme.dart';
import '../time_sheet.dart';
import '../way_card.dart';

/// What becomes of the places that are chosen, when a trip is added to the list.
enum Keep { trip, plan }

/// The ways from one place to another, on one scale of time. Without a goal it offers the
/// usual ones.
class WaysPanel extends StatefulWidget {
  const WaysPanel(this.from, this.to, {this.time, this.arrive = false, this.keep, this.isOpen = false, super.key});

  /// Null stands for the present place, unless [isOpen], and for a goal that is not chosen yet.
  final PlaceRef? from, to;

  /// The start is not chosen yet.
  final bool isOpen;

  /// The start of the search. Null is now.
  final int? time;

  /// [time] is the latest arrival.
  final bool arrive;

  /// The panel was opened to add a trip.
  final Keep? keep;

  @override
  State<WaysPanel> createState() => _WaysPanelState();
}

class _WaysPanelState extends State<WaysPanel> {
  late PlaceRef? _from = widget.from, _to = widget.to;

  /// Without [_from] the start is the present place. Only the traveller says so.
  late bool _mine = !widget.isOpen;
  bool get _isOpen => _from == null && !_mine;

  /// What the calendar chose. Null is now.
  late int? _time = widget.time;
  late bool _arrive = widget.arrive;

  /// The phone did not say where it is.
  bool _lost = false;

  List<Journey>? _ways;

  /// What stays in sight when the panel is pulled down.
  final _head = GlobalKey();

  /// What was found online, by its way: there the region on the phone does not reach.
  final _far = Map<Journey, OnlineJourney>.identity();

  /// When that was.
  int _foundAt = 0;

  /// The internet was needed and did not answer.
  bool _silent = false;

  /// The best way without any filter, when it is clearly faster.
  Journey? _free;
  Object _asked = Object();
  Filters? _with;
  int _liveOf = -1;
  bool _seen = false;

  /// What the ways on the screen answer.
  Query? _query;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final m = ModelScope.of(context), seen = TickerMode.valuesOf(context).enabled, back = seen && !_seen;
    _seen = seen;
    // Under another panel it can wait.
    if (!seen) return;
    final old = back && _time == null && _query != null && now() - _query!.time > 300;
    // Delays of the region say nothing about ways beyond it.
    final delays = _liveOf != m.region.time && _far.isEmpty && !_silent;
    if (_with != m.filters || delays || old) {
      if (_with != m.filters) _ways = null;
      _with = m.filters;
      _liveOf = m.region.time;
      unawaited(_search());
    }
  }

  static String _key(Journey j) => j.rides.map((r) => r.run < 0 ? '${r.line} ${r.from.departure}' : r.run).join(',');

  /// Looks on the phone, and online too where the timetable on the phone has not everything.
  /// Null when nothing was found because the internet did not answer.
  Future<List<Journey>?> _look(Query q) async {
    final m = ModelScope.read(context);
    await m.reachWay(q.from, q.to);
    final own = m.covers(q.from, q.to) ? await m.search(q) : const <Journey>[];
    if (m.isInside(q.from, q.to)) return own;
    final found = await m.farWays(q);
    if (found == null) return own.isEmpty ? null : own;
    // The same way from the phone is worth more: it can be followed.
    String times(Journey j) => j.rides.map((r) => r.from.departure).join(',');
    _foundAt = now();
    final had = {for (final w in own) times(w)}, all = [...own];
    for (final f in found) {
      if (!had.add(times(f.way))) continue;
      _far[f.way] = f;
      all.add(f.way);
    }
    bool beats(Journey a, Journey b) =>
        a.departure >= b.departure &&
        a.arrival <= b.arrival &&
        a.transfers <= b.transfers &&
        (a.departure > b.departure || a.arrival < b.arrival);
    return [
      for (final w in all)
        if (!all.any((other) => beats(other, w))) w,
    ]..sort((a, b) => a.departure != b.departure ? a.departure - b.departure : a.arrival - b.arrival);
  }

  Future<void> _search() async {
    final mine = _asked = Object(), m = ModelScope.read(context), to = _to;
    if (to == null || _isOpen) return;
    bool stale() => !mounted || !identical(mine, _asked);
    // Only now it matters where the traveller is.
    final from = _from ?? m.here ?? await m.locateMe();
    if (stale()) return;
    if (from == null) return setState(() => _lost = true);
    // The search would find a ride away and back.
    if (_isSame(m)) return setState(() => _ways = const []);
    final q = _query = Query(from, to, _time ?? now(), m.filters, arrive: _arrive);
    final ways = await _look(q);
    if (stale()) return;
    setState(() {
      _ways = ways ?? const [];
      _silent = ways == null;
      _lost = false;
      _free = null;
    });
    if (ways == null || !m.isInside(from, to)) return;
    // What the filters cost. With a time of arrival the soonest way says nothing about that.
    if (stale() || q.filters.count == 0 || q.arrive) return;
    final free = await m.search(q.copyWith(filters: q.filters.cleared()));
    if (stale() || free.isEmpty) return;
    int soonest(List<Journey> all) => all.fold(1 << 40, (a, w) => w.arrival < a ? w.arrival : a);
    if (ways.isEmpty || soonest(free) <= soonest(ways) - 180) {
      setState(() => _free = free.firstWhere((w) => w.arrival == soonest(free)));
    }
  }

  Future<void> _more({required bool later}) async {
    final ways = _ways!, mine = _asked;
    final q = later
        ? _query!.copyWith(time: ways.last.departure + 60, arrive: false)
        : _query!.copyWith(time: ways.first.arrival - 60, arrive: true);
    final more = await _look(q);
    if (!mounted || !identical(mine, _asked)) return;
    if (more == null) return Shell.of(context).say('Интернет не ответил');
    if (more.isEmpty) return Shell.of(context).say(later ? 'Позже ничего нет' : 'Раньше ничего нет');
    final had = {for (final w in ways) _key(w)};
    final fresh = [
      for (final w in more)
        if (had.add(_key(w))) w,
    ];
    setState(() => _ways = later ? [...ways, ...fresh] : [...fresh, ...ways]);
  }

  void _open(Journey way, ShellState shell) {
    final far = _far[way], q = _query!;
    if (far == null) return shell.push(JourneyView(way, q.from, q.to));
    // The other ways come along: they are what is left when this one fails at its start.
    final book = TripBook(way.departure);
    _far.values.where((w) => (w.way.departure - way.departure).abs() < 7200).forEach((w) => book.addWay(w, _foundAt));
    final own = book.bind(far);
    own == null ? shell.say('Эту поездку не удалось открыть') : shell.push(JourneyView(own, q.from, q.to, book: book));
  }

  void _change(VoidCallback what) {
    // A new question: the answer should be seen.
    Shell.of(context).unfold(context);
    setState(() {
      what();
      _ways = null;
      _far.clear();
      _silent = _lost = false;
      _free = null;
    });
    unawaited(_search());
  }

  Future<void> _pick({required bool goal}) async {
    final p = await open<PlaceRef>(context, PickerPage(hint: goal ? 'Куда: остановка' : 'Откуда: остановка'));
    if (p == null || !mounted) return;
    if (goal) return _goTo(_from, p);
    p == ModelScope.read(context).here ? _fromMe() : _change(() => _from = p);
  }

  void _fromMe() => _change(() {
    _from = null;
    _mine = true;
  });

  Future<void> _pickTime() async {
    final chosen = await showModalBottomSheet<(int?, bool)>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => TimeSheet(_time ?? now(), _arrive),
    );
    if (chosen == null || !mounted) return;
    _change(() {
      _time = chosen.$1;
      _arrive = chosen.$1 != null && chosen.$2;
    });
  }

  /// The start of the section stays as it is; the ways come on top of it.
  void _goTo(PlaceRef? from, PlaceRef to) {
    final shell = Shell.of(context);
    if (shell.isRoot(context)) return shell.push(WaysView(from, to, time: _time, arrive: _arrive, isOpen: _isOpen));
    _change(() {
      _from = from;
      _to = to;
    });
  }

  /// With a stop on the way the trip has parts, and those have a panel of their own.
  Future<void> _construct() async {
    final shell = Shell.of(context);
    final to = _to ?? await open<PlaceRef>(context, const PickerPage(hint: 'Куда: остановка'));
    if (to == null || !mounted) return;
    final stop = await open<PlaceRef>(context, const PickerPage(hint: 'Остановка по пути', here: false));
    if (stop == null || !mounted) return;
    final from = _isOpen
        ? await open<PlaceRef>(context, const PickerPage(hint: 'Откуда: остановка'))
        : _from ?? ModelScope.read(context).here ?? await shell.here();
    if (from == null || !mounted) return;
    shell.push(ChainView(Draft([from, stop, to], time: _time, arrive: _arrive)));
  }

  Future<void> _swap() async {
    if (_isOpen) {
      return _change(() {
        _from = _to;
        _to = null;
      });
    }
    // The present place becomes the goal: then it has to be known.
    final here = _from ?? ModelScope.read(context).here ?? await Shell.of(context).here();
    if (here == null || !mounted) return;
    _change(() {
      _from = _to;
      _to = here;
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), root = shell.isRoot(context);
    final from = _from, to = _to;
    final keep = widget.keep, trip = _toKeep(m), saved = trip != null && m.isSaved(trip);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _head.currentContext != null) shell.foldAt(context, 26 + _head.currentContext!.size!.height);
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Column(
          key: _head,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // The start of the section has nothing to say up there.
            if (!root) ...[
              Row(
                children: [
                  IconButton(
                    tooltip: 'Назад',
                    icon: const Icon(Icons.arrow_back, color: Hue.accent),
                    onPressed: shell.back,
                  ),
                  if (keep != null)
                    Expanded(
                      child: Text(
                        keep == Keep.trip ? 'Новый маршрут' : 'Новая поездка по дням',
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                    )
                  else ...[
                    const Spacer(),
                    if (to != null)
                      IconButton(
                        tooltip: saved ? 'Убрать из моих поездок' : 'Добавить в мои поездки',
                        icon: Icon(saved ? Icons.star : Icons.star_border, color: Hue.accent),
                        onPressed: trip == null
                            ? null
                            : () {
                                m.toggleSaved(trip);
                                // Which stop stands for the present place is not seen here.
                                if (!saved) _sayStop(trip);
                              },
                      ),
                  ],
                ],
              ),
              const SizedBox(height: 4),
            ],
            _FromTo(
              from: _isOpen ? null : (from == null ? 'Моё место' : m.titleOf(from)),
              to: to == null ? null : m.titleOf(to),
              onFrom: () => _pick(goal: false),
              onTo: () => _pick(goal: true),
              onSwap: to == null ? null : _swap,
            ),
            const SizedBox(height: 10),
            if (keep == null || to != null) ...[
              Row(
                children: [
                  Expanded(
                    child: keep != null
                        ? _keepButton(m, keep, trip, saved: saved)
                        : Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton(onPressed: _construct, child: const Text('Конструктор')),
                          ),
                  ),
                  const SizedBox(width: 8),
                  // A trip that is added has no time of its own: there the filters stand alone.
                  if (keep != null) const FilterButton() else _TimeAndFilters(_time, _arrive, onTime: _pickTime),
                ],
              ),
              const SizedBox(height: 10),
            ],
          ],
        ),
        if (to == null) ..._usual(m) else ..._found(m, shell),
      ],
    );
  }

  /// Which stop stands for the present place is not seen here.
  void _sayStop(SavedTrip trip) {
    if (trip.from == _from && trip.to == _to) return;
    final m = ModelScope.read(context);
    Shell.of(context).say('Сохранено: ${m.titleOf(trip.from)} – ${m.titleOf(trip.to)}');
  }

  /// Adds what is chosen above and leads back to the list.
  Widget _keepButton(AppModel m, Keep keep, SavedTrip? trip, {required bool saved}) {
    if (keep == Keep.plan) {
      return FilledButton(
        onPressed: _isOpen || _isSame(m) ? null : _keepPlan,
        child: const Text('Выбрать дни и время'),
      );
    }
    return FilledButton(
      onPressed: trip == null || saved
          ? null
          : () {
              m.toggleSaved(trip);
              _sayStop(trip);
              Shell.of(context).back();
            },
      child: Text(saved ? 'Уже в избранном' : 'Добавить в избранное'),
    );
  }

  Future<void> _keepPlan() async {
    final shell = Shell.of(context), m = ModelScope.read(context), to = _to!;
    final from = _from ?? m.here ?? await shell.here();
    if (from == null || !mounted) return;
    // "My place" is somewhere else tomorrow.
    PlaceRef fixed(PlaceRef p) => p == m.here ? PlaceRef.point('Место на карте', p.lat, p.lon) : p;
    final plan = Plan(now(), fixed(from), fixed(to), 8 * 60, const {1, 2, 3, 4, 5}, arrive: true);
    if (await PlanSheet.open(context, plan) == true && mounted) shell.back();
  }

  /// Start and goal are one place.
  bool _isSame(AppModel m) {
    final from = _isOpen ? null : _from ?? m.here, to = _to;
    return from != null && to != null && m.named(from) == m.named(to);
  }

  /// The trip that the star keeps. Where one just stands is not a place to keep: the stop where the
  /// ways begin or end takes its place. Null as long as no way is known.
  SavedTrip? _toKeep(AppModel m) {
    final from = _from, to = _to;
    if (to == null || _isOpen || _isSame(m)) return null;
    final open = from == null || from == m.here, home = to == m.here;
    if (!open && !home) return SavedTrip(from, to);
    PlaceRef stop(Call c) => PlaceRef(c.name, c.lat, c.lon);
    final all = [
      for (final w in _ways ?? const <Journey>[])
        if (w.rides.isNotEmpty) SavedTrip(open ? stop(w.rides.first.from) : from, home ? stop(w.rides.last.to) : to),
    ];
    return all.where(m.isSaved).firstOrNull ?? all.firstOrNull;
  }

  /// Without a goal: the places and trips that are most likely meant.
  List<Widget> _usual(AppModel m) {
    final title = Theme.of(context).textTheme.titleMedium, small = Theme.of(context).textTheme.bodySmall;
    Widget row(IconData icon, String name, String? sub, VoidCallback onTap) => InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 52),
        padding: const EdgeInsets.symmetric(vertical: 7),
        child: Row(
          children: [
            Icon(icon, size: 21, color: Hue.soft),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                  if (sub != null) Text(sub, style: small),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    bool isElse(PlaceRef p) => _from == null || m.named(p) != m.named(_from!);
    final stars = m.store.stations.where(isElse);
    final recent = m.store.recent.where((p) => isElse(p) && !m.isStarred(p)).take(5);
    return [
      if (stars.isNotEmpty) ...[
        Text('Избранное', style: title),
        for (final p in stars)
          row(Icons.star_border, m.titleOf(p), p.label == null ? null : shortName(p.name), () => _goTo(_from, p)),
        const SizedBox(height: 14),
      ],
      if (recent.isNotEmpty) ...[
        Text('Недавние места', style: title),
        for (final p in recent) row(Icons.history, m.titleOf(p), null, () => _goTo(_from, p)),
        const SizedBox(height: 14),
      ],
      // They are on the list already.
      if (widget.keep != Keep.trip && m.store.trips.isNotEmpty) ...[
        Text('Мои поездки', style: title),
        for (final t in m.tripsFromHere)
          row(Icons.star_border, m.titleOf(t.to), 'от ${m.titleOf(t.from)}', () => _goTo(t.from, t.to)),
        const SizedBox(height: 14),
      ],
      if (widget.keep == null && m.store.chains.isNotEmpty) ...[
        Text('Поездки по частям', style: title),
        for (final c in m.store.chains)
          row(Icons.linear_scale, shortName(c.places.last.name), chainText(c), () => unawaited(openChain(context, c))),
      ],
    ];
  }

  List<Widget> _found(AppModel m, ShellState shell) {
    final ways = _ways;
    if (_isOpen) {
      return [
        FilledButton.icon(
          onPressed: _fromMe,
          icon: const Icon(Icons.my_location, size: 20),
          label: const Text('От моего места'),
        ),
      ];
    }
    return [
      if (_lost)
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Телефон не сообщил, где вы. Проверьте разрешение и GPS или выберите остановку.'),
              const SizedBox(height: 10),
              FilledButton(onPressed: () => _pick(goal: false), child: const Text('Выбрать, откуда')),
              TextButton(onPressed: () => _change(() {}), child: const Text('Попробовать ещё раз')),
            ],
          ),
        )
      else if (ways == null)
        Padding(
          padding: const EdgeInsets.all(40),
          child: Column(
            children: [
              const CircularProgressIndicator(),
              if (_from == null && m.here == null) ...[const SizedBox(height: 14), const Text('Определяю, где вы')],
            ],
          ),
        )
      else if (_silent)
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                m.online.allowed
                    ? 'Для этих мест нужен интернет, а он не ответил.'
                    : 'Для этих мест нужен интернет, а у вас включён режим «Только расписание».',
              ),
              const SizedBox(height: 10),
              if (m.online.allowed)
                FilledButton(onPressed: () => _change(() {}), child: const Text('Попробовать ещё раз'))
              else
                FilledButton(
                  onPressed: () => open<void>(context, const AboutPage()),
                  child: const Text('Сменить режим'),
                ),
            ],
          ),
        )
      else if (_isSame(m))
        const Panel(child: Text('«Откуда» и «Куда» это одно и то же место. Выберите другую остановку.'))
      else if (ways.isEmpty)
        Panel(
          child: Text(
            !m.isInside(_query!.from, _query!.to)
                ? 'Через интернет на это время ничего не нашлось.'
                : m.filters.count == 0
                ? 'На это время рейсов нет. Расписание в кэше действует до ${dayText(m.table.validity.$2 - 3600, 0)}.'
                : 'С этими фильтрами ничего не нашлось. Попробуйте убрать часть из них.',
          ),
        )
      else ...[
        if (_far.isNotEmpty) ...[
          Text(
            'Это дальше вашего региона, поэтому варианты найдены ещё и через интернет.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
        ],
        WayList(ways, onTap: (w) => _open(w, shell)),
      ],
      if (_free case final free?) ...[const SizedBox(height: 10), _Price(free, ways ?? const [], m.filters)],
      if (ways != null && ways.isNotEmpty)
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            TextButton.icon(
              onPressed: () => _more(later: false),
              icon: const Icon(Icons.keyboard_arrow_up),
              label: const Text('Раньше'),
            ),
            const SizedBox(width: 12),
            TextButton.icon(
              onPressed: () => _more(later: true),
              icon: const Icon(Icons.keyboard_arrow_down),
              label: const Text('Позже'),
            ),
          ],
        ),
      if (ways != null && ways.isNotEmpty) LegendButton(isLive: _far.isEmpty),
    ];
  }
}

/// "от Hbf через Durlach, Ettlingen"
String chainText(SavedChain c) {
  final names = [for (final p in c.places) shortName(p.name)];
  final from = c.fromHere ? 'от вас' : 'от ${names.first}';
  final between = names.sublist(c.fromHere ? 0 : 1, names.length - 1);
  return between.isEmpty ? from : '$from через ${between.join(', ')}';
}

/// Opens a saved chain. One that starts where the traveller is has to know that place first.
Future<void> openChain(BuildContext context, SavedChain c) async {
  final shell = Shell.of(context);
  final here = c.fromHere ? ModelScope.read(context).here ?? await shell.here() : null;
  if (c.fromHere && here == null) return;
  shell.push(ChainView(c.from(here)));
}

/// Where from and where to, in one box.
class _FromTo extends StatelessWidget {
  const _FromTo({required this.from, required this.to, required this.onFrom, required this.onTo, this.onSwap});

  final String? from, to;
  final VoidCallback onFrom, onTo;
  final VoidCallback? onSwap;

  Widget _field(String label, String? value, String empty, VoidCallback onTap, Color dot) => Semantics(
    button: true,
    label: label,
    child: InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 50),
        padding: const EdgeInsets.fromLTRB(16, 6, 4, 6),
        child: Row(
          children: [
            Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: Colors.white,
                shape: BoxShape.circle,
                border: Border.all(color: dot, width: 3),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Text(
                value ?? empty,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 17,
                  fontWeight: value == null ? FontWeight.w400 : FontWeight.w700,
                  color: value == null ? Hue.soft : Hue.text,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xFFEDF2F2),
    borderRadius: BorderRadius.circular(18),
    clipBehavior: Clip.antiAlias,
    child: Row(
      children: [
        Expanded(
          child: Column(
            children: [
              _field('Откуда', from, 'Откуда?', onFrom, Hue.accent),
              const Divider(height: 1, indent: 41, color: Color(0xFFCBD7D9)),
              _field('Куда', to, 'Куда?', onTo, Hue.text),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Поменять местами',
          icon: Icon(Icons.swap_vert, color: onSwap == null ? Hue.rails : Hue.accent),
          onPressed: onSwap,
        ),
        const SizedBox(width: 4),
      ],
    ),
  );
}

/// The time of the trip and the filters, in one pill. A chosen time stands beside the calendar:
/// without it the list would pass for the ways from now.
class _TimeAndFilters extends StatelessWidget {
  const _TimeAndFilters(this.time, this.arrive, {required this.onTime});

  final int? time;
  final bool arrive;
  final VoidCallback onTime;

  @override
  Widget build(BuildContext context) {
    String? chosen;
    if (time case final t?) {
      final day = dayText(t, now());
      chosen = [if (arrive) 'к', if (day != 'сегодня') day, clock(t)].join(' ');
    }
    return Material(
      color: const Color(0xFFEDF2F2),
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (chosen == null)
            IconButton(
              tooltip: 'Дата и время',
              icon: const Icon(Icons.calendar_today_outlined, color: Hue.accent, size: 21),
              onPressed: onTime,
            )
          else
            Tooltip(
              message: 'Дата и время',
              child: TextButton.icon(
                style: TextButton.styleFrom(
                  backgroundColor: Hue.tint,
                  minimumSize: const Size(48, 48),
                  shape: const RoundedRectangleBorder(),
                ),
                onPressed: onTime,
                icon: const Icon(Icons.calendar_today_outlined, size: 19),
                label: Text(chosen),
              ),
            ),
          const SizedBox(height: 22, child: VerticalDivider(width: 1, color: Color(0xFFCBD7D9))),
          const FilterButton(),
        ],
      ),
    );
  }
}

/// What the filters cost: the way that they hide.
class _Price extends StatelessWidget {
  const _Price(this.free, this.ways, this.filters);

  final Journey free;
  final List<Journey> ways;
  final Filters filters;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = filters;
    final best = ways.fold<int?>(null, (a, w) => a == null || w.arrival < a ? w.arrival : a);
    final ticket = f.count == 1 && f.deutschlandticket;
    final lines = free.rides.map((r) => r.line).join(', затем ');
    final show = TextButton(onPressed: () => m.setFilters(filters.cleared()), child: const Text('Показать'));
    // With large type the button would leave no room for the words.
    final large = MediaQuery.textScalerOf(context).scale(1) > 1.4;
    Widget sided(Widget words) => large
        ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [words, show])
        : Row(
            children: [
              Expanded(child: words),
              show,
            ],
          );
    return Panel(
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      child: sided(
        Row(
          children: [
            Icon(ticket ? Icons.confirmation_number_outlined : Icons.tune, color: Hue.accent, size: 21),
            const SizedBox(width: 10),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: clock(free.arrival),
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    TextSpan(text: ' на месте ${ticket ? 'без Deutschlandticket' : 'без фильтров'}: $lines.'),
                    if (best != null)
                      TextSpan(
                        text:
                            ' ${ticket || f.count == 1 ? 'Фильтр стоит' : 'Фильтры стоят'} вам ${minutes(best - free.arrival)}.',
                      ),
                  ],
                ),
                style: const TextStyle(fontSize: 14, height: 1.35),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
