import 'dart:convert';
import 'dart:typed_data';

import 'position.dart';
import 'timetable.dart';

/// The drawn way between stops and the colours of lines, made by server/build_shapes.py.
/// It belongs to one timetable: the numbers in it are stop numbers of that timetable.
class Shapes {
  const Shapes.none() : _ways = const {}, _grain = 1, _colours = const {}, _own = const {};

  Shapes._(this._ways, this._grain, this._colours, this._own);

  /// The shapes for [Timetable.join]: [stops] are the new numbers that it gave.
  factory Shapes.join(Shapes base, List<Shapes> more, List<Int32List> stops) {
    final ways = {...base._ways}, colours = {...base._colours}, own = {...base._own};
    // Whoever saw most trips of a line is at its home and knows its colour.
    for (final (i, s) in more.indexed) {
      if (s._grain != base._grain) throw const FormatException('Shapes of two kinds');
      for (final MapEntry(key: (a, b), :value) in s._ways.entries) {
        ways[(stops[i][a], stops[i][b])] ??= value;
      }
      s._colours.forEach((line, c) => colours[line] ??= c);
      s._own.forEach((line, c) => own.update(line, (o) => c.trips > o.trips ? c : o, ifAbsent: () => c));
    }
    return Shapes._(ways, base._grain, colours, own);
  }

  factory Shapes.read(Timetable table, Uint8List b) {
    var i = 0;
    int next() {
      var v = 0, shift = 0;
      while (true) {
        final x = b[i++];
        v |= (x & 127) << shift;
        if (x < 128) return v.isEven ? v >> 1 : -(v >> 1) - 1;
        shift += 7;
      }
    }

    final size = next();
    final head = jsonDecode(utf8.decode(Uint8List.sublistView(b, i, i += size))) as Map<String, dynamic>;
    if (head['format'] != 2) throw FormatException('Unknown shapes format ${head['format']}');
    final grain = head['grain'] as int, ways = <(int, int), Int32List>{};
    var from = 0;
    for (var n = next(); n > 0; n--) {
      from += next();
      final to = from + next(), points = Int32List(next() * 2);
      if (from >= table.stopCount || to >= table.stopCount) throw const FormatException('Shapes of another pack');
      var y = (table.lat[from] * grain).round(), x = (table.lon[from] * grain).round();
      for (var k = 0; k < points.length; k += 2) {
        points[k] = y += next();
        points[k + 1] = x += next();
      }
      ways[(from, to)] = points;
    }
    if (i != b.length) throw const FormatException('The shapes have extra bytes at their end');
    final colours = {
      for (final e in (head['colours'] as Map<String, dynamic>).entries) e.key: int.parse(e.value as String, radix: 16),
    };
    final own = <(String, String), ({int colour, int trips})>{};
    for (final l in table.lines) {
      if (colours[_short(l.name)] case final c?) own[(_short(l.name), l.operator)] = (colour: c, trips: 0);
    }
    for (final e in head['own'] as List<dynamic>? ?? const []) {
      final [String line, String operator, String colour, int trips] = e as List<dynamic>;
      own[(line, operator)] = (colour: int.parse(colour, radix: 16), trips: trips);
    }
    return Shapes._(ways, grain, colours, own);
  }

  final Map<(int, int), Int32List> _ways;

  /// Steps per degree.
  final int _grain;
  final Map<String, int> _colours;

  /// The same by line and operator: two cities can have an S1 each. With the number of trips that
  /// were seen in this colour, 0 where only the name of the line is known.
  final Map<(String, String), ({int colour, int trips})> _own;

  static String _short(String line) => line.replaceAll(' ', '');

  /// 0xRRGGBB as the operator uses it, or null when it is not known. Without the [operator] it
  /// can be the colour of a line of the same name in another city.
  int? colourOf(String line, {String? operator}) => _own[(_short(line), operator)]?.colour ?? _colours[_short(line)];

  /// The way from one stop to the next, or null when only a straight line is known. It starts and
  /// ends where the vehicle halts, on the track or street beside the stop.
  List<Point>? between(int from, int to) {
    final w = _ways[(from, to)];
    return w == null ? null : [for (var k = 0; k < w.length; k += 2) (w[k] / _grain, w[k + 1] / _grain)];
  }

  /// The way of a pattern between two of its positions.
  List<Point> along(Timetable table, Pattern p, int from, int to) {
    Point stop(int i) => (table.lat[p.stops[i]], table.lon[p.stops[i]]);
    final out = <Point>[];
    for (var i = from; i < to; i++) {
      for (final q in between(p.stops[i], p.stops[i + 1]) ?? [stop(i), stop(i + 1)]) {
        if (out.isEmpty || q != out.last) out.add(q);
      }
    }
    return out.isEmpty ? [stop(from)] : out;
  }
}
