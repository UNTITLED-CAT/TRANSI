import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../../logic/app_model.dart';
import '../../logic/boards.dart';
import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/words.dart';
import '../map_boards.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../shell.dart';
import '../theme.dart';
import '../transit_map.dart';

/// Under the map: finding a station, and those with a star. During a journey the map shows
/// its way.
class MapPanel extends StatelessWidget {
  const MapPanel({super.key});

  static const _field = 52.0;

  /// The handle and the field. The stations come into sight when the panel is pulled up.
  static const height = 26 + _field + 14;

  Future<void> _find(BuildContext context) async {
    final shell = Shell.of(context);
    final p = await open<PlaceRef>(context, const PickerPage(hint: 'Название станции', here: false));
    if (p != null) shell.pick(StationView(p));
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), f = m.follower;
    shell.present(
      context,
      map: f?.journey == null
          ? const MapShow()
          : MapShow(journey: f!.journey, book: f.book, live: f.live(m.region, now()), followed: true, around: true),
    );
    final stations = [...m.store.stations];
    if (m.here case final here?) stations.sort((a, b) => here.walkTo(a) - here.walkTo(b));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: const Color(0xFFEDF2F2),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _find(context),
            child: Container(
              constraints: const BoxConstraints(minHeight: _field),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: const Row(
                children: [
                  Icon(Icons.search, color: Hue.accent),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Найти станцию',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (stations.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              'Нажмите на звезду у станции, и она будет всегда здесь.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          _Stations(stations),
      ],
    );
  }
}

/// The stations with a star, one card each, with the next departures beside the name.
class _Stations extends StatefulWidget {
  const _Stations(this.places);

  final List<PlaceRef> places;

  @override
  State<_Stations> createState() => _StationsState();
}

class _StationsState extends State<_Stations> {
  Map<PlaceRef, List<BoardRow>> _rows = const {};
  Timer? _timer;
  bool _asking = false;

  /// As far ahead as the panel of a station looks, in minutes.
  static const _within = 240;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
    unawaited(ModelScope.read(context).reachPlaces([...widget.places.where((p) => !p.isPoint)]));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ModelScope.of(context);
    // Also when the panel comes back to the top, and when there are new delays.
    if (TickerMode.valuesOf(context).enabled) WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void didUpdateWidget(_Stations old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.places, widget.places)) unawaited(_load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    if (_asking || !mounted || !Shell.of(context).isTop(context)) return;
    _asking = true;
    try {
      final places = [...widget.places.where((p) => !p.isPoint)];
      // The internet is asked only about what is seen.
      final ask = Shell.of(context).isLow ? 0 : 3;
      final rows = await ModelScope.read(context).mapBoards(places, ask: ask, rows: 4, within: _within);
      if (mounted) setState(() => _rows = {for (final (i, p) in places.indexed) p: rows[i]});
    } finally {
      _asking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context);
    final text = (MediaQuery.textScalerOf(context).scale(10) / 10).clamp(1.0, 1.35);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final p in widget.places)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: LayoutBuilder(
              builder: (context, box) {
                // The name keeps its room on a narrow screen.
                final scale = math.min(text, (box.maxWidth - 150) / (2 * MapBoard.wide));
                return _card(m, shell, p, _rows[p] ?? const [], scale);
              },
            ),
          ),
      ],
    );
  }

  Widget _card(AppModel m, ShellState shell, PlaceRef p, List<BoardRow> rows, double scale) {
    final walk = m.walkTo(p);
    Widget column(int from) => SizedBox(
      width: (MapBoard.wide - 2 * MapBoard.pad) * scale,
      child: Column(
        children: [
          for (var i = from; i < from + 2; i++)
            SizedBox(height: MapBoard.line * scale, child: i < rows.length ? BoardLine(p, rows[i], scale) : null),
        ],
      ),
    );
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xFFC9D5D7)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => p.isPoint ? shell.plan(null, p) : shell.pick(StationView(p)),
        child: Container(
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      m.titleOf(p),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600, height: 1.2),
                    ),
                    if (walk != null) Text(minutes(walk + 59), style: const TextStyle(color: Hue.soft)),
                  ],
                ),
              ),
              if (!p.isPoint) ...[
                const SizedBox(width: 10),
                Semantics(
                  label: rows.map(BoardLine.spoken).join(', '),
                  excludeSemantics: true,
                  child: MediaQuery.withNoTextScaling(
                    child: Row(
                      children: [
                        column(0),
                        SizedBox(width: 5 * scale),
                        column(2),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
