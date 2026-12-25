import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import '../logic/boards.dart';
import '../logic/clock.dart';
import '../logic/data.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

/// The express mode: the next departures beside the stops, without a tap. A board is as small
/// as can be: the line, one letter for where it goes, and the minutes until it leaves.

enum BoardSide { above, below, right, left }

/// Where a board stands and how many departures it has room for.
class MapBoard {
  const MapBoard(this.place, this.at, this.box, this.side, this.rows);

  /// Sizes at normal letters.
  static const wide = 82.0, line = 22.0, edge = 1.0;

  /// Between the stop and its board.
  static const gap = 11.0;

  /// With less room than for all its departures a board has so many.
  static const few = 2;

  final PlaceRef place;

  /// The stop on the screen.
  final Offset at;
  final Rect box;
  final BoardSide side;
  final int rows;

  /// The same board after the map has moved.
  MapBoard to(Offset at) => MapBoard(place, at, box.shift(at - this.at), side, rows);

  static Size sizeOf(int rows, double scale) => Size(wide, line * rows + 2 * edge) * scale;

  static Rect _boxAt(Offset at, Size size, BoardSide side) =>
      switch (side) {
        BoardSide.above => Offset(at.dx - size.width / 2, at.dy - gap - size.height),
        BoardSide.below => Offset(at.dx - size.width / 2, at.dy + gap),
        BoardSide.right => Offset(at.dx + gap, at.dy - size.height / 2),
        BoardSide.left => Offset(at.dx - gap - size.width, at.dy - size.height / 2),
      } &
      size;

  /// Gives every stop a board, a smaller one, or none, in the order of [stops]. Nothing covers
  /// [busy], another board or a stop that has one. [rows] says how many departures there are;
  /// a board that was there before keeps its side if it can.
  static List<MapBoard> arrange({
    required List<(PlaceRef, Offset)> stops,
    required Map<PlaceRef, int> rows,
    required Rect free,
    required List<Rect> busy,
    required double scale,
    required int most,
    Map<PlaceRef, MapBoard> had = const {},
  }) {
    final out = <MapBoard>[];
    bool fits(Rect box) =>
        box.left >= free.left &&
        box.right <= free.right &&
        box.top >= free.top &&
        box.bottom <= free.bottom &&
        !busy.any(box.overlaps) &&
        !out.any((b) => b.box.inflate(5).overlaps(box) || box.inflate(6).contains(b.at));
    for (final (place, at) in stops) {
      if (out.length == most) break;
      final n = rows[place] ?? 0;
      if (n == 0 || out.any((b) => b.box.inflate(3).contains(at)) || busy.any((r) => r.contains(at))) continue;
      final before = had[place]?.side;
      () {
        for (final rows in [n, if (n > few) few]) {
          final size = sizeOf(rows, scale);
          for (final side in [?before, ...BoardSide.values]) {
            final box = _boxAt(at, size, side);
            if (fits(box)) return out.add(MapBoard(place, at, box, side, rows));
          }
        }
      }();
    }
    return out;
  }
}

/// The boards on the map. They stay at their stops while the map moves, and come, go and
/// change sides in a glide.
class BoardsLayer extends StatefulWidget {
  const BoardsLayer({
    required this.boards,
    required this.rows,
    required this.screen,
    required this.scale,
    required this.glide,
    required this.onTap,
    super.key,
  });

  final List<MapBoard> boards;
  final Map<PlaceRef, List<BoardRow>> rows;

  /// Where a place is on the screen now, also one whose board is just leaving.
  final Offset Function(PlaceRef) screen;
  final double scale;

  /// Seconds.
  final double glide;
  final ValueChanged<PlaceRef> onTap;

  @override
  State<BoardsLayer> createState() => _BoardsLayerState();
}

/// A board on its way: its box, seen from the stop, and how much of it is there.
class _Moving {
  _Moving(this.to) : from = to;

  Rect from, to;
  double way = 1, seen = 0;
  bool stays = true;

  /// The board itself, made anew only with new departures: the map moves in every frame.
  BoardCard? card;
  (List<BoardRow>, int, double, double)? _of;

  void show((List<BoardRow>, int, double, double) what, BoardCard Function(List<BoardRow>) make) {
    if (what == _of) return;
    _of = what;
    card = make(what.$1.take(what.$2).toList());
  }

  Rect get box => Rect.lerp(from, to, Curves.easeInOut.transform(way))!;
  bool get still => way == 1 && seen == (stays ? 1 : 0);

  void go(Rect box) {
    if ((box.topLeft - to.topLeft).distance < .5 && (box.bottomRight - to.bottomRight).distance < .5) return;
    from = this.box;
    to = box;
    way = 0;
  }

  void advance(double part) {
    way = (way + part).clamp(0, 1);
    seen = (seen + (stays ? part : -part)).clamp(0, 1);
  }
}

class _BoardsLayerState extends State<BoardsLayer> with SingleTickerProviderStateMixin {
  final _moving = <PlaceRef, _Moving>{};
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _take();
  }

  @override
  void didUpdateWidget(BoardsLayer old) {
    super.didUpdateWidget(old);
    _take();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  void _take() {
    for (final m in _moving.values) {
      m.stays = false;
    }
    for (final b in widget.boards) {
      final box = b.box.shift(-b.at);
      (_moving[b.place] ??= _Moving(box))
        ..go(box)
        ..stays = true
        ..show(
          (widget.rows[b.place]!, b.rows, widget.scale, widget.glide),
          (rows) => BoardCard(
            b.place,
            rows,
            widget.scale,
            glide: Duration(milliseconds: (widget.glide * 1000).round()),
            onTap: () => widget.onTap(b.place),
          ),
        );
    }
    if (!_ticker.isActive && _moving.values.any((m) => !m.still)) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration t) {
    final passed = (t - _last).inMicroseconds / 1e6;
    _last = t;
    // Whoever wants no movement on the phone gets none here.
    final part = widget.glide <= 0 || MediaQuery.disableAnimationsOf(context) ? 1.0 : passed / widget.glide;
    setState(() {
      for (final m in _moving.values) {
        m.advance(part);
      }
      _moving.removeWhere((_, m) => !m.stays && m.seen == 0);
    });
    if (_moving.values.every((m) => m.still)) _ticker.stop();
  }

  @override
  Widget build(BuildContext context) {
    final placed = [for (final e in _moving.entries) (e.key, e.value, widget.screen(e.key))];
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(painter: _Tails([for (final (_, m, at) in placed) (at, m.box.shift(at), m.seen)])),
          ),
        ),
        for (final (place, m, at) in placed)
          Positioned.fromRect(
            key: ValueKey(place),
            rect: m.box.shift(at),
            child: IgnorePointer(
              ignoring: !m.stays,
              child: Opacity(opacity: Curves.easeOut.transform(m.seen), child: m.card),
            ),
          ),
      ],
    );
  }
}

/// The next departures at a stop, small enough to stand on the map.
class BoardCard extends StatelessWidget {
  const BoardCard(this.place, this.rows, this.scale, {required this.glide, required this.onTap, super.key});

  final PlaceRef place;
  final List<BoardRow> rows;
  final double scale;
  final Duration glide;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: '${shortName(place.name)}. ${rows.map(BoardLine.spoken).join(', ')}',
      excludeSemantics: true,
      onTap: onTap,
      child: MediaQuery.withNoTextScaling(
        // The departures stand on the map by themselves, nothing lies behind them.
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(8),
            child: Stack(
              children: [
                // A departure that has left makes room, the others move up.
                for (final (i, r) in rows.indexed)
                  AnimatedPositioned(
                    key: ValueKey((r.departure.run, r.departure.stop)),
                    duration: glide,
                    curve: Curves.easeInOut,
                    left: 0,
                    right: 0,
                    top: (MapBoard.edge + i * MapBoard.line) * scale,
                    height: MapBoard.line * scale,
                    child: _Appearing(glide, child: BoardLine(place, r, scale)),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One departure as the express mode writes it, a badge in the colour of the line: its number,
/// and in a white field one letter for where it goes and the minutes until it leaves, in a colour
/// that tells how sure they are.
class BoardLine extends StatelessWidget {
  const BoardLine(this.place, this.row, this.scale, {super.key});

  final PlaceRef place;
  final BoardRow row;
  final double scale;

  static int _minutes(BoardRow r) => (r.time - now()).clamp(0, 1 << 30) ~/ 60;

  /// The departure as it is read out.
  static String spoken(BoardRow r) =>
      '${r.departure.line.name} ${shortName(r.departure.headsign)} '
      '${r.cancelled ? 'отменён' : (_minutes(r) == 0 ? 'сейчас' : 'через ${minutes(r.time - now())}')}';

  static Color _ink(BoardRow r) =>
      r.cancelled ? Hue.badText : (!r.live ? Hue.soft : (r.delay >= 60 ? Hue.late : Hue.good));

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), d = row.departure;
    final side = m.directions(place).side(d.line, d.headsign);
    final back = colorOf(m.shapes, d.line);
    return Container(
      margin: EdgeInsets.symmetric(vertical: scale),
      padding: EdgeInsets.only(right: scale),
      decoration: BoxDecoration(
        color: back,
        borderRadius: BorderRadius.circular(7 * scale),
        border: Border.all(color: Colors.black, width: 1.5 * scale),
        boxShadow: const [BoxShadow(color: Color(0x40000000), blurRadius: 3, offset: Offset(0, 1))],
      ),
      child: Row(
        children: [
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 2 * scale),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  d.line.name,
                  maxLines: 1,
                  style: TextStyle(fontSize: 12.5 * scale, fontWeight: FontWeight.w700, color: inkOn(back)),
                ),
              ),
            ),
          ),
          Container(
            width: 44 * scale,
            height: 15 * scale,
            padding: EdgeInsets.symmetric(horizontal: 3 * scale),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(5 * scale),
              border: Border.all(color: Colors.black, width: scale),
            ),
            child: Row(
              children: [
                Text(
                  side == null ? '' : m.store.express.letters.of(side),
                  style: TextStyle(
                    fontSize: 11.5 * scale,
                    height: 1.1,
                    fontWeight: FontWeight.w700,
                    color: Colors.black,
                  ),
                ),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      row.cancelled ? '×' : '${_minutes(row)}',
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12.5 * scale,
                        height: 1.1,
                        fontWeight: FontWeight.w700,
                        color: _ink(row),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Appearing extends StatelessWidget {
  const _Appearing(this.time, {required this.child});

  final Duration time;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
    tween: Tween(begin: 0.0, end: 1.0),
    duration: time,
    builder: (_, seen, child) => Opacity(opacity: seen, child: child),
    child: child,
  );
}

/// Short lines from the stops to their boards.
class _Tails extends CustomPainter {
  const _Tails(this.boards);

  final List<(Offset, Rect, double)> boards;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (at, box, seen) in boards) {
      final end = Offset(at.dx.clamp(box.left + 8, box.right - 8), at.dy.clamp(box.top + 8, box.bottom - 8));
      final way = end - at;
      if (way.distance < 6) continue;
      canvas.drawLine(
        at + way / way.distance * 6,
        end,
        Paint()
          ..color = Hue.soft.withValues(alpha: seen)
          ..strokeWidth = 2,
      );
    }
  }

  @override
  bool shouldRepaint(_Tails old) => true;
}
