import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/boards.dart';
import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/words.dart';
import '../naming.dart';
import '../news_box.dart';
import '../parts.dart';
import '../shell.dart';
import '../theme.dart';
import '../transit_map.dart';

/// Everything about one station. A plan of the station will find its place here too.
class StationPanel extends StatefulWidget {
  const StationPanel(this.place, {super.key});

  final PlaceRef place;

  @override
  State<StationPanel> createState() => _StationPanelState();
}

class _StationPanelState extends State<StationPanel> {
  List<Departure>? _own;
  List<OnlineCall> _online = const [];
  int _fetched = 0;

  /// Beyond the region: the phone does not know everything that leaves there, the internet does.
  bool get _outside => !ModelScope.read(context).knows(widget.place);
  bool _silent = false;
  final _lines = <String>{};
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _refresh());
    unawaited(ModelScope.read(context).reachPlaces([widget.place]));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ModelScope.of(context);
    // Also when the panel comes back to the top, and when there are new delays.
    if (TickerMode.valuesOf(context).enabled) WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted || !Shell.of(context).isTop(context)) return;
    final m = ModelScope.read(context);
    if (m.closed(widget.place) != null) return;
    final own = await m.board(widget.place);
    if (!mounted) return;
    setState(() => _own = own);
    // Once a minute is enough: 4 KB each time.
    if (now() - _fetched < 55) return;
    final online = await (_outside ? m.farBoard(widget.place) : m.onlineBoard(widget.place));
    if (!mounted) return;
    setState(() => _silent = online == null);
    if (online != null) {
      setState(() {
        _online = online;
        _fetched = now();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), place = widget.place, own = _own;
    final closed = m.closed(place);
    shell.present(context, map: MapShow(station: place));
    final small = Theme.of(context).textTheme.bodySmall!, walk = m.walkTo(place), starred = m.isStarred(place);
    final rows = boardRows(m.table, own ?? const [], now() - _fetched > 300 ? const [] : _online);
    final lines = <String, Line>{for (final r in rows) r.departure.line.name: r.departure.line};
    final names = lines.keys.toList()..sort((a, b) => _order(a, lines[a]!.mode).compareTo(_order(b, lines[b]!.mode)));
    _lines.removeWhere((l) => own != null && !lines.containsKey(l));
    final shown = [
      for (final r in rows)
        if (r.time >= now() - 30 && (_lines.isEmpty || _lines.contains(r.departure.line.name))) r,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(shortName(place.name), style: Theme.of(context).textTheme.headlineSmall),
                  if (m.labelOf(place) case final label?)
                    Text(
                      label,
                      style: const TextStyle(color: Hue.accent, fontWeight: FontWeight.w600),
                    ),
                  Text(
                    '${walk == null ? '' : 'идти ${minutes(walk + 59)}, '}сейчас ${clock(now())}',
                    style: small.copyWith(fontSize: 14.5),
                  ),
                ],
              ),
            ),
            if (!place.isPoint)
              IconButton(
                tooltip: 'Своё название',
                icon: const Icon(Icons.edit_outlined, color: Hue.accent),
                onPressed: () => unawaited(nameIt(context, place)),
              ),
            IconButton(
              tooltip: starred ? 'Убрать из избранного' : 'Добавить в избранное',
              icon: Icon(starred ? Icons.star : Icons.star_border, color: Hue.accent),
              onPressed: () {
                m.toggleStar(place);
                final messages = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
                if (starred) return;
                messages.showSnackBar(const SnackBar(content: Text('Теперь в избранном')));
              },
            ),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: FilledButton(onPressed: () => shell.plan(place, null), child: const Text('Поехать отсюда')),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton(onPressed: () => shell.plan(null, place), child: const Text('Поехать сюда')),
            ),
          ],
        ),
        const SizedBox(height: 6),
        NewsBox(m.newsAt(place)),
        if (closed != null) _Closed(closed, place),
        if (names.length > 1 && !_outside)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                TextButton(
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 8)),
                  onPressed: () => setState(_lines.clear),
                  child: Text('Все', style: TextStyle(color: _lines.isEmpty ? Hue.accent : Hue.soft)),
                ),
                for (final l in names)
                  Semantics(
                    button: true,
                    selected: _lines.contains(l),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => setState(() => _lines.contains(l) ? _lines.remove(l) : _lines.add(l)),
                      child: Container(
                        constraints: const BoxConstraints(minHeight: 48),
                        alignment: Alignment.center,
                        padding: const EdgeInsets.symmetric(horizontal: 5),
                        child: Opacity(
                          opacity: _lines.isEmpty || _lines.contains(l) ? 1 : .35,
                          child: LineChip(l, lines[l]!.mode, operator: lines[l]!.operator),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (closed == null) const Divider(height: 1),
        if (closed != null)
          const SizedBox.shrink()
        else if (_outside)
          ..._far(shown)
        else if (own == null)
          const Padding(
            padding: EdgeInsets.all(40),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (shown.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text('В ближайшие четыре часа отправлений нет.'),
          )
        else
          for (final r in shown.take(40)) ...[_DepartureRow(r), const Divider(height: 1)],
        const SizedBox(height: 10),
        if (closed == null)
          Center(
            child: Text(
              _fetched == 0
                  ? _outside
                        ? ''
                        : (m.region.isFresh(now()) ? 'Живые данные: gtfs.de' : 'По расписанию из кэша')
                  : 'Живые данные и пути: Transitous',
              style: small,
            ),
          ),
      ],
    );
  }

  List<Widget> _far(List<BoardRow> own) {
    final t = now(), online = ModelScope.of(context).online;
    if (_fetched == 0 && _silent && (_own?.isNotEmpty ?? false)) {
      return [
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 10),
          child: Text('Интернет не ответил. Вот рейсы, которые есть на телефоне, здесь ходят и другие.'),
        ),
        for (final r in own) ...[_DepartureRow(r), const Divider(height: 1)],
      ];
    }
    if (_fetched == 0) {
      return [
        Padding(
          padding: const EdgeInsets.all(30),
          child: Center(
            child: !online.allowed
                ? const Text(
                    'Эта станция дальше вашего региона, а в режиме «Только расписание» приложение не выходит в интернет.',
                  )
                : _silent
                ? const Text('Эта станция дальше вашего региона, а интернет не ответил.')
                : const CircularProgressIndicator(),
          ),
        ),
      ];
    }
    final calls = [
      for (final c in _online)
        if ((c.departure ?? 0) >= t - 30) c,
    ];
    if (calls.isEmpty) return const [Padding(padding: EdgeInsets.all(20), child: Text('Отправлений нет.'))];
    return [
      for (final c in calls) ...[_FarRow(c), const Divider(height: 1)],
    ];
  }

  /// Trams by number, then S-Bahn, then the rest.
  static String _order(String line, Mode mode) {
    final digits = RegExp(r'\d+').firstMatch(line)?.group(0) ?? '';
    return '${mode == Mode.bus ? 1 : (mode.isRail && mode != Mode.suburban ? 3 : 2)}'
        '${line.startsWith(RegExp('[A-Z]')) ? 1 : 0}'
        '${line.replaceAll(RegExp(r'\d'), '')}${digits.padLeft(5, '0')}';
  }
}

/// A stop that is closed for works, and where to go instead.
class _Closed extends StatelessWidget {
  const _Closed(this.stop, this.place);

  final ClosedStop stop;
  final PlaceRef place;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.read(context), small = Theme.of(context).textTheme.bodySmall;
    final open = [
      for (final p in m.index.places)
        if (p.calls >= 100 && distance(p.lat, p.lon, place.lat, place.lon) < 1200) PlaceRef.of(p),
    ]..sort((a, b) => place.walkTo(a) - place.walkTo(b));
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Остановка закрыта на время ремонта', style: TextStyle(fontWeight: FontWeight.w700)),
          if (stop.note.isNotEmpty) Text('Пометка в OpenStreetMap: «${stop.note}»', style: small),
          const SizedBox(height: 10),
          Text('Ближайшие работающие', style: small),
          for (final p in open.take(3))
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(shortName(p.name)),
              trailing: Text('идти ${minutes(m.onFoot(place, p) + 59)}'),
              onTap: () => Shell.of(context).pick(StationView(p)),
            ),
        ],
      ),
    );
  }
}

class _DepartureRow extends StatelessWidget {
  const _DepartureRow(this.row);

  final BoardRow row;

  @override
  Widget build(BuildContext context) => _DepartureLine(
    line: row.departure.line.name,
    mode: row.departure.line.mode,
    headsign: row.departure.headsign,
    planned: row.departure.planned,
    time: row.time,
    live: row.live,
    off: row.cancelled,
    call: row.call,
    operator: row.departure.line.operator,
    onTap: () => Shell.of(context).push(RunView(row.departure.run, board: row.departure.position)),
  );
}

/// A departure that only the internet knows.
class _FarRow extends StatelessWidget {
  const _FarRow(this.call);

  final OnlineCall call;

  @override
  Widget build(BuildContext context) => _DepartureLine(
    line: call.name.split(' (').first,
    mode: modeOf(call.kind),
    headsign: call.headsign,
    planned: call.plannedDeparture ?? call.departure!,
    time: call.departure!,
    live: call.live,
    off: call.cancelled,
    call: call,
    color: farColor(call.colour, modeOf(call.kind)),
    onTap: call.tripId.isEmpty
        ? null
        : () => Shell.of(context)
              .push(FarRunView(call.tripId, OnlineLine(call.name.split(' (').first, modeOf(call.kind), call.colour))),
  );
}

class _DepartureLine extends StatelessWidget {
  const _DepartureLine({
    required this.line,
    required this.mode,
    required this.headsign,
    required this.planned,
    required this.time,
    required this.live,
    required this.off,
    this.call,
    this.color,
    this.operator,
    this.onTap,
  });

  final String line, headsign;
  final Mode mode;
  final int planned, time;
  final bool live, off;
  final OnlineCall? call;
  final Color? color;
  final String? operator;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = call, delay = time - planned;
    final left = time - now(), moved = live && delay.abs() >= 60, small = Theme.of(context).textTheme.bodySmall;
    return InkWell(
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 58,
              child: Align(
                alignment: Alignment.centerLeft,
                child: FittedBox(
                  child: LineChip(line, mode, color: color, operator: operator),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    shortName(headsign),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w500,
                      decoration: off ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  LiveMark(
                    delay,
                    live: live,
                    cancelled: off,
                    more: switch (c) {
                      OnlineCall(track: final t?, trackChanged: true) => 'путь $t вместо ${c.plannedTrack}',
                      OnlineCall(track: final t?) => 'путь $t',
                      _ => '',
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (!off)
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    left < 60 ? 'сейчас' : (left < 3600 ? '${live ? '' : '~'}${minutes(left)}' : clock(time)),
                    style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                  ),
                  if (moved) Text('план ${clock(planned)}', style: small) else Text(clock(time), style: small),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
