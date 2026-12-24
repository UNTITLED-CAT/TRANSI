import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/words.dart';
import '../parts.dart';
import '../shell.dart';
import '../theme.dart';
import '../transit_map.dart';
import 'run_panel.dart';

/// All stops of a trip that only the internet knows, and where it is now. It can be looked at, not
/// followed.
class FarRunPanel extends StatefulWidget {
  const FarRunPanel(this.trip, this.line, {this.run, super.key});

  /// The trip as the source calls it.
  final String trip;
  final Line line;

  /// Its number on the map, when it was touched there.
  final Run? run;

  @override
  State<FarRunPanel> createState() => _FarRunPanelState();
}

class _FarRunPanelState extends State<FarRunPanel> {
  OnlineWhole? _trip;
  bool _silent = false, _all = false;
  int _fetched = 0;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (TickerMode.valuesOf(context).enabled) WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (!mounted || !Shell.of(context).isTop(context)) return;
    setState(() {});
    if (now() - _fetched < 60) return;
    _fetched = now();
    final trip = await ModelScope.read(context).farTrip(widget.trip);
    if (!mounted) return;
    setState(() {
      _silent = trip == null;
      _trip = trip ?? _trip;
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), trip = _trip, t = now(), text = Theme.of(context).textTheme;
    final line = trip?.line ?? widget.line, color = colorOf(m.shapes, line);
    Shell.of(context).present(
      context,
      map: trip == null ? const MapShow() : MapShow(far: trip, farRun: widget.run),
    );
    Widget head(String title, String sub) => Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        LineChip(line.name, line.mode, color: color, size: 16),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: text.headlineSmall),
              Text(sub, style: text.bodySmall!.copyWith(fontSize: 14.5)),
            ],
          ),
        ),
      ],
    );
    if (trip == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          head(modeName(line.mode), _silent ? 'интернет не ответил' : 'спрашиваю остановки'),
          if (!_silent)
            const Padding(
              padding: EdgeInsets.all(30),
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      );
    }
    final calls = trip.calls, last = calls.length - 1;
    int planned(int i) => calls[i].plannedArrival ?? calls[i].plannedDeparture ?? 0;
    int real(int i) => calls[i].arrival ?? calls[i].departure ?? planned(i);
    int leaves(int i) => calls[i].departure ?? real(i);
    var next = 0;
    while (next < last && leaves(next) < t) {
      next++;
    }
    final over = real(last) < t, off = trip.cancelled, number = trainNumber(trip.name);
    final where = off
        ? 'рейс отменён'
        : over
        ? 'рейс закончился'
        : next == 0
        ? 'отправится в ${clock(leaves(0))}'
        : 'подъезжает: ${shortName(calls[next].place)}';
    final hidden = _all || next < 3 ? 0 : next - 1;
    Color way(int i) => leaves(i) < t - 30 ? Color.lerp(color, Colors.white, .6)! : color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        head(shortName(trip.headsign), where),
        const SizedBox(height: 8),
        LiveMark(
          real(next) - planned(next),
          live: trip.live,
          cancelled: off,
          more: [if (number != null) 'поезд $number', if (line.operator.isNotEmpty) line.operator].join(', '),
        ),
        const SizedBox(height: 12),
        if (hidden > 0)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
              onPressed: () => setState(() => _all = true),
              icon: const Icon(Icons.keyboard_arrow_up, size: 20),
              label: Text('Раньше ещё ${stopsText(hidden)}'),
            ),
          ),
        for (var i = hidden; i <= last; i++)
          CallRow(
            planned: planned(i),
            time: real(i),
            name: shortName(calls[i].place),
            track: switch (calls[i]) {
              OnlineCall(track: final track?, :final plannedTrack) => (track, plannedTrack),
              _ => null,
            },
            color: way(i),
            above: i == 0 ? null : way(i - 1),
            below: i == last ? null : way(i),
            faded: leaves(i) < t - 30,
            skipped: calls[i].cancelled && !off,
            mark: i == next && !over && !off && next > 0 ? 'следующая' : null,
            onTap: () => Shell.of(context).push(StationView(PlaceRef(calls[i].place, calls[i].lat, calls[i].lon))),
          ),
        const SizedBox(height: 10),
        Text(
          'Рейс из интернета (Transitous). Следить за ним приложение пока не умеет.',
          textAlign: TextAlign.center,
          style: text.bodySmall,
        ),
      ],
    );
  }
}
