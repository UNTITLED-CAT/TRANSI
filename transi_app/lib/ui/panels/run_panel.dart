import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/words.dart';
import '../news_box.dart';
import '../parts.dart';
import '../shell.dart';
import '../theme.dart';
import '../transit_map.dart';

/// All stops of one run, where it is now, and following it to the stop that is touched.
class RunPanel extends StatefulWidget {
  const RunPanel(this.run, {this.board, this.alight, this.online, super.key});

  final Run run;
  final int? board, alight;
  final OnlineTrip? online;

  @override
  State<RunPanel> createState() => _RunPanelState();
}

class _RunPanelState extends State<RunPanel> {
  late OnlineTrip? _online = widget.online;
  late int? _alight = widget.alight;
  int _fetched = 0;
  bool _starting = false;

  /// Also the stops that are long behind are listed.
  bool _all = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    if (_online != null) _fetched = now();
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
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
    setState(() {});
    if (now() - _fetched < 60) return;
    _fetched = now();
    final m = ModelScope.read(context), p = m.table.patternOf(widget.run);
    final t = await m.online.trip(m.table, Ride.of(m.table, widget.run, 0, p.length - 1), id: _online?.id);
    if (mounted && t != null) setState(() => _online = t);
  }

  Future<void> _follow(int board, int alight, {required bool aboard}) async {
    setState(() => _starting = true);
    final ride = Ride.of(ModelScope.read(context).table, widget.run, board, alight);
    final journey = Journey([ride], ride.from.departure, ride.to.arrival);
    PlaceRef place(Call c) => PlaceRef(c.name, c.lat, c.lon);
    await Shell.of(context).follow(journey, place(ride.from), place(ride.to), aboard: aboard ? 0 : null);
    if (mounted) setState(() => _starting = false);
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), run = widget.run, p = m.table.patternOf(run), t = now();
    final (arr, dep) = plannedCalls(m.table, run);
    final live = _online?.live ?? (m.region.isFresh(t) ? m.region[run] : null);
    final color = lineColor(m.shapes, p.line.name, p.line.mode, p.line.operator), last = p.length - 1;
    int real(int i) => i == 0 ? dep[0] + (live?.departure[0] ?? 0) : arr[i] + (live?.arrival[i] ?? 0);
    int leaves(int i) => i == last ? real(i) : dep[i] + (live?.departure[i] ?? 0);
    var next = 0;
    while (next < last && leaves(next) < t) {
      next++;
    }
    final over = real(last) < t, late = live == null ? 0 : (next == 0 ? live.departure[0] : live.arrival[next]);
    // Opened from the map the traveller may sit in it: they get on where it was last.
    final known = widget.board != null && leaves(widget.board!) >= t - 60;
    final board = known ? widget.board! : (next == 0 ? 0 : next - 1), alight = _alight;
    final off = live?.cancelled ?? false, number = _online == null ? null : trainNumber(_online!.name);
    final can = alight != null && alight > board && real(alight) > t && !off;
    // A ride of the journey under way needs no second one.
    final followed = m.follower?.journey?.rides.any((r) => r.run == run && r.alight == alight) ?? false;
    Shell.of(context).present(
      context,
      map: MapShow(run: run, board: board, alight: alight, live: live == null ? null : LiveState(t, {run: live})),
      footer: over || off || followed
          ? null
          : can
          ? FilledButton(
              onPressed: _starting ? null : () => _follow(board, alight, aboard: !known && next > 0),
              child: Text(
                'Следить до ${shortName(m.table.stopNames[p.stops[alight]])}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            )
          : Container(
              constraints: const BoxConstraints(minHeight: 48),
              alignment: Alignment.center,
              child: const Text(
                'Нажмите на остановку, где выходите',
                textAlign: TextAlign.center,
                style: TextStyle(color: Hue.soft),
              ),
            ),
    );
    final where = off
        ? 'рейс отменён'
        : over
        ? 'рейс закончился'
        : next == 0
        ? 'отправится в ${clock(real(0))}'
        : 'подъезжает: ${shortName(m.table.stopNames[p.stops[next]])}';
    // What is long behind would push the stops that matter off the screen.
    final past = (next < board ? next : board) - 1, hidden = _all || past < 2 ? 0 : past;
    // The own ride in full colour, the rest and what is behind pale.
    Color way(int i) =>
        i < board || leaves(i) < t - 30 || alight != null && i >= alight ? Color.lerp(color, Colors.white, .6)! : color;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LineChip(p.line.name, p.line.mode, operator: p.line.operator, size: 16),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(shortName(p.headsign), style: Theme.of(context).textTheme.headlineSmall),
                  Text(
                    known && next <= board && !off ? '$where, у вас ${until(leaves(board), t)}' : where,
                    style: Theme.of(context).textTheme.bodySmall!.copyWith(fontSize: 14.5),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        LiveMark(
          late,
          live: live != null,
          cancelled: off,
          more: [if (number != null) 'поезд $number', if (p.line.operator.isNotEmpty) p.line.operator].join(', '),
        ),
        const SizedBox(height: 12),
        NewsBox(m.newsOn([Ride.of(m.table, run, board, alight ?? last)])),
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
        for (var i = hidden; i < p.length; i++)
          CallRow(
            planned: i == 0 ? dep[0] : arr[i],
            time: real(i),
            name: shortName(m.table.stopNames[p.stops[i]]),
            track: _online?.tracks[i],
            color: way(i),
            above: i == 0 ? null : way(i - 1),
            below: i == last ? null : way(i),
            faded: leaves(i) < t - 30,
            skipped: live?.skipped[i] == 1,
            mark: known && i == board
                ? 'сесть здесь'
                : (i == alight && can ? 'выйти здесь' : (i == next && !over && !off && next > 0 ? 'следующая' : null)),
            strong: known && i == board || i == alight && can,
            onTap: i > board && real(i) > t ? () => setState(() => _alight = i == _alight ? null : i) : null,
          ),
      ],
    );
  }
}

/// A stop of a run: time, delay, name and platform, with the line drawn beside it.
class CallRow extends StatelessWidget {
  const CallRow({
    required this.planned,
    required this.time,
    required this.name,
    required this.color,
    this.track,
    this.above,
    this.below,
    this.faded = false,
    this.strong = false,
    this.skipped = false,
    this.mark,
    this.onTap,
    super.key,
  });

  final int planned, time;
  final String name;
  final Color color;
  final (String, String?)? track;

  /// The way from the stop before and on to the next one.
  final Color? above, below;

  /// Behind the vehicle; where the traveller gets on or off.
  final bool faded, strong;
  final bool skipped;
  final String? mark;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final moved = (time - planned).abs() >= 60, ink = faded ? Hue.soft : Hue.text;
    return Material(
      color: strong ? const Color(0xFFF0F8F9) : Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 32,
                  child: CustomPaint(
                    painter: RailPainter(above: above, below: below, dot: color, big: strong),
                  ),
                ),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(4, 12, 8, 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          style: TextStyle(
                            fontSize: 16,
                            height: 1.25,
                            fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                            color: ink,
                            decoration: skipped ? TextDecoration.lineThrough : null,
                          ),
                        ),
                        if (skipped)
                          const Text('не останавливается', style: TextStyle(fontSize: 13.5, color: Hue.badText)),
                        if (mark != null) Text(mark!, style: const TextStyle(fontSize: 13.5, color: Hue.accent)),
                        if (track != null) TrackText(track!),
                      ],
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(0, 12, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        clock(time),
                        style: TextStyle(
                          fontSize: 16,
                          height: 1.25,
                          fontWeight: strong ? FontWeight.w700 : FontWeight.w400,
                          color: moved && !faded ? Hue.late : ink,
                        ),
                      ),
                      if (moved)
                        Text(
                          clock(planned),
                          style: const TextStyle(
                            fontSize: 12.5,
                            color: Hue.soft,
                            decoration: TextDecoration.lineThrough,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "путь 3", and plainly when it is another one than planned.
class TrackText extends StatelessWidget {
  const TrackText(this.track, {super.key});

  final (String, String?) track;

  @override
  Widget build(BuildContext context) {
    final (now, planned) = track;
    final changed = planned != null && planned != now;
    return Text(
      changed ? 'путь $now вместо $planned' : 'путь $now',
      style: TextStyle(
        fontSize: 13.5,
        color: changed ? Hue.late : Hue.soft,
        fontWeight: changed ? FontWeight.w700 : FontWeight.w400,
      ),
    );
  }
}

/// A piece of the ribbon: what comes from above, a stop, what goes on below.
class RailPainter extends CustomPainter {
  const RailPainter({required this.above, required this.below, required this.dot, this.big = false, this.at = 22});

  /// Null draws nothing there; [Colors.transparent] stands for a way on foot, in dots.
  final Color? above, below, dot;
  final bool big;
  final double at;

  @override
  void paint(Canvas canvas, Size size) {
    final x = size.width / 2;
    void rail(Color? c, double a, double b) {
      if (c == null) return;
      if (c == Colors.transparent) {
        for (var y = a + 3; y < b; y += 7) {
          canvas.drawCircle(Offset(x, y), 1.7, Paint()..color = Hue.soft);
        }
      } else {
        canvas.drawLine(
          Offset(x, a),
          Offset(x, b),
          Paint()
            ..color = c
            ..strokeWidth = 5,
        );
      }
    }

    rail(above, 0, dot == null ? size.height : at);
    if (dot != null) rail(below, at, size.height);
    if (dot == null) return;
    if (big) canvas.drawCircle(Offset(x, at), 11, Paint()..color = Hue.text);
    canvas
      ..drawCircle(Offset(x, at), big ? 9.5 : 7, Paint()..color = big ? Colors.white : dot!)
      ..drawCircle(Offset(x, at), big ? 5 : 3.8, Paint()..color = big ? Hue.text : Colors.white);
  }

  @override
  bool shouldRepaint(RailPainter old) =>
      old.above != above || old.below != below || old.dot != dot || old.big != big || old.at != at;
}
