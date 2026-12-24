import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/app_model.dart';
import '../../logic/chain.dart';
import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/engine.dart';
import '../../logic/words.dart';
import '../about_page.dart';
import '../filters_page.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../shell.dart';
import '../theme.dart';
import '../time_sheet.dart';

/// The ways from one place to another, on one scale of time. Without a goal it offers the
/// usual ones.
class WaysPanel extends StatefulWidget {
  const WaysPanel(this.from, this.to, {this.time, this.arrive = false, super.key});

  /// Null stands for the present place, and for a goal that is not chosen yet.
  final PlaceRef? from, to;
  final int? time;
  final bool arrive;

  @override
  State<WaysPanel> createState() => _WaysPanelState();
}

class _WaysPanelState extends State<WaysPanel> {
  late PlaceRef? _from = widget.from, _to = widget.to;

  /// The phone did not say where it is.
  bool _lost = false;

  /// Null is now.
  late int? _time = widget.time;
  late bool _arrive = widget.arrive;
  List<Journey>? _ways;

  /// What was found online, by its way: there the region on the phone does not reach.
  final _far = Map<Journey, OnlineJourney>.identity();

  /// The internet was needed and did not answer.
  bool _silent = false;

  /// How to go on when a change of a way fails, by the way.
  Map<String, Journey> _backups = const {};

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
    if (to == null) return;
    bool stale() => !mounted || !identical(mine, _asked);
    // Only now it matters where the traveller is.
    final from = _from ?? m.here ?? await m.locateMe();
    if (stale()) return;
    if (from == null) return setState(() => _lost = true);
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
    await _addBackups(ways, stale);
    // What the filters cost. A stop on the way is a wish, not a filter that could be dropped.
    if (stale() || _arrive || q.filters.copyWith(via: () => null).count == 0) return;
    final free = await m.search(q.copyWith(filters: q.filters.cleared(keepVia: true)));
    if (stale() || free.isEmpty) return;
    int soonest(List<Journey> all) => all.fold(1 << 40, (a, w) => w.arrival < a ? w.arrival : a);
    if (ways.isEmpty || soonest(free) <= soonest(ways) - 180) {
      setState(() => _free = free.firstWhere((w) => w.arrival == soonest(free)));
    }
  }

  Future<void> _addBackups(List<Journey> ways, bool Function() stale) async {
    if (ways.any(_far.containsKey)) return;
    final backups = await ModelScope.read(context).backups(ways, _query!.from, _query!.to);
    if (stale()) return;
    setState(() => _backups = {..._backups, for (final (i, w) in ways.indexed) _key(w): ?backups[i]});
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
    await _addBackups(fresh, () => !mounted || !identical(mine, _asked));
  }

  void _change(VoidCallback what) {
    setState(() {
      what();
      _ways = null;
      _far.clear();
      _silent = _lost = false;
      _free = null;
    });
    unawaited(_search());
  }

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

  Future<void> _pick({required bool goal}) async {
    final p = await open<PlaceRef>(context, PickerPage(hint: goal ? 'Куда: остановка' : 'Откуда: остановка'));
    if (p == null || !mounted) return;
    if (goal) return _goTo(_from, p);
    _change(() => _from = p == ModelScope.read(context).here ? null : p);
  }

  /// The start of the section stays as it is; the ways come on top of it.
  void _goTo(PlaceRef? from, PlaceRef to) {
    final shell = Shell.of(context);
    if (shell.isRoot(context)) return shell.push(WaysView(from, to, time: _time, arrive: _arrive));
    _change(() {
      _from = from;
      _to = to;
    });
  }

  /// With a stop on the way the trip has parts, and those have a panel of their own.
  Future<void> _addStop() async {
    final shell = Shell.of(context);
    final stop = await open<PlaceRef>(context, const PickerPage(hint: 'Остановка по пути', here: false));
    if (stop == null || !mounted) return;
    final from = _from ?? ModelScope.read(context).here ?? await shell.here();
    if (from == null || !mounted) return;
    shell.push(ChainView(Draft([from, stop, _to!], time: _time, arrive: _arrive)));
  }

  Future<void> _swap() async {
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
    final t = _time, from = _from, to = _to;
    // A trip from where one just stands is not one to keep.
    final trip = from == null || to == null || to == m.here ? null : SavedTrip(from, to);
    final saved = trip != null && m.isSaved(trip);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (!root)
              IconButton(
                tooltip: 'Назад',
                icon: const Icon(Icons.arrow_back, color: Hue.accent),
                onPressed: shell.back,
              ),
            Expanded(
              child: Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                  onPressed: _pickTime,
                  icon: const Icon(Icons.schedule, size: 19),
                  label: Text(
                    t == null
                        ? 'Сейчас, ${clock(now())}'
                        : '${_arrive ? 'Прибыть к' : 'Отправление в'} ${clock(t)}, ${dayText(t, now())}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
            if (trip != null)
              IconButton(
                tooltip: saved ? 'Убрать из моих поездок' : 'Добавить в мои поездки',
                icon: Icon(saved ? Icons.star : Icons.star_border, color: Hue.accent),
                onPressed: () => m.toggleSaved(trip),
              ),
          ],
        ),
        const SizedBox(height: 4),
        _FromTo(
          from: from == null ? 'Моё место' : shortName(from.name),
          to: to == null ? null : shortName(to.name),
          onFrom: () => _pick(goal: false),
          onTo: () => _pick(goal: true),
          onSwap: to == null ? null : _swap,
        ),
        if (to == null)
          const SizedBox(height: 10)
        else
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _addStop,
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Остановка по пути'),
            ),
          ),
        const FilterChips(),
        const SizedBox(height: 10),
        if (to == null) ..._usual(m) else ..._found(m, shell),
      ],
    );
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
    return [
      if (m.store.recent.isNotEmpty) ...[
        Text('Недавние места', style: title),
        for (final p in m.store.recent.take(5)) row(Icons.history, shortName(p.name), null, () => _goTo(_from, p)),
        const SizedBox(height: 14),
      ],
      if (m.store.trips.isNotEmpty) ...[
        Text('Мои поездки', style: title),
        for (final t in m.tripsFromHere)
          row(Icons.star_border, shortName(t.to.name), 'от ${shortName(t.from.name)}', () => _goTo(t.from, t.to)),
        const SizedBox(height: 14),
      ],
      if (m.store.chains.isNotEmpty) ...[
        Text('Поездки по частям', style: title),
        for (final c in m.store.chains)
          row(Icons.linear_scale, shortName(c.places.last.name), chainText(c), () => unawaited(openChain(context, c))),
      ],
    ];
  }

  List<Widget> _found(AppModel m, ShellState shell) {
    final ways = _ways, scale = ways == null || ways.isEmpty ? null : TimeScale.of(ways);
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
            'Это дальше вашего региона, поэтому варианты найдены ещё и через интернет.'
            '${m.filters.via == null ? '' : ' Фильтр «через остановку» здесь не действует.'}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 10),
        ],
        Padding(padding: const EdgeInsets.symmetric(horizontal: 15), child: TimeAxis(scale!)),
        for (final (i, w) in ways.indexed) ...[
          if (i > 0) const SizedBox(height: 10),
          WayCard(
            w,
            scale,
            backup: _backups[_key(w)],
            colors: _far[w]?.rides.map((r) => farColor(r.colour, r.ride.mode)).toList(),
            onTap: () => shell.push(switch (_far[w]) {
              final far? => FarView(far, _query!.from, _query!.to),
              null => JourneyView(w, _query!.from, _query!.to),
            }),
          ),
        ],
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
      if (_far.isEmpty && !_silent) const DataAge(),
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

  final String from;
  final String? to;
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
              _field('Откуда', from, '', onFrom, Hue.accent),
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

/// Arrival first: that is what the ways are compared by.
class WayCard extends StatelessWidget {
  const WayCard(this.way, this.scale, {required this.onTap, this.backup, this.colors, this.chosen = false, super.key});

  final Journey way;
  final TimeScale scale;
  final Journey? backup;
  final List<Color>? colors;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final w = way, day = dayText(w.departure, now()), small = Theme.of(context).textTheme.bodySmall!;
    final tight = w.transfers > 0 && w.spare < 180;
    final at = w.transfers == 1 ? 'Пересадка: ${shortName(w.rides.first.to.name)}' : transfersText(w.transfers);
    final note = w.rides.isEmpty
        ? 'Пешком'
        : w.transfers == 0
        ? '${w.rides.first.line} от ${shortName(w.rides.first.from.name)} в ${clock(w.rides.first.from.departure)}'
        : tight
        ? 'Запас ${minutes(w.spare)}.${backup == null ? '' : ' Не успеете: ${clock(backup!.arrival)}'}'
        : '$at, запас ${minutes(w.spare)}';
    return Panel(
      onTap: onTap,
      border: chosen ? Hue.accent : Hue.line,
      color: chosen ? const Color(0xFFF0F8F9) : Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Ends(
            AtGoal(w.arrival),
            Text(
              '${day == 'сегодня' ? '' : '$day, '}выезд ${clock(w.departure)}, ${minutes(w.arrival - w.departure)}',
              style: const TextStyle(fontSize: 14, color: Hue.soft),
            ),
          ),
          const SizedBox(height: 9),
          TimeBar(w, scale, colors: colors),
          const SizedBox(height: 9),
          Row(
            children: [
              Icon(
                tight
                    ? Icons.warning_amber_rounded
                    : (w.rides.isEmpty
                          ? Icons.directions_walk
                          : (w.transfers == 0 ? Icons.trending_flat : Icons.check)),
                size: 18,
                color: tight ? Hue.warnText : (w.transfers == 0 ? Hue.soft : Hue.good),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  [note, if (w.walking >= 300 && w.rides.isNotEmpty) 'пешком ${minutes(w.walking)}'].join(', '),
                  style: small.copyWith(color: tight ? Hue.warnText : (w.transfers == 0 ? Hue.soft : Hue.good)),
                ),
              ),
            ],
          ),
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
    final m = ModelScope.of(context), f = filters.copyWith(via: () => null);
    final best = ways.fold<int?>(null, (a, w) => a == null || w.arrival < a ? w.arrival : a);
    final ticket = f.count == 1 && f.deutschlandticket;
    final lines = free.rides.map((r) => r.line).join(', затем ');
    return Panel(
      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
      child: Row(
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
          TextButton(onPressed: () => m.setFilters(filters.cleared(keepVia: true)), child: const Text('Показать')),
        ],
      ),
    );
  }
}
