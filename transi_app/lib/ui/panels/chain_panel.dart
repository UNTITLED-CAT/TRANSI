import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/chain.dart';
import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/engine.dart';
import '../../logic/words.dart';
import '../filters_sheet.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../shell.dart';
import '../theme.dart';
import '../way_card.dart';
import '../time_sheet.dart';
import 'journey_panel.dart';

/// A trip that the traveller puts together: places in their order, pauses, and rides that are
/// chosen by hand. The phone finds the rest around them.
class ChainPanel extends StatefulWidget {
  const ChainPanel(this.draft, {this.links, super.key});

  final Draft draft;

  /// The ways to begin with, those of a journey that was found. Null: to be found.
  final List<Journey>? links;

  @override
  State<ChainPanel> createState() => _ChainPanelState();
}

class _ChainPanelState extends State<ChainPanel> {
  late Draft _draft = widget.draft;
  ChainPlan? _plan;

  /// Nothing was changed yet in the journey that this began with.
  late bool _untouched = widget.links != null;
  Object _asked = Object();
  Filters? _with;
  int _liveOf = -1, _at = 0;
  bool _seen = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final m = ModelScope.of(context), seen = TickerMode.valuesOf(context).enabled, back = seen && !_seen;
    _seen = seen;
    if (!seen) return;
    final first = _with == null, filters = _with != m.filters;
    final old = back && _draft.time == null && now() - _at > 300;
    if (!filters && _liveOf == m.region.time && !old) return;
    _with = m.filters;
    _liveOf = m.region.time;
    if (first && _untouched) {
      _at = now();
      _plan = ChainPlan(chainOf(_draft, _at, m.index), widget.links!, m.filters.options);
    } else if (filters || !_untouched) {
      if (filters) _plan = null;
      unawaited(_search());
    }
  }

  Future<void> _search() async {
    final mine = _asked = Object(), m = ModelScope.read(context), d = _draft;
    _untouched = false;
    for (var i = 0; i + 1 < d.places.length; i++) {
      await m.reachWay(d.places[i], d.places[i + 1]);
    }
    final t = now(), plan = await m.chain(d);
    if (!mounted || !identical(mine, _asked)) return;
    setState(() {
      _plan = plan;
      _at = t;
    });
  }

  void _change(Draft d) {
    setState(() {
      _draft = d;
      _plan = null;
    });
    unawaited(_search());
  }

  Future<PlaceRef?> _pick(String hint, {bool here = false}) =>
      open<PlaceRef>(context, PickerPage(hint: hint, here: here));

  Future<void> _replace(int i) async {
    final start = i == 0, goal = i == _draft.places.length - 1;
    final p = await _pick(start ? 'Откуда: остановка' : (goal ? 'Куда: остановка' : 'Остановка по пути'), here: start);
    if (p != null && mounted) _change(_draft.replace(i, p));
  }

  Future<void> _add() async {
    final p = await _pick('Остановка по пути');
    if (p != null && mounted) _change(_draft.insert(_draft.places.length - 1, p));
  }

  Future<void> _pickTime() async {
    final chosen = await _sheet<(int?, bool)>(TimeSheet(_draft.time ?? now(), _draft.arrive));
    if (chosen == null || !mounted) return;
    _change(_draft.at(chosen.$1, arrive: chosen.$1 != null && chosen.$2));
  }

  Future<void> _pickPause(int i) async {
    final chosen = await _sheet<int>(_PauseSheet(shortName(_draft.places[i].name), _draft.stays[i]));
    if (chosen != null && mounted) _change(_draft.stay(i, chosen));
  }

  Future<void> _choose(int link) async {
    final plan = _plan!, at = plan.links[link]?.departure ?? plan.links.elementAtOrNull(link - 1)?.arrival;
    final chosen = await _sheet<(Journey?,)>(
      _Choices(_draft, link, around: at ?? _draft.time ?? now(), present: plan.links[link]),
    );
    if (chosen == null || !mounted) return;
    _change(_draft.pin(link, chosen.$1));
  }

  Future<T?> _sheet<T>(Widget child) =>
      showModalBottomSheet<T>(context: context, showDragHandle: true, isScrollControlled: true, builder: (_) => child);

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), d = _draft, plan = _plan, whole = plan?.whole;
    final kept = d.saved(m.here), saved = m.isKept(kept), t = d.time;
    final small = Theme.of(context).textTheme.bodySmall!;
    shell.present(
      context,
      footer: FilledButton(
        onPressed: whole == null
            ? null
            : () => shell.push(JourneyView(whole, d.places.first, d.places.last, fromChain: true)),
        child: Text(plan == null || whole != null ? 'Показать поездку' : 'Части пока не складываются'),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Назад',
              icon: const Icon(Icons.arrow_back, color: Hue.accent),
              onPressed: shell.back,
            ),
            Expanded(child: Text('Поездка по частям', style: Theme.of(context).textTheme.titleLarge)),
            IconButton(
              tooltip: saved ? 'Убрать из моих поездок' : 'Добавить в мои поездки',
              icon: Icon(saved ? Icons.star : Icons.star_border, color: Hue.accent),
              onPressed: () => m.toggleChain(kept),
            ),
          ],
        ),
        Row(
          children: [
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
                        : '${d.arrive ? 'Прибыть к' : 'Отправление в'} ${clock(t)}, ${dayText(t, now())}',
                  ),
                ),
              ),
            ),
            const FilterButton(),
          ],
        ),
        if (d.pins.any((p) => p != null) && d.pins.contains(null))
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Text('Остальное подобрано вокруг закреплённых рейсов.', style: small),
          ),
        const SizedBox(height: 12),
        for (var i = 0; i < d.places.length; i++) ...[_place(i, small), if (i + 1 < d.places.length) _link(i, small)],
        const SizedBox(height: 6),
        Center(
          child: OutlinedButton.icon(
            onPressed: _add,
            icon: const Icon(Icons.add),
            label: const Text('Добавить остановку'),
          ),
        ),
        if (whole != null) ...[
          const SizedBox(height: 12),
          Text(
            'В пути ${minutes(whole.arrival - whole.departure)}, ${changesText(whole)}',
            textAlign: TextAlign.center,
            style: small.copyWith(fontSize: 14.5),
          ),
        ],
      ],
    );
  }

  Widget _place(int i, TextStyle small) {
    final d = _draft, last = d.places.length - 1, middle = i > 0 && i < last, plan = _plan;
    final time = i == 0 ? plan?.links.first?.departure : plan?.links[i - 1]?.arrival;
    final name = Text(
      shortName(d.places[i].name),
      style: TextStyle(fontSize: 17, height: 1.25, fontWeight: middle ? FontWeight.w500 : FontWeight.w700),
    );
    return RibbonRow(
      time: time,
      dot: i == last ? Hue.text : Hue.accent,
      above: i == 0 ? null : Hue.rails,
      below: i == last ? null : Hue.rails,
      onTap: () => _replace(i),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  button: true,
                  hint: 'Выбрать другую остановку',
                  // The whole row can be touched, as high as a finger needs.
                  child: Container(
                    constraints: BoxConstraints(minHeight: middle ? 0 : 34),
                    padding: const EdgeInsets.only(bottom: 4),
                    child: name,
                  ),
                ),
                if (middle) ..._pause(i, small),
              ],
            ),
          ),
          if (middle)
            PopupMenuButton<VoidCallback>(
              tooltip: 'Порядок',
              icon: const Icon(Icons.more_vert, color: Hue.soft),
              onSelected: (f) => f(),
              itemBuilder: (_) => [
                if (i > 1) PopupMenuItem(value: () => _change(d.swap(i - 1)), child: const Text('Раньше по порядку')),
                if (i < last - 1) PopupMenuItem(value: () => _change(d.swap(i)), child: const Text('Позже по порядку')),
                PopupMenuItem(value: () => _change(d.remove(i)), child: const Text('Убрать')),
              ],
            ),
        ],
      ),
    );
  }

  /// How long the traveller stays, and whether that works.
  List<Widget> _pause(int i, TextStyle small) {
    final stay = _draft.stays[i], plan = _plan, spare = plan?.spareAt(i), pause = plan?.pauseAt(i);
    return [
      ActionChip(
        avatar: Icon(stay > 0 ? Icons.local_cafe_outlined : Icons.add, size: 17, color: Hue.accent),
        label: Text(stay > 0 ? 'Пауза от ${minutes(stay)}' : 'Пауза'),
        backgroundColor: Colors.white,
        shape: const StadiumBorder(side: BorderSide(color: Color(0xFFC9D5D7))),
        materialTapTargetSize: MaterialTapTargetSize.padded,
        onPressed: () => _pickPause(i),
      ),
      if (spare != null && pause != null)
        Text(
          spare < 0
              ? 'Не хватает ${minutes(-spare + 59)}: дальше нужно в ${clock(plan!.links[i]!.departure)}'
              : plan!.isThrough(i)
              ? 'Едете дальше без пересадки'
              : '${stay > 0 ? 'Получается' : 'На пересадку'} ${minutes(pause)}, дальше в ${clock(plan.links[i]!.departure)}',
          style: spare < 0 ? small.copyWith(color: Hue.badText, fontWeight: FontWeight.w700) : small,
        ),
    ];
  }

  Widget _link(int i, TextStyle small) {
    final plan = _plan, way = plan?.links[i], pinned = _draft.pins[i] != null, before = i == 0 ? null : i - 1;
    // Where the link before it has no way, this one was not looked for.
    final waits = plan != null && way == null && (before != null && plan.links[before] == null);
    return RibbonRow(
      above: Hue.rails,
      below: Hue.rails,
      child: Panel(
        padding: const EdgeInsets.fromLTRB(12, 10, 2, 10),
        border: pinned ? Hue.accent : Hue.line,
        onTap: plan == null || waits ? null : () => _choose(i),
        child: Row(
          children: [
            Expanded(
              child: way == null
                  ? Text(plan == null ? 'Ищу…' : (waits ? 'Сначала нужен путь выше' : 'На это время ничего не нашлось'))
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (way.rides.isEmpty)
                              const Icon(Icons.directions_walk, size: 20, color: Hue.soft)
                            else
                              for (final r in way.rides) RideChip(r),
                            Text(
                              '${clock(way.departure)} – ${clock(way.arrival)}',
                              style: const TextStyle(fontWeight: FontWeight.w500),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          [
                            minutes(way.arrival - way.departure),
                            if (way.rides.isEmpty) 'пешком' else transfersText(way.transfers),
                          ].join(', '),
                          style: small,
                        ),
                      ],
                    ),
            ),
            if (way != null)
              IconButton(
                tooltip: pinned ? 'Открепить рейс' : 'Закрепить рейс',
                icon: Icon(
                  pinned ? Icons.push_pin : Icons.push_pin_outlined,
                  size: 21,
                  color: pinned ? Hue.accent : Hue.soft,
                ),
                onPressed: () => _change(_draft.pin(i, pinned ? null : way)),
              ),
          ],
        ),
      ),
    );
  }
}

/// How long to stay at least.
class _PauseSheet extends StatelessWidget {
  const _PauseSheet(this.place, this.value);

  final String place;
  final int value;

  static const _minutes = [0, 5, 10, 15, 20, 30, 45, 60, 90, 120, 180, 240];

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Пауза: $place', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            'Наименьшее время там. Если транспорт опоздает, пауза сократится до него.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final m in _minutes)
                ChoiceChip(
                  label: Text(m == 0 ? 'Без паузы' : minutes(m * 60)),
                  selected: value == m * 60,
                  showCheckmark: false,
                  selectedColor: Hue.tint,
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 9),
                  onSelected: (_) => Navigator.pop(context, m * 60),
                ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// The ways of one part, to choose one that then stays.
class _Choices extends StatefulWidget {
  const _Choices(this.draft, this.link, {required this.around, this.present});

  final Draft draft;
  final int link, around;
  final Journey? present;

  @override
  State<_Choices> createState() => _ChoicesState();
}

class _ChoicesState extends State<_Choices> {
  // What has left is of no use, unless the traveller looks at a time that is over.
  late final int _first = math.min(now(), widget.around);
  late int _from = math.max(widget.around - 2700, _first), _until = widget.around + 5400;
  List<Journey>? _ways;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ways == null) unawaited(_search());
  }

  Future<void> _search() async {
    final ways = await ModelScope.read(context).choices(widget.draft, widget.link, _from, _until);
    if (mounted) setState(() => _ways = ways);
  }

  void _more({required bool later}) {
    later ? _until += 7200 : _from = math.max(_from - 7200, _first);
    unawaited(_search());
  }

  static String _key(Journey j) => j.rides.map((r) => '${r.run}:${r.board}:${r.alight}').join(',');

  @override
  Widget build(BuildContext context) {
    final d = widget.draft, i = widget.link, ways = _ways, present = widget.present;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .75,
      maxChildSize: .92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + MediaQuery.paddingOf(context).bottom),
        children: [
          Text(
            '${shortName(d.places[i].name)} – ${shortName(d.places[i + 1].name)}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            'Выбранный рейс закрепится, остальные части подстроятся под него.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (d.pins[i] != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => Navigator.pop(context, (null,)),
                icon: const Icon(Icons.push_pin_outlined, size: 19),
                label: const Text('Открепить, подбирать самому'),
              ),
            ),
          Center(
            child: TextButton.icon(
              onPressed: ways == null || _from == _first ? null : () => _more(later: false),
              icon: const Icon(Icons.keyboard_arrow_up),
              label: const Text('Раньше'),
            ),
          ),
          if (ways == null)
            const Padding(
              padding: EdgeInsets.all(30),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (ways.isEmpty)
            const Padding(
              padding: EdgeInsets.all(20),
              child: Text('На это время ничего нет.', textAlign: TextAlign.center),
            )
          else
            WayList(
              ways,
              back:
                  Theme.of(context).bottomSheetTheme.modalBackgroundColor ??
                  Theme.of(context).colorScheme.surfaceContainerLow,
              isChosen: (w) => present != null && _key(w) == _key(present),
              onTap: (w) => Navigator.pop(context, (w,)),
            ),
          Center(
            child: TextButton.icon(
              onPressed: ways == null ? null : () => _more(later: true),
              icon: const Icon(Icons.keyboard_arrow_down),
              label: const Text('Позже'),
            ),
          ),
        ],
      ),
    );
  }
}
