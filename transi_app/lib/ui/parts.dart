import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/app_model.dart';
import '../logic/clock.dart';
import '../logic/words.dart';
import 'live_sheet.dart';
import 'theme.dart';

/// Hands the model down to every screen and rebuilds them when it changes.
class ModelScope extends InheritedNotifier<AppModel> {
  const ModelScope({required AppModel model, required super.child, super.key}) : super(notifier: model);

  static AppModel of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ModelScope>()!.notifier!;

  /// For a single use: changes of the model then do not rebuild the caller.
  static AppModel read(BuildContext context) => context.getInheritedWidgetOfExactType<ModelScope>()!.notifier!;
}

/// The number of a line on its colour.
class LineChip extends StatelessWidget {
  const LineChip(this.line, this.mode, {this.operator, this.size = 14, this.color, super.key});

  final String line;
  final Mode mode;
  final String? operator;
  final double size;

  /// Null: the colour of the line in the region.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final back = color ?? lineColor(ModelScope.of(context).shapes, line, mode, operator);
    return Container(
      constraints: BoxConstraints(minWidth: size * 2.6),
      padding: EdgeInsets.symmetric(horizontal: size * .6, vertical: size * .25),
      decoration: BoxDecoration(color: back, borderRadius: BorderRadius.circular(7)),
      child: Text(
        line,
        textAlign: TextAlign.center,
        maxLines: 1,
        softWrap: false,
        style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: inkOn(back)),
      ),
    );
  }
}

/// The line of a ride that the phone found.
class RideChip extends StatelessWidget {
  const RideChip(this.ride, {this.size = 14, super.key});

  final Ride ride;
  final double size;

  @override
  Widget build(BuildContext context) =>
      LineChip(ride.line, ride.mode, operator: ModelScope.of(context).operatorOf(ride), size: size);
}

/// The number of a line in a box of a size that is given: long numbers get smaller letters.
class LineBox extends StatelessWidget {
  const LineBox(this.line, {required this.size, super.key});

  final Line line;
  final double size;

  @override
  Widget build(BuildContext context) {
    final back = lineColor(ModelScope.of(context).shapes, line.name, line.mode, line.operator);
    return DecoratedBox(
      decoration: BoxDecoration(color: back, borderRadius: BorderRadius.circular(4)),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            line.name,
            maxLines: 1,
            style: TextStyle(fontSize: size, fontWeight: FontWeight.w700, color: inkOn(back)),
          ),
        ),
      ),
    );
  }
}

class Panel extends StatelessWidget {
  const Panel({
    required this.child,
    this.color = Colors.white,
    this.border = Hue.line,
    this.padding = const EdgeInsets.all(14),
    this.onTap,
    super.key,
  });

  final Widget child;
  final Color color;
  final Color? border;
  final EdgeInsets padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: color,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: border == null ? BorderSide.none : BorderSide(color: border!),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(padding: padding, child: child),
    ),
  );
}

/// Two texts at both ends of a line, or one under the other where the letters are large.
class Ends extends StatelessWidget {
  const Ends(this.left, this.right, {super.key});

  final Widget left, right;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: double.infinity,
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.end,
      spacing: 10,
      children: [left, right],
    ),
  );
}

/// The time of arrival in large figures.
class AtGoal extends StatelessWidget {
  const AtGoal(this.time, {super.key});

  final int time;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      children: [
        TextSpan(
          text: clock(time),
          style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700, color: Hue.text),
        ),
        const TextSpan(text: '  на месте'),
      ],
    ),
    style: const TextStyle(color: Hue.soft),
  );
}

/// A coloured box with a sign: something needs attention.
class Alert extends StatelessWidget {
  const Alert({required this.title, required this.text, this.bad = false, super.key});

  final String title, text;
  final bool bad;

  @override
  Widget build(BuildContext context) {
    final ink = bad ? Hue.badText : Hue.warnText;
    return Panel(
      color: bad ? Hue.badBack : Hue.warnBack,
      border: null,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: ink),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(color: ink, fontWeight: FontWeight.w700, fontSize: bad ? 17 : 15),
                ),
                if (text.isNotEmpty) Text(text, style: TextStyle(color: ink, fontSize: 14)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One choice out of a few.
class Segments<T> extends StatelessWidget {
  const Segments({required this.options, required this.value, required this.onChanged, super.key});

  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(color: const Color(0xFFEDF2F2), borderRadius: BorderRadius.circular(14)),
    child: Row(
      children: [
        for (final MapEntry(key: v, value: name) in options.entries)
          Expanded(
            child: Semantics(
              button: true,
              selected: v == value,
              child: Material(
                color: v == value ? Colors.white : Colors.transparent,
                elevation: v == value ? 1.5 : 0,
                shadowColor: const Color(0x55142628),
                borderRadius: BorderRadius.circular(11),
                child: InkWell(
                  borderRadius: BorderRadius.circular(11),
                  onTap: () => onChanged(v),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 44),
                    alignment: Alignment.center,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(
                      name,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: v == value ? FontWeight.w700 : FontWeight.w400),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Says how old the delays are, and leads to what is fetched and when.
class DataAge extends StatelessWidget {
  const DataAge({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), fresh = m.region.isFresh(now());
    return Center(
      child: TextButton.icon(
        onPressed: () => LiveSheet.open(context),
        icon: Icon(fresh ? Icons.sensors : Icons.schedule, size: 17),
        label: Text(liveLine(m), style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w400)),
      ),
    );
  }
}

/// What to do next, readable at a glance: the deed in large letters and the time left.
class StepBox extends StatelessWidget {
  const StepBox(this.step, {required this.risk, this.onTap, this.small = false, super.key});

  final ({String lead, String deed, String left}) step;
  final Risk risk;
  final VoidCallback? onTap;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final back = switch (risk) {
      Risk.broken => const Color(0xFF7D1B14),
      Risk.tight => const Color(0xFF6F3B00),
      _ => Hue.text,
    };
    return Material(
      color: back,
      elevation: small ? 6 : 0,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: small ? 9 : 13),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      step.lead,
                      maxLines: small ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5, color: Color(0xFFD5E0E2)),
                    ),
                    Text(
                      step.deed,
                      maxLines: small ? 1 : 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: small ? 16 : 20,
                        height: 1.25,
                        fontWeight: FontWeight.w700,
                        color: Colors.white,
                      ),
                    ),
                  ],
                ),
              ),
              if (step.left.isNotEmpty) ...[
                const SizedBox(width: 12),
                Text(
                  step.left,
                  style: TextStyle(fontSize: small ? 18 : 24, fontWeight: FontWeight.w700, color: Colors.white),
                ),
              ] else if (onTap != null)
                const Icon(Icons.chevron_right, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }
}

/// The stretch of time that several journeys are drawn on, so that they can be compared.
class TimeScale {
  TimeScale(this.start, this.end);

  factory TimeScale.of(Iterable<Journey> ways) {
    var a = 1 << 40, b = 0;
    for (final w in ways) {
      if (w.departure < a) a = w.departure;
      if (w.arrival > b) b = w.arrival;
    }
    return TimeScale(a - a % 300, b + (300 - b % 300) % 300);
  }

  final int start, end;

  double at(int time) => ((time - start) / (end - start)).clamp(0, 1).toDouble();

  /// Three or four round hours and minutes for the axis.
  List<int> get marks {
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
    return [for (var t = start + (step - start % step) % step; t <= end; t += step) t];
  }
}

/// A journey as a bar: rides in their colours, changes and waits hatched.
class TimeBar extends StatelessWidget {
  const TimeBar(this.way, this.scale, {this.colors, super.key});

  final Journey way;
  final TimeScale scale;

  /// Of the rides. Null: those of the lines in the region.
  final List<Color>? colors;

  static const height = 20.0;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), rides = way.rides;
    return ExcludeSemantics(
      child: SizedBox(
        height: height,
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            double x(int t) => scale.at(t) * w;
            return Stack(
              children: [
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(color: const Color(0xFFF0F4F4), borderRadius: BorderRadius.circular(5)),
                  ),
                ),
                Positioned(
                  left: x(way.departure),
                  width: x(way.arrival) - x(way.departure),
                  top: 0,
                  bottom: 0,
                  child: const CustomPaint(painter: _Hatch()),
                ),
                for (final (i, r) in rides.indexed)
                  () {
                    final color = colors?[i] ?? lineColor(m.shapes, r.line, r.mode, m.operatorOf(r));
                    final a = x(r.from.departure), wide = (x(r.to.arrival) - a).clamp(5.0, w);
                    return Positioned(
                      left: a.clamp(0, w - 5),
                      width: wide,
                      top: 0,
                      bottom: 0,
                      child: Container(
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
                        child: wide < r.line.length * 7.5 + 4
                            ? null
                            : Text(
                                r.line,
                                maxLines: 1,
                                textScaler: TextScaler.noScaling,
                                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: inkOn(color)),
                              ),
                      ),
                    );
                  }(),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Hatch extends CustomPainter {
  const _Hatch();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    final p = Paint()
      ..color = const Color(0xFFB4C1C4)
      ..strokeWidth = 1.4;
    for (var x = -size.height; x < size.width; x += 6) {
      canvas.drawLine(Offset(x, size.height), Offset(x + size.height, 0), p);
    }
  }

  @override
  bool shouldRepaint(_Hatch old) => false;
}

/// Hours above the bars.
class TimeAxis extends StatelessWidget {
  const TimeAxis(this.scale, {super.key});

  final TimeScale scale;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: 18,
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          clipBehavior: Clip.none,
          children: [
            for (final t in scale.marks)
              Positioned(
                left: (scale.at(t) * box.maxWidth - 25).clamp(0, box.maxWidth - 50),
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
  );
}

/// "вовремя", "+4 мин" or "по расписанию", with a sign for live data: never by colour alone.
class LiveMark extends StatelessWidget {
  const LiveMark(this.delay, {required this.live, this.cancelled = false, this.more = '', super.key});

  final int delay;
  final bool live, cancelled;
  final String more;

  @override
  Widget build(BuildContext context) {
    final color = cancelled ? Hue.badText : (!live ? Hue.soft : (delay >= 60 ? Hue.late : Hue.good));
    return Text.rich(
      TextSpan(
        children: [
          if (live && !cancelled)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: Icon(Icons.sensors, size: 15, color: color),
              ),
            ),
          TextSpan(
            text: cancelled ? 'отменён' : (live ? delaySign(delay) : 'только по расписанию'),
            style: TextStyle(color: color),
          ),
          if (more.isNotEmpty)
            TextSpan(
              text: ', $more',
              style: const TextStyle(color: Hue.soft),
            ),
        ],
      ),
      style: const TextStyle(fontSize: 13.5, height: 1.3),
    );
  }
}

/// A round button that floats over the map.
class RoundButton extends StatelessWidget {
  const RoundButton({required this.icon, required this.label, required this.onTap, super.key});

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    elevation: 3,
    shape: const CircleBorder(),
    child: IconButton(
      onPressed: onTap,
      tooltip: label,
      icon: Icon(icon, color: Hue.accent),
    ),
  );
}

Future<T?> open<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));
