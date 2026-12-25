import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import 'theme.dart';

/// Streets, water, green and names, drawn on the phone from data of its own: sharp at every
/// zoom and without internet. The ground is drawn once into images, square by square, at the
/// resolution of the screen; while a zoom gesture runs, the images are scaled, and as soon as
/// it rests, new ones are drawn. Names are drawn afresh in every frame, never cut or scaled.
class StreetLayer extends StatefulWidget {
  const StreetLayer({required this.streets, this.rails = true, this.taken, this.busy, super.key});

  final Streets streets;

  /// Tracks can be left out where the app draws its own.
  final bool rails;

  /// Where other things stand on the screen: names that touch them are left out.
  final ValueListenable<List<Rect>>? taken;

  /// True for the moments in which nothing should be drawn, because something else moves.
  final bool Function()? busy;

  @override
  State<StreetLayer> createState() => _StreetLayerState();
}

class _StreetLayerState extends State<StreetLayer> {
  StreetSheets? _sheets;

  @override
  void didUpdateWidget(StreetLayer old) {
    super.didUpdateWidget(old);
    if (old.streets != widget.streets || old.rails != widget.rails) _drop();
  }

  void _drop() {
    _sheets?.dispose();
    _sheets = null;
  }

  @override
  void dispose() {
    _drop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final camera = MapCamera.of(context), ratio = MediaQuery.devicePixelRatioOf(context);
    final text = (MediaQuery.textScalerOf(context).scale(10) / 10).clamp(1.0, 1.3);
    if (_sheets?.ratio != ratio || _sheets?.textScale != text) _drop();
    final sheets = _sheets ??= StreetSheets(
      widget.streets,
      ratio,
      textScale: text,
      rails: widget.rails,
      busy: () => mounted && (widget.busy?.call() ?? false),
    );
    if (camera.size.isEmpty || !camera.size.isFinite) return const SizedBox.shrink();
    final origin = camera.pixelOrigin;
    final view = StreetView(camera.zoom, origin.dx, origin.dy, camera.size);
    sheets.show(view);
    return SizedBox.fromSize(
      size: camera.size,
      child: RepaintBoundary(child: CustomPaint(painter: _StreetPainter(sheets, view, widget.taken))),
    );
  }
}

class _StreetPainter extends CustomPainter {
  _StreetPainter(this.sheets, this.view, this.taken) : super(repaint: Listenable.merge([sheets, taken]));

  final StreetSheets sheets;
  final StreetView view;
  final ValueListenable<List<Rect>>? taken;

  @override
  void paint(Canvas canvas, Size size) => sheets.paint(canvas, view, taken?.value ?? const []);

  @override
  bool shouldRepaint(_StreetPainter old) => old.view != view || old.sheets != sheets || old.taken != taken;
}

/// What the camera sees: [x] and [y] are the upper left corner in logical pixels of the world.
@immutable
class StreetView {
  const StreetView(this.zoom, this.x, this.y, this.size);

  final double zoom, x, y;
  final Size size;

  Rect get rect => Offset(x, y) & size;

  @override
  bool operator ==(Object other) =>
      other is StreetView && other.zoom == zoom && other.x == x && other.y == y && other.size == size;

  @override
  int get hashCode => Object.hash(zoom, x, y, size);
}

/// The drawn squares of the map at one zoom.
class _Sheet {
  _Sheet(this.zoom);

  final double zoom;

  /// The least recently seen first.
  final images = <(int, int), ui.Image>{};
  final asked = <(int, int)>{};

  /// Those that show the map as it was before more of it came.
  final stale = <(int, int)>{};

  void dispose() {
    for (final i in images.values) {
      i.dispose();
    }
    images.clear();
  }
}

/// Draws the squares, keeps them, and gives them back when the memory is needed.
class StreetSheets extends ChangeNotifier {
  StreetSheets(Streets streets, this.ratio, {this.textScale = 1, bool rails = true, this.busy})
    : ground = StreetGround(streets, rails: rails),
      side = (256 * ratio).round() {
    names = StreetNames(ground, ratio, textScale);
    streets.listeners.add(_renew);
  }

  /// Another part of the map has come: what shows it is drawn anew, and stays until then. Where finer
  /// levels than those of [zooms] are drawn it changes nothing, and nothing is drawn again.
  void _renew((double, double, double, double) area, Set<int>? zooms) {
    bool shows(double zoom, Rect r) =>
        zooms == null || ground.parts(zoom, r).any((p) => p.$3 || zooms.contains(p.$1.zoom));
    final (west, north, east, south) = area;
    for (final sheet in _sheets) {
      final k = 256 * math.pow(2, sheet.zoom) * ratio / side;
      final changed = Rect.fromLTRB(west * k, north * k, east * k, south * k).inflate(.1), size = side / ratio;
      for (final at in sheet.asked.toList()) {
        if (!changed.overlaps(Rect.fromLTWH(at.$1.toDouble(), at.$2.toDouble(), 1, 1))) continue;
        if (!shows(sheet.zoom, Rect.fromLTWH(at.$1 * size, at.$2 * size, size, size))) continue;
        sheet.asked.remove(at);
        sheet.stale.add(at);
      }
    }
    if (_farView case final f? when shows(f.zoom, f.rect)) _farStale = true;
    names.isStale = true;
    _wake();
    notifyListeners();
  }

  final double ratio, textScale;
  final bool Function()? busy;
  final StreetGround ground;
  late final StreetNames names;

  /// Side of a square in pixels of the screen.
  final int side;

  /// Limit for all images together. A screen needs up to 15 squares of about 2 MB.
  static const limit = 72 << 20;

  /// The current sheet is the last; the one before stays until the current one is complete.
  final _sheets = <_Sheet>[];
  StreetView? _view;
  Timer? _rest, _work;
  Iterator<void>? _job;
  bool _gone = false;

  /// Squares that are being turned into images just now.
  int _open = 0;

  /// Time since the last movement. While the map moves, most of each frame belongs to that.
  final _still = Stopwatch()..start();
  bool get _moving => _still.elapsedMilliseconds < 50;

  /// A wide view of little detail, seen while there is nothing better.
  ui.Image? _far;
  StreetView? _farView;
  bool _farAsked = false;

  /// The map has changed since then. Until a new one is there the old one is better than nothing.
  bool _farStale = false;

  int get _squareBytes => side * side * 4;
  int get bytes =>
      _sheets.fold(0, (n, s) => n + s.images.length * _squareBytes) +
      (_far == null ? 0 : _far!.width * _far!.height * 4);

  /// Whether everything that the camera sees is drawn as sharp as the screen allows.
  bool get isComplete {
    final v = _view;
    return v != null &&
        _sheets.isNotEmpty &&
        _sheets.last.zoom == v.zoom &&
        _missing(_sheets.last, v, stale: true).isEmpty &&
        names.fits(v);
  }

  /// The camera moved.
  void show(StreetView view) {
    final before = _view;
    if (before == view) return;
    if (before != null) _still.reset();
    _view = view;
    final sheet = _sheets.lastOrNull;
    if (sheet == null) {
      _sheets.add(_Sheet(view.zoom));
    } else if (sheet.zoom != view.zoom) {
      if (before?.zoom != view.zoom) {
        _rest?.cancel();
        _rest = Timer(const Duration(milliseconds: 90), _settle);
      }
      // A long way in one gesture: do not let the picture become a blur.
      if ((sheet.zoom - view.zoom).abs() > .9) _begin(view.zoom);
    } else {
      _rest?.cancel();
    }
    _wake();
  }

  void _settle() {
    final v = _view;
    if (v != null && _sheets.last.zoom != v.zoom) _begin(v.zoom);
    _wake();
  }

  void _begin(double zoom) {
    // The half-done sheet in between is worth less than the complete one before it.
    while (_sheets.length > 1) {
      final less = _sheets[0].images.length > _sheets[1].images.length ? 1 : 0;
      _sheets.removeAt(less).dispose();
    }
    _sheets.add(_Sheet(zoom));
  }

  // Work between the frames ---------------------------------------------------------------

  void _wake() {
    if (_gone || _work != null) return;
    _work = Timer(Duration(milliseconds: _moving ? 3 : 0), _step);
  }

  void _step() {
    _work = null;
    if (_gone) return;
    if (busy?.call() ?? false) {
      _work = Timer(const Duration(milliseconds: 30), _step);
      return;
    }
    final clock = Stopwatch()..start();
    while (clock.elapsedMicroseconds < 4000) {
      final job = _job ??= _next()?.iterator;
      if (job == null) return;
      if (!job.moveNext()) _job = null;
    }
    _wake();
  }

  Iterable<void>? _next() {
    final v = _view;
    if (v == null || _sheets.isEmpty) return null;
    final sheet = _sheets.last, still = sheet.zoom == v.zoom;
    // Zooming out would ask for ever more squares that nobody will see at rest.
    if (_open < (_moving ? 1 : 2) && (still || v.zoom > sheet.zoom - .3 && bytes + _squareBytes < limit)) {
      final square = _missing(sheet, v, stale: true).where((s) => !sheet.asked.contains(s)).firstOrNull;
      if (square != null) return _drawSquare(sheet, square);
    }
    if (still && !names.fits(v, 50)) return names.place(v, notifyListeners);
    if (_open > 0 || !still) return null;
    if (!_farFits(v) && !_farAsked) return _drawFar(v);
    // What comes into sight next.
    if (bytes + _squareBytes < limit) {
      final square = _missing(sheet, v, more: 150, stale: true).where((s) => !sheet.asked.contains(s)).firstOrNull;
      if (square != null) return _drawSquare(sheet, square);
    }
    return null;
  }

  /// Squares that [v] needs and that are not there yet, from the middle outwards.
  /// With [stale] also those that have to be drawn again.
  List<(int, int)> _missing(_Sheet sheet, StreetView v, {double more = 0, bool stale = false}) {
    final k = math.pow(2, sheet.zoom - v.zoom) * ratio / side;
    final r = v.rect.inflate(more), out = <(int, int)>[];
    for (var y = (r.top * k).floor(); y < r.bottom * k; y++) {
      for (var x = (r.left * k).floor(); x < r.right * k; x++) {
        if (!sheet.images.containsKey((x, y)) || stale && sheet.stale.contains((x, y))) out.add((x, y));
      }
    }
    final mx = r.center.dx * k - .5, my = r.center.dy * k - .5;
    double way((int, int) s) => (s.$1 - mx) * (s.$1 - mx) + (s.$2 - my) * (s.$2 - my);
    return out..sort((a, b) => way(a).compareTo(way(b)));
  }

  Iterable<void> _drawSquare(_Sheet sheet, (int, int) at) sync* {
    sheet.asked.add(at);
    sheet.stale.remove(at);
    final size = side / ratio;
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder)..scale(ratio);
    yield* ground.draw(canvas, sheet.zoom, Rect.fromLTWH(at.$1 * size, at.$2 * size, size, size));
    final picture = recorder.endRecording();
    if (!_sheets.contains(sheet)) {
      picture.dispose();
      return;
    }
    _open++;
    picture.toImage(side, side).then((image) {
      picture.dispose();
      _open--;
      if (_gone || !_sheets.contains(sheet)) return image.dispose();
      sheet.images.remove(at)?.dispose();
      sheet.images[at] = image;
      _tidy();
      notifyListeners();
      _wake();
    });
  }

  void _tidy() {
    final v = _view!;
    if (_sheets.length > 1 && _missing(_sheets.last, v).isEmpty) _sheets.removeAt(0).dispose();
    for (final sheet in _sheets) {
      if (bytes <= limit) return;
      final k = math.pow(2, sheet.zoom - v.zoom) * ratio / side, r = v.rect;
      for (final at in [...sheet.images.keys]) {
        if (bytes <= limit) return;
        final seen = at.$1 + 1 > r.left * k && at.$1 < r.right * k && at.$2 + 1 > r.top * k && at.$2 < r.bottom * k;
        if (seen && sheet == _sheets.last) continue;
        sheet.images.remove(at)!.dispose();
        sheet.asked.remove(at);
        sheet.stale.remove(at);
      }
    }
  }

  // The view from afar: four screens wide and high, in the size of one -----------------------

  bool _farFits(StreetView v) {
    final f = _farView;
    if (_far == null || f == null || _farStale) return false;
    final k = math.pow(2, f.zoom - v.zoom), r = v.rect;
    if (k < .2 || k > .75) return false;
    return f.rect.contains(r.inflate(r.shortestSide * .4).topLeft * k.toDouble()) &&
        f.rect.contains(r.inflate(r.shortestSide * .4).bottomRight * k.toDouble());
  }

  Iterable<void> _drawFar(StreetView v) sync* {
    _farAsked = true;
    _farStale = false;
    final c = v.rect.center / 4;
    final view = StreetView(v.zoom - 2, c.dx - v.size.width / 2, c.dy - v.size.height / 2, v.size);
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
    yield* ground.draw(canvas, view.zoom, view.rect);
    final picture = recorder.endRecording();
    _open++;
    picture.toImage(v.size.width.ceil(), v.size.height.ceil()).then((image) {
      picture.dispose();
      _open--;
      _farAsked = false;
      if (_gone) return image.dispose();
      _far?.dispose();
      _far = image;
      _farView = view;
      _wake();
    });
  }

  // One frame ------------------------------------------------------------------------------

  static final _sharp = Paint()..filterQuality = FilterQuality.none;
  static final _soft = Paint()
    ..filterQuality = FilterQuality.low
    ..isAntiAlias = false;

  void paint(Canvas canvas, StreetView v, [List<Rect> taken = const []]) {
    canvas.save();
    canvas.clipRect(Offset.zero & v.size);
    canvas.drawColor(Hue.land, BlendMode.src);
    // From here on in pixels of the screen, so that a square covers exactly its own.
    canvas.scale(1 / ratio);
    final ox = (v.x * ratio).roundToDouble(), oy = (v.y * ratio).roundToDouble();
    if (_sheets.isNotEmpty) {
      final missing = _sheets.last.zoom != v.zoom || _missing(_sheets.last, v).isNotEmpty;
      if (_far case final far? when missing) {
        final f = _farView!, k = math.pow(2, v.zoom - f.zoom) * ratio;
        canvas.drawImageRect(
          far,
          Offset.zero & Size(far.width.toDouble(), far.height.toDouble()),
          Rect.fromLTWH(f.x * k - ox, f.y * k - oy, far.width * k.toDouble(), far.height * k.toDouble()),
          _soft,
        );
      }
      for (final sheet in _sheets) {
        if (!missing && sheet != _sheets.last) continue;
        final k = math.pow(2, v.zoom - sheet.zoom) * side;
        final w = v.size.width * ratio, h = v.size.height * ratio;
        for (var y = (oy / k).floor(); y * k - oy < h; y++) {
          for (var x = (ox / k).floor(); x * k - ox < w; x++) {
            final image = sheet.images.remove((x, y));
            if (image == null) continue;
            sheet.images[(x, y)] = image;
            if (sheet.zoom == v.zoom) {
              canvas.drawImage(image, Offset(x * k - ox, y * k - oy), _sharp);
              continue;
            }
            // Whole pixels at the edges, so that no seam shows between two squares.
            canvas.drawImageRect(
              image,
              Rect.fromLTWH(0, 0, side.toDouble(), side.toDouble()),
              Rect.fromLTRB(
                (x * k - ox).roundToDouble(),
                (y * k - oy).roundToDouble(),
                ((x + 1) * k - ox).roundToDouble(),
                ((y + 1) * k - oy).roundToDouble(),
              ),
              _soft,
            );
          }
        }
      }
    }
    names.paint(canvas, v, ox, oy, taken);
    canvas.restore();
  }

  @override
  void dispose() {
    _gone = true;
    ground.streets.listeners.remove(_renew);
    _rest?.cancel();
    _work?.cancel();
    for (final s in _sheets) {
      s.dispose();
    }
    _sheets.clear();
    _far?.dispose();
    names.dispose();
    super.dispose();
  }
}

// The ground ---------------------------------------------------------------------------------

const _forest = Color(0xFFD9E8DA), _green = Color(0xFFE1EEDF), _water = Color(0xFFC0DCE8);
const _built = Color(0xFFE7ECEC), _building = Color(0xFFDAE1E2), _plaza = Color(0xFFF8FAFA);
const _white = Color(0xFFFFFFFF), _edge = Color(0xFFCFD9DB);
const _main = Color(0xFFFFFCF3), _mainEdge = Color(0xFFDAD6C8);
const _fast = Color(0xFFFCEFD2), _fastEdge = Color(0xFFDFCDA6);
const _path = Color(0xFFCDD5CC), _platform = Color(0xFFCBD5D8);
const _track = Color(0xFFA9BABF), _closed = Color(0xFFD8B49A);

/// A width that changes with the zoom: pairs of zoom and logical pixels. 0 means not shown.
double _width(List<double> stops, double zoom) {
  if (zoom < stops[0]) return 0;
  for (var i = 2; i < stops.length; i += 2) {
    if (zoom <= stops[i]) {
      final t = (zoom - stops[i - 2]) / (stops[i] - stops[i - 2]);
      return stops[i - 1] + (stops[i + 1] - stops[i - 1]) * t;
    }
  }
  return stops.last;
}

class _Road {
  const _Road(this.kind, this.fill, this.edge, this.widths);

  final StreetKind kind;
  final Color fill, edge;
  final List<double> widths;

  double width(double zoom) => _width(widths, zoom);
}

/// The small ones first: the large ones lie above them.
const _roads = [
  _Road(StreetKind.drive, _white, _edge, [16, 1.4, 17, 3, 18, 6]),
  _Road(StreetKind.service, _white, _edge, [14.3, .8, 15, 1.5, 16, 3, 17, 5.4, 18, 10]),
  _Road(StreetKind.walk, _white, _edge, [12.9, .7, 14, 1.6, 15, 3.4, 16, 6, 17, 10, 18, 18]),
  _Road(StreetKind.street, _white, _edge, [12.9, .7, 14, 1.6, 15, 3.4, 16, 6, 17, 10, 18, 18]),
  _Road(StreetKind.tertiary, _white, _edge, [10.2, .5, 12, 1.1, 13, 1.7, 14, 2.9, 15, 4.6, 16, 7.4, 17, 12, 18, 21]),
  _Road(StreetKind.link, _fast, _fastEdge, [11, .6, 13, 1.4, 14, 2.4, 15, 4, 16, 6.4, 17, 10, 18, 18]),
  _Road(StreetKind.secondary, _main, _mainEdge, [
    ...[10.2, .8, 12, 1.6, 13, 2.4, 14, 3.6, 15, 5.4, 16, 8.4, 17, 13.5, 18, 24],
  ]),
  _Road(StreetKind.primary, _main, _mainEdge, [
    ...[8, .5, 10, 1.1, 12, 2.1, 13, 2.9, 14, 4.2, 15, 6, 16, 9, 17, 14, 18, 25],
  ]),
  _Road(StreetKind.trunk, _fast, _fastEdge, [
    ...[8, .8, 10, 1.5, 12, 2.4, 13, 3.2, 14, 4.4, 15, 6.2, 16, 9.4, 17, 14.5, 18, 26],
  ]),
  _Road(StreetKind.motorway, _fast, _fastEdge, [
    ...[8, 1.1, 10, 1.9, 12, 2.8, 13, 3.6, 14, 4.8, 15, 6.6, 16, 10, 17, 15.5, 18, 28],
  ]),
];

/// Draws everything but the names.
class StreetGround {
  StreetGround(this.streets, {this.rails = true});

  final Streets streets;
  final bool rails;

  /// Shapes made of the tiles seen last, ready to be drawn at any zoom.
  final _paths = <StreetTile, Map<int, ui.Path?>>{};
  static const _keep = 220;

  ui.Path? _pathOf(StreetTile tile, StreetKind kind, StreetDeck deck) {
    final own = _paths[tile] ??= {};
    return own.putIfAbsent(kind.id | deck.index << 6, () {
      final s = tile.shapes(kind, deck);
      if (s == null) return null;
      final path = ui.Path(), p = s.points, area = kind.isArea;
      for (var i = 0; i < s.length; i++) {
        final from = s.start(i), to = s.ends[i];
        path.moveTo(p[from], p[from + 1]);
        for (var k = from + 2; k < to; k += 2) {
          path.lineTo(p[k], p[k + 1]);
        }
        if (area) path.close();
      }
      return path;
    });
  }

  /// The levels that show [r] at this zoom, each with the parts of [r] that it covers: the finest
  /// that is there. The last flag tells that the level only stands in, where nothing is complete.
  List<(StreetLevel, List<Rect>, bool)> parts(double zoom, Rect r) {
    final out = <(StreetLevel, List<Rect>, bool)>[];
    var rest = [r];
    for (final level in streets.levels.reversed) {
      if (zoom < level.from) continue;
      final k = 256 * math.pow(2, zoom - level.zoom).toDouble(), own = <Rect>[];
      for (final (x0, y0, x1, y1) in level.covers) {
        final area = Rect.fromLTRB(x0 * k, y0 * k, x1 * k, y1 * k);
        if (!area.overlaps(r)) continue;
        own.addAll([
          for (final x in rest)
            if (x.overlaps(area)) x.intersect(area),
        ]);
        rest = [for (final x in rest) ..._without(x, area)];
      }
      if (own.isNotEmpty) out.add((level, own, false));
      if (rest.isEmpty) return out;
    }
    final own = streets.levels.lastWhere((l) => l.areas.isEmpty && zoom >= l.from, orElse: () => streets.levels.first);
    return out..add((own, rest, true));
  }

  /// What is left of [r] without [hole].
  static List<Rect> _without(Rect r, Rect hole) {
    if (!r.overlaps(hole)) return [r];
    final h = r.intersect(hole);
    return [
      Rect.fromLTRB(r.left, r.top, r.right, h.top),
      Rect.fromLTRB(r.left, h.bottom, r.right, r.bottom),
      Rect.fromLTRB(r.left, h.top, h.left, h.bottom),
      Rect.fromLTRB(h.right, h.top, r.right, h.bottom),
    ].where((x) => x.width > 0 && x.height > 0).toList();
  }

  /// Draws the part [r] of the world, in logical pixels at [zoom], to the origin of [canvas].
  /// Between two steps other work may run.
  Iterable<void> draw(Canvas canvas, double zoom, Rect r) sync* {
    canvas.drawRect(Offset.zero & r.size, Paint()..color = Hue.land);
    for (final (level, own, standsIn) in parts(zoom, r)) {
      canvas.save();
      final path = ui.Path();
      for (final x in own) {
        path.addRect(x.shift(-r.topLeft));
      }
      canvas.clipPath(path, doAntiAlias: false);
      yield* _drawLevel(canvas, zoom, r, level);
      if (standsIn) _fade(canvas, zoom, r);
      canvas.restore();
    }
    if (_paths.length > _keep) {
      for (final t in _paths.keys.take(_paths.length - _keep).toList()) {
        _paths.remove(t);
      }
    }
  }

  /// Where the data end, the map becomes empty ground little by little.
  void _fade(Canvas canvas, double zoom, Rect r) {
    final k = 256 * math.pow(2, zoom).toDouble();
    final (west, north, east, south) = streets.area;
    final area = Rect.fromLTRB(west * k, north * k, east * k, south * k).shift(-r.topLeft);
    final here = Offset.zero & r.size, wide = area.width * Streets.fading;
    if (area.deflate(wide).intersect(here) == here) return;
    for (final (edge, inwards) in [
      (area.topLeft, const Offset(1, 0)),
      (area.topLeft, const Offset(0, 1)),
      (area.bottomRight, const Offset(-1, 0)),
      (area.bottomRight, const Offset(0, -1)),
    ]) {
      canvas.drawRect(
        here,
        Paint()..shader = ui.Gradient.linear(edge, edge + inwards * wide, [Hue.land, Hue.land.withValues(alpha: 0)]),
      );
    }
  }

  Iterable<void> _drawLevel(Canvas canvas, double zoom, Rect r, StreetLevel level) sync* {
    final side = 256 * math.pow(2, zoom - level.zoom).toDouble(), scale = side / level.units;
    const over = 20.0; // the widest line reaches this far into the next square
    final tiles = [
      ...level.within((r.left - over) / side, (r.top - over) / side, (r.right + over) / side, (r.bottom + over) / side),
    ];
    for (final t in tiles) {
      final had = _paths.remove(t);
      _paths[t] = had ?? {};
    }

    Iterable<void> each(StreetKind kind, Paint paint, [StreetDeck deck = StreetDeck.ground, double dash = 0]) sync* {
      for (final t in tiles) {
        if (!t.has(kind, deck)) continue;
        var path = _pathOf(t, kind, deck)!;
        if (dash > 0) path = _dashed(path, dash / scale);
        canvas.save();
        canvas.translate(t.x * side - r.left, t.y * side - r.top);
        canvas.scale(scale);
        canvas.drawPath(path, paint);
        canvas.restore();
        yield null;
      }
    }

    Paint fill(Color c) => Paint()..color = c;
    Paint line(Color c, double width, [StrokeCap cap = StrokeCap.round]) => Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = cap
      ..color = c
      ..strokeWidth = width / scale;

    yield* each(StreetKind.built, fill(_built));
    yield* each(StreetKind.green, fill(_green));
    yield* each(StreetKind.forest, fill(_forest));
    yield* each(StreetKind.water, fill(_water));
    final river = _width(const [8, .8, 11, 1.2, 14, 2, 16, 3.5, 18, 8], zoom);
    yield* each(StreetKind.river, line(_water, river));
    final stream = _width(const [13, .7, 15, 1.2, 18, 3], zoom);
    if (stream > 0) yield* each(StreetKind.stream, line(_water, stream));
    if (zoom >= 14.5) yield* each(StreetKind.plaza, fill(_plaza));
    final solid = ((zoom - 14.4) / .8).clamp(0.0, 1.0);
    if (solid > 0) yield* each(StreetKind.building, fill(Color.lerp(_built, _building, solid)!));

    final wide = [for (final s in _roads) (s, s.width(zoom))]..removeWhere((x) => x.$2 == 0);
    double edge(double width) => zoom < 11 ? 0 : math.min(1.6, .7 + width * .06);

    // Below the ground.
    for (final (s, w) in wide) {
      yield* each(s.kind, line(Color.lerp(s.edge, Hue.land, .35)!, w + edge(w)), StreetDeck.tunnel);
    }
    for (final (s, w) in wide) {
      yield* each(s.kind, line(Color.lerp(s.fill, Hue.land, .6)!, w), StreetDeck.tunnel);
    }

    final foot = _width(const [15.4, .8, 16, 1, 17, 1.6, 18, 2.6], zoom);
    if (foot > 0) {
      yield* each(StreetKind.footway, line(_path, foot));
      yield* each(StreetKind.track, line(_path, foot * 1.3));
    }
    // Large streets have no edge at their ends: they go on in a tunnel or as another kind.
    StrokeCap end(_Road s) => s.kind.id < StreetKind.tertiary.id ? StrokeCap.round : StrokeCap.butt;
    for (final (s, w) in wide) {
      yield* each(s.kind, line(s.edge, w + 2 * edge(w), end(s)));
    }
    for (final (s, w) in wide) {
      yield* each(s.kind, line(s.fill, w));
    }
    if (zoom >= 15) yield* each(StreetKind.platform, fill(_platform));
    if (rails) {
      yield* _drawRails(each, line, zoom, StreetDeck.ground);
      yield* _drawRails(each, line, zoom, StreetDeck.tunnel);
    }

    // Bridges lie above all of it, their edges end where the bridge does.
    if (foot > 0) {
      yield* each(StreetKind.footway, line(_white, foot + 2, StrokeCap.butt), StreetDeck.bridge);
      yield* each(StreetKind.footway, line(_path, foot), StreetDeck.bridge);
      yield* each(StreetKind.track, line(_path, foot * 1.3), StreetDeck.bridge);
    }
    for (final (s, w) in wide) {
      yield* each(s.kind, line(s.edge, w + 2 * edge(w), StrokeCap.butt), StreetDeck.bridge);
    }
    for (final (s, w) in wide) {
      yield* each(s.kind, line(s.fill, w), StreetDeck.bridge);
    }
  }

  /// Tracks lie above the streets, those in tunnels as dashes: that is where the train is.
  Iterable<void> _drawRails(
    Iterable<void> Function(StreetKind, Paint, [StreetDeck, double]) each,
    Paint Function(Color, double, [StrokeCap]) line,
    double zoom,
    StreetDeck deck,
  ) sync* {
    final below = deck == StreetDeck.tunnel;
    Paint rail(double width) => line(_track, width, below ? StrokeCap.butt : StrokeCap.round);
    final dash = below ? 3.5 : 0.0;
    // Every track of the trains is drawn: thin where they lie close together on the screen.
    final main = _width(const [8, .7, 11, 1.1, 13, 1.1, 14, .9, 16, 1, 17, 1.2, 18, 2], zoom);
    yield* each(StreetKind.rail, rail(main), deck, dash);
    if (zoom >= 14.6) yield* each(StreetKind.railMore, rail(math.min(main, 1)), deck, dash);
    if (zoom >= 15.8) yield* each(StreetKind.railAll, rail(main), deck, dash);
    final tram = _width(const [10.8, .7, 13, 1.3, 15, 1.7, 15.6, 1.7, 16, 1.3, 17, 1.5, 18, 2.2], zoom);
    if (tram > 0) yield* each(StreetKind.tram, rail(tram), deck, dash);
    // Closed for works: they stay on the map, in a colour of their own.
    if (tram > 0) yield* each(StreetKind.tramClosed, line(_closed, tram), deck);
  }

  static ui.Path _dashed(ui.Path path, double size) {
    final out = ui.Path();
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 2 * size) {
        out.addPath(m.extractPath(d, d + size * 1.2), Offset.zero);
      }
    }
    return out;
  }
}

// The names ----------------------------------------------------------------------------------

/// How a name looks.
@immutable
class _Look {
  const _Look(this.size, this.weight, {this.color = Hue.soft, this.halo = Hue.land, this.spacing = 0, this.wrap = 0});

  final double size, spacing, wrap;
  final FontWeight weight;
  final Color color, halo;

  @override
  bool operator ==(Object other) =>
      other is _Look &&
      other.size == size &&
      other.weight == weight &&
      other.color == color &&
      other.halo == halo &&
      other.spacing == spacing;

  @override
  int get hashCode => Object.hash(size, weight, color, halo, spacing);
}

/// A laid out text, once as halo and once as ink.
class _Word {
  _Word(String text, _Look look, double scale)
    : halo = _lay(text, look, scale, true),
      ink = _lay(text, look, scale, false);

  final TextPainter halo, ink;

  Size get size => ink.size;

  static TextPainter _lay(String text, _Look k, double scale, bool halo) => TextPainter(
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.center,
    text: TextSpan(
      text: text,
      style: TextStyle(
        fontFamily: 'Roboto',
        fontSize: k.size * scale,
        fontWeight: k.weight,
        letterSpacing: k.spacing == 0 ? null : k.spacing,
        height: 1.1,
        color: halo ? null : k.color,
        foreground: halo
            ? (Paint()
                ..style = PaintingStyle.stroke
                ..strokeJoin = StrokeJoin.round
                ..strokeWidth = 3
                ..color = k.halo.withValues(alpha: .9))
            : null,
      ),
    ),
  )..layout(maxWidth: k.wrap > 0 ? k.wrap * scale : double.infinity);

  void paint(Canvas canvas, Offset at, {required bool asHalo}) => (asHalo ? halo : ink).paint(canvas, at);

  void dispose() {
    halo.dispose();
    ink.dispose();
  }
}

/// A name in its place: [x] and [y] are shares of the world, the picture and the boxes lie around it.
class _Label {
  _Label(this.name, this.isPlace, this.x, this.y, this.picture, this.boxes)
    : bounds = boxes.reduce((a, b) => a.expandToInclude(b));

  final String name;
  final bool isPlace;
  final double x, y;
  final ui.Picture picture;
  final List<Rect> boxes;
  final Rect bounds;

  /// Whether one of [others] touches the name when it stands [at].
  bool isUnder(List<Rect> others, Offset at) => others.any((o) {
    final r = o.shift(-at);
    return bounds.overlaps(r) && boxes.any(r.overlaps);
  });
}

/// Chooses which names are shown, and where: once for a zoom and somewhat more than the
/// screen. Names that already stand keep their place.
class StreetNames {
  StreetNames(this.ground, this.ratio, this.scale);

  final StreetGround ground;
  final double ratio, scale;
  Streets get streets => ground.streets;

  List<_Label> _labels = const [];
  double _zoom = -1;
  Rect _area = Rect.zero;
  final _words = <(String, _Look), _Word>{};

  /// More of the map has come: there may be more names.
  bool isStale = false;

  /// Whether the names are chosen for all that [v] shows and [more] around it.
  bool fits(StreetView v, [double more = 0]) {
    if (isStale || _zoom != v.zoom) return false;
    final r = v.rect.inflate(more);
    return _area.contains(r.topLeft) && _area.contains(r.bottomRight);
  }

  /// The names on the screen and where they stand.
  List<(String, Offset)> seen(StreetView v) {
    final world = 256 * math.pow(2, v.zoom).toDouble(), out = <(String, Offset)>[];
    for (final l in _labels) {
      final at = Offset(l.x * world - v.x, l.y * world - v.y);
      if ((Offset.zero & v.size).contains(at)) out.add((l.name, at));
    }
    return out;
  }

  _Word _word(String text, _Look look) {
    final had = _words.remove((text, look));
    return _words[(text, look)] = had ?? _Word(text, look, scale);
  }

  void paint(Canvas canvas, StreetView v, double ox, double oy, List<Rect> taken) {
    final world = 256 * math.pow(2, v.zoom).toDouble(), shrunk = v.zoom < _zoom - .02;
    final seen = (Offset.zero & v.size).inflate(8), shown = <_Label>[];
    for (final l in _labels) {
      final at = Offset(l.x * world - v.x, l.y * world - v.y);
      if (!l.bounds.shift(at).overlaps(seen)) continue;
      if (l.isUnder(taken, at)) continue;
      // Zooming out brings the names together: the less important ones give way.
      if (shrunk && shown.any((o) => _clash(o, l, Offset((o.x - l.x) * world, (o.y - l.y) * world)))) continue;
      shown.add(l);
      canvas.save();
      canvas.translate((l.x * world * ratio).roundToDouble() - ox, (l.y * world * ratio).roundToDouble() - oy);
      canvas.scale(ratio);
      canvas.drawPicture(l.picture);
      canvas.restore();
    }
  }

  static bool _clash(_Label a, _Label b, Offset offset) {
    if (!a.bounds.shift(offset).overlaps(b.bounds)) return false;
    return a.boxes.any((x) => b.boxes.any(x.shift(offset).overlaps));
  }

  void dispose() {
    for (final l in _labels) {
      l.picture.dispose();
    }
    for (final w in _words.values) {
      w.dispose();
    }
    _labels = const [];
    _words.clear();
  }

  /// Finds the places anew for [v]. Between two steps other work may run.
  Iterable<void> place(StreetView v, VoidCallback done) sync* {
    isStale = false;
    final world = 256 * math.pow(2, v.zoom).toDouble();
    final area = v.rect.inflate(v.size.shortestSide * .55), old = _labels, same = _zoom == v.zoom;
    final out = <_Label>[], kept = <_Label>{};
    final stood = <String, List<_Label>>{};
    for (final l in same ? const <_Label>[] : old) {
      if (!l.isPlace) stood.putIfAbsent(l.name, () => []).add(l);
    }

    bool free(_Label l) => !out.any((o) => _clash(o, l, Offset((o.x - l.x) * world, (o.y - l.y) * world)));
    if (same) {
      for (final l in old) {
        if (area.overlaps(l.bounds.shift(Offset(l.x * world, l.y * world)))) kept.add(l);
      }
      out.addAll(kept);
    }

    for (final (i, p) in streets.places.indexed) {
      if (i % 2000 == 1999) yield null;
      final look = _placeLook(p, v.zoom);
      if (look == null || !area.contains(Offset(p.x * world, p.y * world))) continue;
      if (kept.any((l) => l.isPlace && l.name == p.name && l.x == p.x && l.y == p.y)) continue;
      final word = _word(p.name, look), size = word.size;
      final box = Rect.fromCenter(center: Offset.zero, width: size.width + 6, height: size.height + 4);
      final l = _Label(
        p.name,
        true,
        p.x,
        p.y,
        _record((c, halo) => word.paint(c, Offset(-size.width, -size.height) / 2, asHalo: halo)),
        [box],
      );
      free(l) ? out.add(l) : l.picture.dispose();
      yield null;
    }

    for (final group in _named(v.zoom, area)) {
      yield null;
      if (group == null) continue;
      final (look, lines) = group;
      for (final (name, line) in _joined(lines)) {
        yield null;
        final text = _word(name, look), need = text.size.width + 10;
        if (line.length < need) continue;
        for (final l in _along(name, line, text, look, area, world, out, stood[name] ?? const [])) {
          free(l) ? out.add(l) : l.picture.dispose();
        }
      }
    }

    _labels = out;
    _zoom = v.zoom;
    _area = area;
    for (final l in old) {
      if (!kept.contains(l)) l.picture.dispose();
    }
    while (_words.length > 600) {
      _words.remove(_words.keys.first)!.dispose();
    }
    done();
  }

  static ui.Picture _record(void Function(Canvas, bool halo) paint) {
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder);
    paint(canvas, true);
    paint(canvas, false);
    return recorder.endRecording();
  }

  static _Look? _placeLook(StreetPlace p, double z) {
    bool between(double a, double b) => z >= a && z < b;
    return switch (p.kind) {
      StreetPlaceKind.city when between(8, 12.5) => const _Look(16, FontWeight.w700, color: Hue.text),
      StreetPlaceKind.town when between(p.people > 40000 ? 8.8 : 10, 14.5) => const _Look(
        13,
        FontWeight.w600,
        wrap: 110,
      ),
      StreetPlaceKind.village when between(11.3, 15.5) => const _Look(12, FontWeight.w500, wrap: 110),
      StreetPlaceKind.hamlet when between(13, 16.5) => const _Look(11.5, FontWeight.w500, wrap: 110),
      StreetPlaceKind.district when between(12.3, 15.9) => const _Look(12.5, FontWeight.w600, spacing: .3, wrap: 110),
      StreetPlaceKind.quarter when between(14.8, 17) => const _Look(11, FontWeight.w500, spacing: .3, wrap: 100),
      StreetPlaceKind.square when between(16, 19) => const _Look(11, FontWeight.w600, wrap: 90),
      _ => null,
    };
  }

  static const _wet = Color(0xFF4F7F93);

  /// Named lines near [area], the important kinds first, in logical pixels of the world. A null
  /// is a pause for other work.
  Iterable<(_Look, Map<String, List<List<Offset>>>)?> _named(double z, Rect area) sync* {
    final big = z >= 16.5 ? 12.5 : 11.5, small = z >= 16.5 ? 11.5 : 10.5;
    for (final (kinds, from, look) in [
      ([StreetKind.primary, StreetKind.trunk], 13.9, _Look(big, FontWeight.w500, halo: _main)),
      ([StreetKind.secondary], 13.9, _Look(big, FontWeight.w500, halo: _main)),
      ([StreetKind.tertiary, StreetKind.walk], 14.3, _Look(big, FontWeight.w500, halo: _white)),
      ([StreetKind.river], 9.0, _Look(big, FontWeight.w500, color: _wet, halo: _water, spacing: .4)),
      ([StreetKind.street], 15.0, _Look(small, FontWeight.w500, halo: _white)),
      ([StreetKind.service, StreetKind.footway], 16.4, _Look(small, FontWeight.w400, halo: Hue.land)),
      ([StreetKind.stream], 14.5, _Look(small, FontWeight.w400, color: _wet, halo: Hue.land, spacing: .4)),
    ]) {
      if (z < from) continue;
      final lines = <String, List<List<Offset>>>{};
      for (final (level, _, _) in ground.parts(z, area)) {
        final side = 256 * math.pow(2, z - level.zoom).toDouble(), k = side / level.units;
        for (final t in level.within(area.left / side, area.top / side, area.right / side, area.bottom / side)) {
          for (final kind in kinds) {
            for (final deck in StreetDeck.values) {
              final s = t.shapes(kind, deck);
              if (s == null) continue;
              for (var i = 0; i < s.length; i++) {
                if (s.names[i] == 0) continue;
                lines.putIfAbsent(t.names[s.names[i]], () => []).add([
                  for (var j = s.start(i); j < s.ends[i]; j += 2)
                    Offset(t.x * side + s.points[j] * k, t.y * side + s.points[j + 1] * k),
                ]);
              }
            }
          }
          yield null;
        }
      }
      yield (look, lines);
    }
  }

  /// Puts the pieces of each street together, at crossings straight on. The longest come first.
  static List<(String, _Line)> _joined(Map<String, List<List<Offset>>> pieces) {
    (int, int) key(Offset o) => ((o.dx * 4).round(), (o.dy * 4).round());
    final out = <(String, _Line)>[];
    for (final MapEntry(key: name, value: parts) in pieces.entries) {
      final ends = <(int, int), List<int>>{}, used = List.filled(parts.length, false);
      for (final (i, p) in parts.indexed) {
        ends.putIfAbsent(key(p.first), () => []).add(i);
        ends.putIfAbsent(key(p.last), () => []).add(i);
      }
      for (final (i, p) in parts.indexed) {
        if (used[i]) continue;
        used[i] = true;
        var line = p;
        for (var turn = 0; turn < 2; turn++) {
          while (true) {
            final at = line.last, from = (at - line[line.length - 2]).direction;
            List<Offset>? best;
            var bend = 1.0, which = -1;
            for (final n in ends[key(at)] ?? const <int>[]) {
              if (used[n]) continue;
              final q = key(parts[n].first) == key(at) ? parts[n] : parts[n].reversed.toList();
              final b = _turn(from, (q[1] - q[0]).direction).abs();
              if (b < bend) (best, bend, which) = (q, b, n);
            }
            if (best == null) break;
            used[which] = true;
            line = [...line, ...best.skip(1)];
          }
          line = line.reversed.toList();
        }
        out.add((name, _Line(line)));
      }
    }
    return out..sort((a, b) => b.$2.length.compareTo(a.$2.length));
  }

  static double _turn(double a, double b) {
    final d = (b - a) % (2 * math.pi);
    return d > math.pi ? d - 2 * math.pi : d;
  }

  /// Places for a name along its street, some way apart, where the street is straightest.
  Iterable<_Label> _along(
    String name,
    _Line line,
    _Word text,
    _Look look,
    Rect area,
    double world,
    List<_Label> out,
    List<_Label> stood,
  ) sync* {
    const apart = 340.0;
    final width = text.size.width, count = math.max(1, (line.length / apart).round()), part = line.length / count;
    final far = math.max(220.0, width * 1.6);
    // Where the name stood before the zoom changed it is looked for first.
    for (final l in stood) {
      final p = Offset(l.x * world, l.y * world);
      if (!area.contains(p)) continue;
      final (at, away) = line.near(p);
      if (away > 5 || at < width / 2 + 4 || at > line.length - width / 2 - 4) continue;
      if (out.any((o) => o.name == name && (Offset(o.x * world, o.y * world) - p).distance < far)) continue;
      if (line.bend(at - width / 2, at + width / 2) < .75) yield _write(name, line, at, text, look, world);
    }
    for (var i = 0; i < count; i++) {
      double? best;
      var least = .75; // more than that, bent, cannot be read well
      for (final t in const [.5, .4, .6, .3, .7, .2, .8]) {
        final at = (i + t) * part;
        if (at < width / 2 + 4 || at > line.length - width / 2 - 4) continue;
        final mid = line.at(at);
        if (!area.contains(mid)) continue;
        if (out.any((l) => l.name == name && (Offset(l.x * world, l.y * world) - mid).distance < far)) continue;
        final bend = line.bend(at - width / 2, at + width / 2) + (t - .5).abs() * .15;
        if (bend < least) (best, least) = (at, bend);
      }
      if (best != null) yield _write(name, line, best, text, look, world);
    }
  }

  _Label _write(String name, _Line line, double middle, _Word text, _Look look, double world) {
    final width = text.size.width, height = text.size.height;
    var from = line.at(middle - width / 2), to = line.at(middle + width / 2);
    final flip = from.dx > to.dx;
    if (flip) (from, to) = (to, from);
    final mid = line.at(middle), chord = to - from;
    // How far the street leaves the straight line between both ends of the text.
    var off = 0.0;
    for (var s = -.5; s <= .5; s += .125) {
      final p = line.at(middle + s * width) - from;
      off = math.max(off, (chord.dx * p.dy - chord.dy * p.dx).abs() / math.max(1, chord.distance));
    }
    final boxes = <Rect>[];
    final steps = math.max(1, (width / height).ceil());
    for (var i = 0; i < steps; i++) {
      final p = line.at(middle + ((i + .5) / steps - .5) * width) - mid;
      boxes.add(Rect.fromCenter(center: p, width: height + 5, height: height + 5));
    }
    final ui.Picture picture;
    if (off < 1.2) {
      final centre = (from + to) / 2 - mid;
      picture = _record((c, halo) {
        c.save();
        c.translate(centre.dx, centre.dy);
        c.rotate(chord.direction);
        text.paint(c, Offset(-width / 2, -height / 2), asHalo: halo);
        c.restore();
      });
    } else {
      // Letter by letter. Their places come from the whole text, so that kerning is kept.
      final letters = <(_Word, Offset, double)>[];
      var at = 0;
      for (final letter in name.characters) {
        final box = text.ink.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at += letter.length));
        if (box.isEmpty || letter == ' ') continue;
        final x = (box.first.left + box.first.right) / 2 - width / 2;
        double way(double d) => flip ? middle - (x + d) : middle + (x + d);
        final reach = look.size * .55;
        final a = line.at(way(-reach)), b = line.at(way(reach));
        letters.add((_word(letter, look), (a + b) / 2 - mid, (b - a).direction));
      }
      picture = _record((c, halo) {
        for (final (word, p, angle) in letters) {
          c.save();
          c.translate(p.dx, p.dy);
          c.rotate(angle);
          word.paint(c, Offset(-word.size.width / 2, -word.size.height / 2), asHalo: halo);
          c.restore();
        }
      });
    }
    return _Label(name, false, mid.dx / world, mid.dy / world, picture, boxes);
  }
}

/// A line that can be asked for the point at a distance from its start.
class _Line {
  _Line(this.points);

  final List<Offset> points;
  late final List<double> _sums = () {
    final out = List.filled(points.length, 0.0);
    for (var i = 1; i < points.length; i++) {
      out[i] = out[i - 1] + (points[i] - points[i - 1]).distance;
    }
    return out;
  }();

  double get length => _sums.last;

  Offset at(double d) {
    if (d <= 0) return points.first;
    if (d >= length) return points.last;
    var low = 0, high = _sums.length - 1;
    while (high - low > 1) {
      final m = (low + high) >> 1;
      _sums[m] <= d ? low = m : high = m;
    }
    final size = _sums[high] - _sums[low];
    return size == 0 ? points[low] : Offset.lerp(points[low], points[high], (d - _sums[low]) / size)!;
  }

  /// Where the line comes nearest to [p], and how near.
  (double, double) near(Offset p) {
    var at = 0.0, least = double.infinity;
    for (var i = 1; i < points.length; i++) {
      final a = points[i - 1], d = points[i] - a, q = p - a, size = d.distanceSquared;
      final t = size == 0 ? 0.0 : ((q.dx * d.dx + q.dy * d.dy) / size).clamp(0.0, 1.0);
      final away = (q - d * t).distance;
      if (away < least) (at, least) = (_sums[i - 1] + d.distance * t, away);
    }
    return (at, least);
  }

  /// All turns between two distances together, in radians.
  double bend(double from, double to) {
    var sum = 0.0;
    double? before;
    for (var i = 0; i <= 8; i++) {
      final d = from + (to - from) * i / 8;
      final angle = (at(d + 5) - at(d - 5)).direction;
      if (before != null) sum += StreetNames._turn(before, angle).abs();
      before = angle;
    }
    return sum;
  }
}
