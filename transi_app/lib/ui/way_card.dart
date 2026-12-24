import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/clock.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

/// What a journey is made of, for the strip on its card.
enum Piece {
  ride('рейс'),
  change('пересадка'),
  tight('пересадка впритык'),
  long('долгая пересадка'),
  pause('пауза'),
  foot('пешком');

  const Piece(this.said);

  final String said;
}

/// One part of the strip: [ride] is its number in the journey, or -1.
typedef Part = ({Piece piece, int seconds, int ride, bool walk});

/// The parts of [way] in their order. A change takes all the time from one ride to the next.
List<Part> partsOf(Journey way) {
  final rides = way.rides;
  int onFoot(Iterable<Leg> legs) => legs.whereType<Walk>().fold(0, (sum, l) => sum + l.seconds);
  if (rides.isEmpty) return [(piece: Piece.foot, seconds: way.arrival - way.departure, ride: -1, walk: true)];
  final first = onFoot(way.legs.takeWhile((l) => l is! Ride));
  final last = onFoot(way.legs.reversed.takeWhile((l) => l is! Ride));
  return [
    if (first >= 180) (piece: Piece.foot, seconds: first, ride: -1, walk: true),
    for (final (i, r) in rides.indexed) ...[
      if (i > 0)
        (
          piece: way.staysBefore(i).isNotEmpty
              ? Piece.pause
              : switch (way.spareBefore(i)) {
                  < tightSpare => Piece.tight,
                  >= longWait => Piece.long,
                  _ => Piece.change,
                },
          seconds: r.departure - rides[i - 1].arrival,
          ride: -1,
          // A change on the spot takes the least time there is.
          walk: way.walkTo(i) > Timetable.sameStop,
        ),
      (piece: Piece.ride, seconds: r.arrival - r.departure, ride: i, walk: false),
    ],
    if (last >= 180) (piece: Piece.foot, seconds: last, ride: -1, walk: true),
  ];
}

/// The widths of [parts] in [room] without the gaps between them: in proportion to time, but a
/// ride is not narrower than its number needs ([least], by ride), and what lies between rides is
/// neither narrower than its sign nor wider than a sixth.
List<double> widthsOf(List<Part> parts, List<double> least, double room, {double sign = 22}) {
  if (!parts.any((p) => p.ride >= 0)) return [for (final _ in parts) room / parts.length];
  double sum(Iterable<double> all) => all.fold(0, (a, b) => a + b);
  int time(Iterable<Part> all) => all.fold(0, (a, p) => a + math.max(1, p.seconds));
  final rides = parts.where((p) => p.ride >= 0), others = parts.where((p) => p.ride < 0);
  final all = time(parts), needed = sum(least);
  var between = [for (final p in others) (p.seconds / all * room).clamp(sign, math.max(sign, room / 6)).toDouble()];
  if (needed + sum(between) > room) {
    between = List.filled(between.length, math.min(sign, room / 2 / between.length));
  }
  final left = room - sum(between), ridden = time(rides);
  var wide = [for (final (i, p) in rides.indexed) math.max(math.max(1, p.seconds) * left / ridden, least[i])];
  final over = sum(wide) - left, slack = sum(wide) - needed;
  wide = needed >= left
      ? [for (final w in least) w * left / needed]
      : [for (final (i, w) in wide.indexed) slack > 0 ? w - (w - least[i]) * over / slack : w];
  var i = 0, j = 0;
  return [for (final p in parts) p.ride >= 0 ? wide[i++] : between[j++]];
}

/// The clock that all cards of a list share.
class TimeScale {
  TimeScale(this.start, this.end, {this.fromNow = false});

  /// From now on when the first way leaves within the hour, else from where that one leaves.
  factory TimeScale.of(Iterable<Journey> ways, int now) {
    var a = 1 << 40, b = 0;
    for (final w in ways) {
      a = math.min(a, w.departure);
      b = math.max(b, w.arrival);
    }
    final first = a - a % 300, end = b + (300 - b % 300) % 300;
    final fromNow = first > now && first - now < 3600;
    return TimeScale(fromNow ? now : first, math.max(end, first + 300), fromNow: fromNow);
  }

  final int start, end;
  final bool fromNow;

  double at(int time) => ((time - start) / (end - start)).clamp(0, 1).toDouble();

  /// Three or four round hours and minutes for the axis.
  late final List<int> marks = () {
    final step = const [
      300,
      600,
      900,
      1800,
      3600,
      7200,
      14400,
    ].firstWhere((s) => (end - start) / s <= 4.5, orElse: () => 21600);
    // Whole hours are whole on the clock too: the zone is off by hours only.
    return [for (var t = start + (step - start % step); t <= end; t += step) t];
  }();
}

/// Large type may not grow without end inside the strip: the numbers would not fit.
TextScaler _stripScaler(BuildContext context) => MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 1.3);

/// What a journey is made of, over the full width.
class WayStrip extends StatelessWidget {
  const WayStrip(this.way, {this.colors, super.key});

  final Journey way;

  /// Of the rides. Null: those of the lines in the region.
  final List<Color>? colors;

  static const height = 22.0, _gap = 2.0;
  static const _number = TextStyle(fontFamily: 'Roboto', fontSize: 13, fontWeight: FontWeight.w700, height: 1.2);

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), scaler = _stripScaler(context), parts = partsOf(way), rides = way.rides;
    final least = [
      for (final r in rides)
        () {
          final p = TextPainter(
            text: TextSpan(text: r.line, style: _number),
            textDirection: TextDirection.ltr,
            textScaler: scaler,
            maxLines: 1,
          )..layout();
          final w = p.width + 8;
          p.dispose();
          return w;
        }(),
    ];
    return Semantics(
      label: [for (final p in parts) p.ride >= 0 ? rides[p.ride].line : p.piece.said].join(', '),
      child: ExcludeSemantics(
        child: SizedBox(
          height: scaler.scale(height),
          child: LayoutBuilder(
            builder: (context, box) {
              final w = widthsOf(
                parts,
                least,
                box.maxWidth - _gap * (parts.length - 1),
                sign: scaler.scale(StripSign.least),
              );
              return Row(
                spacing: _gap,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final (i, p) in parts.indexed)
                    SizedBox(
                      // Rounding must not make the row too long.
                      width: math.max(0, w[i] - .01),
                      child: p.ride < 0
                          ? StripSign(p.piece, walk: p.walk)
                          : StripRide(
                              rides[p.ride].line,
                              colors?[p.ride] ??
                                  lineColor(
                                    m.shapes,
                                    rides[p.ride].line,
                                    rides[p.ride].mode,
                                    m.operatorOf(rides[p.ride]),
                                  ),
                            ),
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// A ride in the strip.
class StripRide extends StatelessWidget {
  const StripRide(this.line, this.color, {super.key});

  final String line;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    alignment: Alignment.center,
    padding: const EdgeInsets.symmetric(horizontal: 2),
    decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
    // Only numbers of a dozen signs in a journey of many rides ever get smaller.
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: Text(
        line,
        maxLines: 1,
        textScaler: _stripScaler(context),
        style: WayStrip._number.copyWith(color: inkOn(color)),
      ),
    ),
  );
}

/// What lies between rides, as a sign.
class StripSign extends StatelessWidget {
  const StripSign(this.piece, {this.walk = false, super.key});

  final Piece piece;
  final bool walk;

  static const least = 22.0;

  @override
  Widget build(BuildContext context) => Container(
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: piece == Piece.tight ? Hue.warnBack : const Color(0xFFEEF3F4),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Icon(
      switch (piece) {
        Piece.long || Piece.pause => Icons.schedule,
        _ => walk ? Icons.directions_walk : Icons.transfer_within_a_station,
      },
      size: _stripScaler(context).scale(15),
      color: piece == Piece.tight ? Hue.late : Hue.soft,
    ),
  );
}

/// Where a journey lies on the clock of its list.
class ClockLine extends LeafRenderObjectWidget {
  const ClockLine(this.start, this.end, this.scale, {super.key});

  final int start, end;
  final TimeScale scale;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderClockLine(start, end, scale);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) => (renderObject as _RenderClockLine)
    ..start = start
    ..end = end
    ..scale = scale
    ..markNeedsPaint();
}

class _RenderClockLine extends RenderBox {
  _RenderClockLine(this.start, this.end, this.scale);

  int start, end;
  TimeScale scale;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.constrain(Size(constraints.maxWidth, 7));

  @override
  void performLayout() => size = computeDryLayout(constraints);

  @override
  void paint(PaintingContext context, Offset offset) {
    final canvas = context.canvas, w = size.width, y = offset.dy + 3.5;
    double x(int time) => offset.dx + scale.at(time) * w;
    canvas.drawRect(Rect.fromLTWH(offset.dx, y - .5, w, 1), Paint()..color = Hue.rails);
    final mark = Paint()..color = const Color(0xFF7C9197);
    for (final t in scale.marks) {
      canvas.drawRect(Rect.fromLTWH(math.min(x(t), offset.dx + w - 1), y - 2.5, 1, 5), mark);
    }
    if (scale.fromNow) {
      final c = Offset(offset.dx + 3.5, y);
      canvas
        ..drawCircle(c, 3.5, Paint()..color = Hue.accent)
        ..drawCircle(c, 1.5, Paint()..color = Colors.white);
    }
    final a = math.min(x(start), offset.dx + w - 4);
    canvas.drawRRect(
      RRect.fromLTRBR(a, y - 1.5, math.max(x(end), a + 4), y + 1.5, const Radius.circular(2)),
      Paint()..color = Hue.soft,
    );
  }
}

/// Arrival first: that is what the ways are compared by. Every card is equally high.
class WayCard extends StatelessWidget {
  const WayCard(this.way, this.scale, {required this.onTap, this.colors, this.chosen = false, super.key});

  final Journey way;
  final TimeScale scale;
  final List<Color>? colors;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final w = way, t = now(), day = dayText(w.departure, t);
    final (note, text) = spareNote(w);
    final tall = MediaQuery.textScalerOf(context);
    final (icon, ink) = switch (note) {
      SpareNote.tight => (Icons.warning_amber_rounded, Hue.warnText),
      SpareNote.enough => (Icons.check, Hue.good),
      SpareNote.wait => (Icons.schedule, Hue.soft),
      SpareNote.direct => (Icons.trending_flat, Hue.soft),
      SpareNote.walk => (Icons.directions_walk, Hue.soft),
    };
    const small = TextStyle(fontSize: 14, height: 1.2, color: Hue.soft);
    return Panel(
      onTap: onTap,
      border: chosen ? Hue.accent : Hue.line,
      color: chosen ? const Color(0xFFF0F8F9) : Colors.white,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: tall.scale(25),
            child: _Line(
              left: DefaultTextStyle.merge(
                style: const TextStyle(height: 1.15),
                child: AtGoal(w.arrival, words: MediaQuery.sizeOf(context).width > 350),
              ),
              right: Text(
                '${day == 'сегодня' ? 'выезд' : day} ${clock(w.departure)}, ${lasting(w.departure, w.arrival)}',
                style: small,
              ),
            ),
          ),
          const SizedBox(height: 9),
          WayStrip(w, colors: colors),
          const SizedBox(height: 4),
          ClockLine(w.departure, w.arrival, scale),
          const SizedBox(height: 7),
          SizedBox(
            height: tall.scale(18),
            child: _Line(
              left: Row(
                mainAxisSize: MainAxisSize.min,
                spacing: 6,
                children: [
                  Icon(icon, size: 18, color: ink),
                  Text(text, style: small.copyWith(color: ink)),
                ],
              ),
              // Days ahead nobody counts in hours.
              right: Text(w.departure - t < 86400 ? until(w.departure, t) : '', style: small),
            ),
          ),
        ],
      ),
    );
  }
}

/// Two texts at the ends of one line. What does not fit gets smaller, not longer.
class _Line extends StatelessWidget {
  const _Line({required this.left, required this.right});

  final Widget left, right;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: box.maxWidth),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: 10,
          children: [left, right],
        ),
      ),
    ),
  );
}

/// The ways on one clock, whose hours stay in sight while the list is scrolled.
class WayList extends StatefulWidget {
  const WayList(this.ways, {required this.onTap, this.colors, this.isChosen, this.back = Colors.white, super.key});

  final List<Journey> ways;
  final void Function(Journey way) onTap;
  final List<Color>? Function(Journey way)? colors;
  final bool Function(Journey way)? isChosen;

  /// What the list lies on.
  final Color back;

  @override
  State<WayList> createState() => _WayListState();
}

class _WayListState extends State<WayList> {
  Timer? _timer;

  /// The cards say how soon to leave, so they have to keep up with the clock while they are seen.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final seen = TickerMode.valuesOf(context).enabled;
    if (seen == (_timer != null)) return;
    _timer?.cancel();
    _timer = seen ? Timer.periodic(const Duration(seconds: 15), (_) => setState(() {})) : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ways = widget.ways, scale = TimeScale.of(ways, now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Hint(),
        Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: _Hours.height),
                for (final (i, w) in ways.indexed) ...[
                  if (i > 0) const SizedBox(height: 10),
                  WayCard(
                    w,
                    scale,
                    colors: widget.colors?.call(w),
                    chosen: widget.isChosen?.call(w) ?? false,
                    onTap: () => widget.onTap(w),
                  ),
                ],
              ],
            ),
            Positioned.fill(
              child: IgnorePointer(
                child: Flow(
                  delegate: _OnTop(Scrollable.of(context)),
                  children: [_Hours(scale, back: widget.back)],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

/// Keeps its child at the upper edge of what is scrolled, as long as the list under it is seen.
class _OnTop extends FlowDelegate {
  _OnTop(this.scroll) : super(repaint: scroll.position);

  final ScrollableState scroll;

  @override
  BoxConstraints getConstraintsForChild(int i, BoxConstraints constraints) =>
      BoxConstraints.tightFor(width: constraints.maxWidth, height: _Hours.height);

  @override
  void paintChildren(FlowPaintingContext context) {
    final list = (context as RenderFlow), port = scroll.context.findRenderObject();
    final y = list.localToGlobal(Offset.zero, ancestor: port).dy;
    context.paintChild(
      0,
      transform: Matrix4.translationValues(0, (-y).clamp(0, math.max(0, context.size.height - 120)).toDouble(), 0),
    );
  }

  @override
  bool shouldRepaint(_OnTop old) => old.scroll != scroll;
}

/// The hours above the cards, in line with the clocks in them.
class _Hours extends StatelessWidget {
  const _Hours(this.scale, {required this.back});

  final TimeScale scale;
  final Color back;

  static const height = 20.0;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: ColoredBox(
      color: back,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: LayoutBuilder(
          builder: (context, box) => Stack(
            clipBehavior: Clip.none,
            children: [
              for (final t in scale.marks)
                Positioned(
                  left: (scale.at(t) * box.maxWidth - 25).clamp(-12, box.maxWidth - 38),
                  width: 50,
                  child: Text(
                    clock(t),
                    textAlign: TextAlign.center,
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(fontSize: 12.5, color: Hue.soft),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// How to read the cards, and a way to learn more.
class _Hint extends StatelessWidget {
  const _Hint();

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: () => showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (_) => const StripLegend(),
      ),
      child: Container(
        constraints: const BoxConstraints(minHeight: 40),
        padding: const EdgeInsets.symmetric(horizontal: 1),
        child: const Row(
          children: [
            Expanded(
              child: Text('Сверху ваш путь, снизу место на часах', style: TextStyle(fontSize: 13, color: Hue.soft)),
            ),
            Icon(Icons.help_outline, size: 20, color: Hue.accent),
          ],
        ),
      ),
    ),
  );
}

/// What the signs on a card mean.
class StripLegend extends StatelessWidget {
  const StripLegend({super.key});

  @override
  Widget build(BuildContext context) {
    Widget row(double width, Widget sign, String title, String text) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          SizedBox(
            width: 92,
            child: Center(
              child: SizedBox(
                width: width,
                height: sign is ClockLine ? 7 : _stripScaler(context).scale(WayStrip.height),
                child: sign,
              ),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
                Text(text, style: Theme.of(context).textTheme.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Что значит полоса', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 6),
            row(92, const StripRide('RE1', Color(0xFF95C11F)), 'Едете', 'Чем шире, тем дольше'),
            row(40, const StripSign(Piece.change, walk: true), 'Пересадка', 'Дорога и ожидание вместе'),
            row(40, const StripSign(Piece.tight, walk: true), 'Пересадка впритык', 'Запас меньше 3 минут'),
            row(44, const StripSign(Piece.long), 'Долгая пересадка', 'Ждать 15 минут или больше'),
            row(40, const StripSign(Piece.foot, walk: true), 'Пешком', 'До первой остановки или от последней'),
            row(
              92,
              ClockLine(30, 75, TimeScale(0, 100, fromNow: true)),
              'Место на часах',
              'Время подписано над списком. Кружок: сейчас',
            ),
            const SizedBox(height: 10),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Понятно')),
          ],
        ),
      ),
    );
  }
}
