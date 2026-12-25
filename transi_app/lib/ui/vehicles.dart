import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/semantics.dart' show SemanticsProperties;
import 'package:flutter_map/flutter_map.dart' show MapCamera;
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/beyond.dart';
import '../logic/settings.dart';
import '../logic/words.dart';
import 'theme.dart';

/// The vehicles on the map. [VehicleScene] knows where each of them is at any moment, and finds
/// room for the strips and the numbers, so that vehicles that are close together can all be seen.
/// The two layers only draw it: strips below the stops, numbers above them.

/// One vehicle and how it is drawn at the moment.
class VehicleMark {
  VehicleMark(this.line, this._motion, this._liveTime);

  final Line line;
  RunMotion _motion;
  int _liveTime;

  /// Where it was thought to be before new delays came in, and when they did.
  RunMotion? _before;
  int _beforeTime = 0;
  double _since = 0;

  /// Metres from the start of the way now to the start of that one.
  double _shift = 0;

  Run get run => _motion.run;

  /// Delays of long ago say little.
  bool get live => _motion.live != null && !_isOld;
  bool _isOld = false;

  /// Which place it has beside the others on the same track: 0 is next to the track. The second
  /// number is where it goes to, the first where it is on the way there.
  double _lane = 0;
  int _laneGoal = 0;

  /// Where the number is: points along the strip from its middle, and away from it.
  double _along = 0, _out = 0, _shown = 0;
  Offset? _goal;

  // This frame.
  List<Offset> _bare = const [], _strip = const [];
  Rect _box = Rect.zero;

  /// Points from the start of the strip to its middle.
  double _middle = 0;
  bool _seen = false;

  /// Where the number stands, or null when it has no room or cannot be seen.
  Rect? get number => _seen && _goal != null && _shown > .5 ? _chip : null;
  Rect _chip = Rect.zero;
  Offset _foot = Offset.zero;

  /// The strip on the screen, in the direction of travel.
  List<Offset> get strip => _seen ? _strip : const [];

  void _go(RunMotion motion, int liveTime, double now) {
    final had = _motion.way, way = motion.way;
    _shift = 0;
    var same = identical(had, way);
    if (!same) {
      // A new answer from the internet can begin at another stop of the same way.
      final a = way.points.indexOf(had.points.first), b = had.points.indexOf(way.points.first);
      same = a >= 0 || b >= 0;
      if (same) _shift = a >= 0 ? way.at[a] : -had.at[b];
    }
    _before = same ? _motion : null;
    _beforeTime = _liveTime;
    _since = now;
    _motion = motion;
    _liveTime = liveTime;
  }

  (double, double) _reach(double now, StripRule rule, double glide) {
    final here = _motion.stripAt(now, age: now.toInt() - _liveTime, rule: rule), old = _before;
    if (old == null) return here;
    final f = glide <= 0 ? 1.0 : (now - _since) / glide;
    if (f >= 1 || f < 0) {
      _before = null;
      return here;
    }
    final k = Curves.easeInOut.transform(f), was = old.stripAt(now, age: now.toInt() - _beforeTime, rule: rule);

    final a = was.$1 + _shift, b = was.$2 + _shift;
    return ((a + (here.$1 - a) * k).clamp(0, _motion.way.length), (b + (here.$2 - b) * k).clamp(0, _motion.way.length));
  }
}

/// What the scene has to know about the screen.
class VehicleView {
  const VehicleView({
    required this.camera,
    required this.free,
    required this.shapes,
    required this.look,
    required this.on,
    required this.own,
    required this.taken,
    this.names = const [],
    this.isBeyond,
  });

  final MapCamera camera;

  /// The part of the map that no panel covers: there the numbers should be.
  final Rect free;
  final Shapes shapes;
  final VehicleLook look;

  /// Which vehicles are shown at all.
  final bool Function(VehicleMark) on;

  /// The runs that matter now. The others are pale then.
  final Set<Run> own;

  /// What a number must not hide, and the names that it hides only where there is no other room.
  final List<Rect> taken, names;

  /// Whether the internet stands in for a timetable at a place, given as shares of the world.
  /// There only its vehicles are shown, and elsewhere only the others. Null: nowhere.
  final bool Function(double x, double y)? isBeyond;

  bool pale(VehicleMark v) => own.isNotEmpty && !own.contains(v.run);
}

class VehicleScene extends ChangeNotifier {
  final _marks = <Run, VehicleMark>{};
  final _ways = Expando<RouteWay>();

  /// What the motions were made with. With more places around the ways become better.
  Shapes? _shapes;
  VehicleView? _view;
  List<VehicleMark> _order = const [];
  double _drawn = 0, _arranged = 0;
  double? _zoom;
  bool _moving = false;

  /// The vehicles that can be seen, the important ones first.
  Iterable<VehicleMark> get shown => _order.where((v) => v._seen);

  /// The number of a line at this place of the screen.
  VehicleMark? at(Offset p) {
    for (final more in const [2.0, 9.0]) {
      for (final v in _order) {
        if (v.number?.inflate(more).contains(p) ?? false) return v;
      }
    }
    return null;
  }

  RouteWay _way(Timetable table, Shapes shapes, Pattern p) =>
      _ways[p] ??= RouteWay(table, p, shape: (i) => shapes.between(p.stops[i], p.stops[i + 1]));

  /// Makes the ways of these runs, a few in each frame: hundreds at once would hold up the screen.
  Future<void> prepare(Timetable table, Shapes shapes, Iterable<Run> runs) async {
    final clock = Stopwatch()..start();
    for (final run in runs) {
      _project(_way(table, shapes, table.patternOf(run)));
      if (clock.elapsedMicroseconds < 3000) continue;
      await Future<void>.delayed(const Duration(milliseconds: 4));
      clock.reset();
    }
  }

  /// Puts these runs on the map. Those that were there go on from where they are. The internet knew
  /// those of [far] at [farTime].
  void load(
    Timetable table,
    Shapes shapes,
    Iterable<Run> runs,
    LiveState Function(Run) live,
    double now, {
    List<FarRun> far = const [],
    int farTime = 0,
    List<(BookTrip, RunMotion)> booked = const [],
    int bookedTime = 0,
  }) {
    final gone = _marks.keys.toSet(), renewed = !identical(shapes, _shapes);
    _shapes = shapes;
    for (final run in runs) {
      gone.remove(run);
      final state = live(run), l = state[run], old = _marks[run];
      if (old != null && !renewed && identical(old._motion.live, l)) continue;
      final p = table.patternOf(run), motion = RunMotion(table, run, _way(table, shapes, p), live: l);
      if (old == null) {
        _marks[run] = VehicleMark(p.line, motion, state.time);
        continue;
      }
      old._go(motion, state.time, now);
    }
    for (final (:run, :online, :motion) in far) {
      gone.remove(run);
      final mark = _marks[run] ??= VehicleMark(online.line, motion, farTime);
      if (!identical(mark._motion, motion)) mark._go(motion, farTime, now);
      mark._isOld = now - farTime > LiveState.maxAge;
    }
    for (final (trip, motion) in booked) {
      gone.remove(motion.run);
      final mark = _marks[motion.run];
      if (mark == null) {
        _marks[motion.run] = VehicleMark(trip.line, motion, bookedTime);
      } else if (!identical(mark._motion.live, motion.live)) {
        mark._go(motion, bookedTime, now);
      }
    }
    gone.forEach(_marks.remove);
  }

  /// Draws for this screen from now on. Called while the map is built, so nobody is told.
  void show(VehicleView view, double now) {
    _view = view;
    _frame(now);
  }

  /// Moves everything to [now].
  void advance(double now) {
    _frame(now);
    notifyListeners();
  }

  /// Seconds until something has moved enough to be worth a new picture.
  double get pause {
    final v = _view;
    if (v == null || _order.isEmpty) return .5;
    if (_moving) return 1 / 30;
    // Trams make 14 metres a second at most.
    return (.35 / (14 * v.camera.pointsPerMetre)).clamp(1 / 30, .25);
  }

  void _frame(double now) {
    final view = _view;
    if (view == null) return;
    final past = (now - _drawn).clamp(0.0, 1.0), camera = view.camera, look = view.look;
    _drawn = now;
    final world = 256 * math.pow(2.0, camera.zoom).toDouble(), origin = camera.pixelOrigin;
    final screen = (Offset.zero & camera.nonRotatedSize).inflate(12), perMetre = camera.pointsPerMetre;
    int rank(VehicleMark v) => view.own.contains(v.run) ? -1 : v.line.mode.index;
    _order = [
      for (final v in _marks.values)
        if (view.on(v)) v,
    ]..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.run - b.run);
    for (final v in _order) {
      v._seen = false;
      if (!v._motion.runsAt(now)) continue;
      final (a, b) = v._reach(now, look.rule, look.glide);
      final way = v._motion.way, xy = _project(way);
      Offset on(int i) => Offset(xy[2 * i] * world - origin.dx, xy[2 * i + 1] * world - origin.dy);
      Offset at(double metres) {
        if (way.points.length == 1) return on(0);
        final i = way.after(metres).clamp(1, way.points.length - 1), size = way.at[i] - way.at[i - 1];
        return Offset.lerp(on(i - 1), on(i), size == 0 ? 0 : ((metres - way.at[i - 1]) / size).clamp(0.0, 1.0))!;
      }

      final middle = (a + b) / 2;
      if (view.isBeyond case final isBeyond? when !view.own.contains(v.run)) {
        final (lat, lon) = way.pointAt(middle);
        final (x, y) = Streets.project(lat, lon);
        if (isBeyond(x, y) != Beyond.isFar(v.run)) continue;
      }
      // Far outside, however the way bends.
      if (!screen.inflate((b - a) / 2 * perMetre * 1.05 + 40).contains(at(middle))) continue;
      final bare = [at(a)];
      void add(Offset p) {
        if ((p - bare.last).distanceSquared > .16) bare.add(p);
      }

      for (var i = way.after(a); i < way.points.length && way.at[i] < b; i++) {
        add(on(i));
      }
      add(at(b));
      v
        .._bare = bare
        .._box = _bounds(bare)
        .._seen = true;
      if (!screen.inflate(30).overlaps(v._box.inflate(1))) v._seen = false;
      v._middle = _length(bare) / 2;
    }
    // Where things stand is thought over now and then; in between they glide.
    final fresh = _zoom == null;
    if (fresh || now - _arranged >= .4 || now < _arranged || (camera.zoom - _zoom!).abs() > .05) {
      _arranged = now;
      _zoom = camera.zoom;
      _chooseLanes(look);
      _placeStrips(look, fresh ? 100 : past);
      _placeNumbers(view, screen);
    } else {
      _placeStrips(look, past);
    }
    _moveNumbers(fresh ? 100 : past);
  }

  /// The way in shares of the world, as the map counts.
  static final _projected = Expando<Float64List>();
  static Float64List _project(RouteWay way) => _projected[way] ??= () {
    final out = Float64List(way.points.length * 2);
    for (final (i, (lat, lon)) in way.points.indexed) {
      final (x, y) = Streets.project(lat, lon);
      out[2 * i] = x;
      out[2 * i + 1] = y;
    }
    return out;
  }();

  static Rect _bounds(List<Offset> p) {
    var a = p.first.dx, b = p.first.dy, c = a, d = b;
    for (final q in p) {
      if (q.dx < a) a = q.dx;
      if (q.dx > c) c = q.dx;
      if (q.dy < b) b = q.dy;
      if (q.dy > d) d = q.dy;
    }
    return Rect.fromLTRB(a, b, c, d);
  }

  static double _length(List<Offset> p) {
    var sum = 0.0;
    for (var i = 1; i < p.length; i++) {
      sum += (p[i] - p[i - 1]).distance;
    }
    return sum;
  }

  // Strips --------------------------------------------------------------------------------

  /// Of vehicles that go the same way at the same place each gets a lane of its own.
  void _chooseLanes(VehicleLook look) {
    final done = <VehicleMark>[], byRun = shown.toList()..sort((a, b) => a.run - b.run);
    for (final v in byRun) {
      final used = <int>{
        for (final u in done)
          if (u._box.inflate(5).overlaps(v._box.inflate(1)) && _together(v._bare, u._bare)) u._laneGoal,
      };
      var lane = 0;
      while (lane < look.lanes - 1 && used.contains(lane)) {
        lane++;
      }
      v._laneGoal = lane;
      done.add(v);
    }
  }

  /// Whether two strips cover each other and lead in the same direction.
  static bool _together(List<Offset> a, List<Offset> b) {
    for (final (p, way) in _walk(a, 14)) {
      for (var i = 0; i + 1 < b.length; i++) {
        final d = b[i + 1] - b[i], size = d.distanceSquared;
        if (size == 0) continue;
        final f = (((p - b[i]).dx * d.dx + (p - b[i]).dy * d.dy) / size).clamp(0.0, 1.0);
        if ((b[i] + d * f - p).distanceSquared < 25 && (way.dx * d.dx + way.dy * d.dy) > .5 * d.distance) return true;
      }
    }
    return a.length == 1 && b.length == 1 && (a.first - b.first).distanceSquared < 25;
  }

  /// Points along a line, [step] apart, with the direction there.
  static Iterable<(Offset, Offset)> _walk(List<Offset> line, double step) sync* {
    var left = 0.0;
    for (var i = 0; i + 1 < line.length; i++) {
      final d = line[i + 1] - line[i], size = d.distance;
      if (size == 0) continue;
      while (left <= size) {
        yield (line[i] + d * (left / size), d / size);
        left += step;
      }
      left -= size;
    }
  }

  void _placeStrips(VehicleLook look, double past) {
    final k = 1 - math.exp(-past / .2);
    _moving = false;
    for (final v in _order) {
      if (!v._seen) {
        v._lane = v._laneGoal.toDouble();
        continue;
      }
      v._lane += (v._laneGoal - v._lane) * k;
      if ((v._laneGoal - v._lane).abs() > .02 || v._before != null) _moving = true;
      final off = (look.sides ? look.side : 0) + v._lane * (look.width + 1.5);
      v._strip = off == 0 ? v._bare : _beside(v._bare, off);
    }
  }

  /// The line [off] points to the right of [line]. Its corners stay where the way turns.
  static List<Offset> _beside(List<Offset> line, double off) {
    if (line.length < 2) return line;
    final out = <Offset>[];
    for (var i = 0; i < line.length; i++) {
      final before = i == 0 ? Offset.zero : _unit(line[i] - line[i - 1]);
      final after = i == line.length - 1 ? Offset.zero : _unit(line[i + 1] - line[i]);
      final way = _unit(before + after), straight = i == 0 ? after : before;
      // Farther out in a corner, but not without end in a sharp one.
      final turn = math.max(.6, way.dx * straight.dx + way.dy * straight.dy);
      out.add(line[i] + Offset(-way.dy, way.dx) * (off / turn));
    }
    return out;
  }

  static Offset _unit(Offset d) => d.distanceSquared == 0 ? Offset.zero : d / d.distance;

  // Numbers -------------------------------------------------------------------------------

  static const _high = 19.0;

  /// The place [along] points behind the middle of a strip, and the direction there.
  static (Offset, Offset) _on(VehicleMark v, double along) {
    final line = v._strip;
    if (line.length < 2) return (line.first, const Offset(1, 0));
    var left = (v._middle + along).clamp(0.0, 2 * v._middle);
    for (var i = 0; i + 1 < line.length; i++) {
      final d = line[i + 1] - line[i], size = d.distance;
      if (size == 0) continue;
      if (left <= size || i + 2 == line.length) return (line[i] + d * math.min(1, left / size), d / size);
      left -= size;
    }
    return (line.last, const Offset(1, 0));
  }

  static Rect _chipAt(VehicleMark v, double along, double out) {
    final (p, d) = _on(v, along);
    return Rect.fromCenter(center: p + Offset(-d.dy, d.dx) * out, width: _Number.of(v.line.name).wide, height: _high);
  }

  /// Every number stands on its strip, as near to the middle as others let it. Where the strip
  /// is full it goes beside it, and a short line shows where it belongs.
  void _placeNumbers(VehicleView view, Rect screen) {
    final taken = [...view.taken], free = view.free;
    for (final v in shown) {
      final old = v._goal, half = v._middle;
      bool fits(Offset g, {double more = 1, bool names = false}) {
        final box = _chipAt(v, g.dx, g.dy).inflate(more);
        return box.left >= free.left &&
            box.right <= free.right &&
            box.top >= free.top &&
            box.bottom <= free.bottom &&
            !taken.any(box.overlaps) &&
            (names || !view.names.any(box.overlaps));
      }

      Iterable<Offset> places() sync* {
        for (var s = 6.0; s <= half; s += 6) {
          yield Offset(s, 0);
          yield Offset(-s, 0);
        }
        for (final out in const [_high + 3, -_high - 9, 2 * _high + 6, -2 * _high - 12]) {
          for (var s = 0.0; s <= math.min(half, 60); s += 10) {
            yield Offset(s, out);
            yield Offset(-s, out);
          }
        }
      }

      // The middle must be free by some margin, or the number would jump to and fro.
      v._goal = fits(Offset.zero, more: old == null || old == Offset.zero ? 1 : 5)
          ? Offset.zero
          : old != null && old.dx.abs() <= half && fits(old)
          ? old
          : places().where(fits).firstOrNull ?? places().where((g) => fits(g, names: true)).firstOrNull;
      if (v._goal case final g?) taken.add(_chipAt(v, g.dx, g.dy).inflate(1));
    }
  }

  void _moveNumbers(double past) {
    final k = 1 - math.exp(-past / .16);
    for (final v in _order) {
      if (!v._seen) {
        v._shown = 0;
        continue;
      }
      final goal = v._goal;
      if (goal != null) {
        // What comes into view stands at once where it belongs.
        final now = v._shown == 0 ? 1.0 : k;
        v
          .._along += (goal.dx - v._along) * now
          .._out += (goal.dy - v._out) * now;
        if ((goal.dx - v._along).abs() + (goal.dy - v._out).abs() > .5) _moving = true;
      }
      v._shown += ((goal == null ? 0 : 1) - v._shown) * k;
      if (goal == null ? v._shown < .02 : v._shown > .98) {
        v._shown = goal == null ? 0 : 1;
      } else {
        _moving = true;
      }
      v
        .._chip = _chipAt(v, v._along, v._out)
        .._foot = _on(v, v._along).$1;
    }
  }
}

extension on MapCamera {
  /// Points of the screen in a metre.
  double get pointsPerMetre => 256 * math.pow(2.0, zoom) / (40075016.7 * math.cos(center.latitude * math.pi / 180));
}

/// The number of a line, laid out once.
class _Number {
  _Number._(this.text) : wide = math.max(22, text.width + 11);

  final TextPainter text;
  final double wide;

  static final _all = <(String, Color), _Number>{};

  static _Number of(String name, [Color ink = Colors.white]) => _all[(name, ink)] ??= _Number._(
    TextPainter(
      text: TextSpan(
        text: name,
        style: TextStyle(fontFamily: 'Roboto', fontSize: 12.5, height: 1, fontWeight: FontWeight.w700, color: ink),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(),
  );
}

Color _colour(VehicleView view, VehicleMark v) {
  final c = colorOf(view.shapes, v.line);
  return view.pale(v) ? Color.lerp(c, Colors.white, .62)! : c;
}

/// The strips along the route, where each vehicle most likely is.
class VehiclesLayer extends StatelessWidget {
  const VehiclesLayer(this.scene, {super.key});

  final VehicleScene scene;

  // The strips must not catch the touches that are meant for a stop.
  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(size: Size.infinite, painter: _StripsPainter(scene)),
    ),
  );
}

class _StripsPainter extends CustomPainter {
  _StripsPainter(this.scene) : super(repaint: scene);

  final VehicleScene scene;

  @override
  void paint(Canvas canvas, Size size) {
    final view = scene._view;
    if (view == null) return;
    canvas.clipRect(Offset.zero & size);
    final wide = view.look.width;
    final brush = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    for (final v in scene.shown.toList().reversed) {
      final p = v._strip;
      if (p.length < 2) continue;
      final path = Path()..moveTo(p.first.dx, p.first.dy);
      for (final q in p.skip(1)) {
        path.lineTo(q.dx, q.dy);
      }
      final color = _colour(view, v);
      canvas
        ..drawPath(
          path,
          brush
            ..color = Colors.white
            ..strokeWidth = wide + 2.4,
        )
        ..drawPath(
          path,
          brush
            // Without live data it is only a guess by the timetable, and looks like one.
            ..color = v.live ? color : Color.alphaBlend(color.withValues(alpha: .5), Colors.white)
            ..strokeWidth = wide,
        );
    }
  }

  @override
  bool shouldRepaint(_StripsPainter old) => true;
}

/// The numbers of the lines on their strips. A touch opens the run.
class LabelsLayer extends StatelessWidget {
  const LabelsLayer(this.scene, {this.onVehicle, super.key});

  final VehicleScene scene;
  final ValueChanged<Run>? onVehicle;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTapUp: (d) {
      if (scene.at(d.localPosition) case final v?) onVehicle?.call(v.run);
    },
    excludeFromSemantics: true,
    child: RepaintBoundary(
      child: CustomPaint(size: Size.infinite, painter: _NumbersPainter(scene, onVehicle)),
    ),
  );
}

class _NumbersPainter extends CustomPainter {
  _NumbersPainter(this.scene, this.onVehicle) : super(repaint: scene);

  final VehicleScene scene;
  final ValueChanged<Run>? onVehicle;

  @override
  bool hitTest(Offset position) => scene.at(position) != null;

  @override
  void paint(Canvas canvas, Size size) {
    final view = scene._view;
    if (view == null) return;
    canvas.clipRect(Offset.zero & size);
    final marks = [
      for (final v in scene.shown.toList().reversed)
        if (v._shown > 0) v,
    ];
    // First all the lines from the strips to numbers beside them: they go below every number.
    for (final v in marks) {
      if (v._out.abs() <= 12) continue;
      final brush = Paint()..strokeWidth = 4;
      canvas
        ..drawLine(v._foot, v._chip.center, brush..color = Colors.white.withValues(alpha: v._shown))
        ..drawLine(
          v._foot,
          v._chip.center,
          brush
            ..color = _colour(view, v).withValues(alpha: v._shown)
            ..strokeWidth = 2,
        );
    }
    for (final v in marks) {
      final color = _colour(view, v), ink = view.pale(v) ? Hue.soft : inkOn(color), all = v._shown;
      final number = _Number.of(v.line.name, ink), box = v._chip;
      if (all < 1) canvas.saveLayer(box.inflate(2), Paint()..color = Color.fromRGBO(0, 0, 0, all));
      final round = RRect.fromRectAndRadius(box, const Radius.circular(6));
      canvas
        ..drawRRect(round, Paint()..color = Colors.white)
        ..drawRRect(round.deflate(1.6), Paint()..color = color);
      number.text.paint(canvas, box.center - Offset(number.text.width / 2, number.text.height / 2));
      if (all < 1) canvas.restore();
    }
  }

  @override
  SemanticsBuilderCallback get semanticsBuilder =>
      (_) => [
        for (final v in scene.shown)
          if (v.number case final box?)
            CustomPainterSemantics(
              rect: box,
              properties: SemanticsProperties(
                button: true,
                label:
                    '${modeName(v.line.mode)} ${v.line.name}, '
                    '${delayText(v._motion.delayAt(scene._drawn), live: v.live)}',
                textDirection: TextDirection.ltr,
                onTap: onVehicle == null ? null : () => onVehicle!(v.run),
              ),
            ),
      ];

  @override
  bool shouldRepaint(_NumbersPainter old) => true;
}
