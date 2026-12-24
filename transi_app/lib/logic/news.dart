import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

/// What an operator writes about works and closures: server/build_news.py of the core picks it out of
/// the delays of all Germany.
class WorkNotice {
  WorkNotice(this.title, this.text, {this.from, this.to, this.trips = const [], this.stops = const []});

  factory WorkNotice.fromJson(Map<String, dynamic> j) {
    int? day(String key) => switch (j[key]) {
      final String s => DateTime.parse('${s}T00:00:00Z').millisecondsSinceEpoch ~/ 86400000,
      _ => null,
    };
    List<String> ids(String key) => [for (final id in j[key] as List<dynamic>? ?? const []) id as String];
    return WorkNotice(
      j['title'] as String,
      j['text'] as String,
      from: day('from'),
      to: day('to'),
      trips: ids('trips'),
      stops: ids('stops'),
    );
  }

  final String title, text;

  /// The first and the last day in days since 1970, as far as the text tells them.
  final int? from, to;

  /// Some of the trips and the stops that it is about.
  final List<String> trips, stops;

  bool isOn(int first, int last) => (from ?? first) <= last && (to ?? last) >= first;

  /// A message about single stops says nothing to those who only pass there.
  late final bool isOfStops = RegExp(
    r'\bhalt(e|en|estellen?|estellen\w+)?\b|haltausf[aä]ll|bahnhofs[a-zäöü]+',
    caseSensitive: false,
  ).hasMatch(title);
  late final _words = _plain('$title $text');

  /// Whether it speaks of a stop, with or without the town in front: "Karlsruhe Mathystraße".
  bool names(String stop) {
    final name = _plain(stop), space = name.indexOf(' ');
    return _words.contains(name) || space > 0 && name.length > space + 4 && _words.contains(name.substring(space + 1));
  }

  static String _plain(String s) =>
      s.toLowerCase().replaceAll('ß', 'ss').replaceAll('strasse', 'str').replaceAll(RegExp(r'[^\wäöü]+'), ' ').trim();
}

/// The messages on the phone.
class News {
  News(this.file) {
    if (file.existsSync()) _read(file.readAsBytesSync());
  }

  /// Beside the store.
  factory News.of(Directory dir) => News(File('${dir.path}/$name'));

  /// The file at the source of the timetables.
  static const name = 'news.json.gz';

  final File file;
  List<WorkNotice> all = const [];

  /// Puts what was fetched in place of what is there. False: it was not good.
  bool take(Uint8List body) {
    if (!_read(body)) return false;
    file
      ..parent.createSync(recursive: true)
      ..writeAsBytesSync(body);
    return true;
  }

  bool _read(Uint8List body) {
    try {
      final j = jsonDecode(utf8.decode(gzip.decode(body))) as Map<String, dynamic>;
      if (j['format'] != 1) return false;
      all = [for (final n in j['news'] as List<dynamic>) WorkNotice.fromJson(n as Map<String, dynamic>)];
      _table = null;
      return true;
    } on Object {
      return false;
    }
  }

  // A timetable that grew has other numbers.
  Timetable? _table;
  List<_Reach> _reach = const [];

  List<_Reach> _of(Timetable table) {
    if (identical(table, _table)) return _reach;
    _table = table;
    final at = {for (final (i, id) in table.stopIds.indexed) id: i};
    return _reach = [
      for (final n in all)
        if (_Reach.of(table, n, at) case final r when r.along.isNotEmpty || r.stops.isNotEmpty) r,
    ];
  }

  /// What matters at a station from one day to another. What runs already comes first.
  List<WorkNotice> at(Timetable table, Iterable<int> stops, int first, int last) {
    final here = {for (final s in stops) table.stopParent[s]};
    if (here.isEmpty) return const [];
    return _sorted([
      for (final r in _of(table))
        if (r.notice.isOn(first, last) &&
            (r.stops.intersection(here).isNotEmpty ||
                r.along.intersection(here).isNotEmpty &&
                    (!r.notice.isOfStops || stops.any((s) => r.notice.names(table.stopNames[s])))))
          r.notice,
    ]);
  }

  /// What matters on a ride between two stops of a line on that day.
  List<WorkNotice> on(Timetable table, Pattern p, int board, int alight, int day) {
    final way = {for (var i = board; i <= alight; i++) table.stopParent[p.stops[i]]};
    final ends = [p.stops[board], p.stops[alight]];
    return _sorted([
      for (final r in _of(table))
        if (r.notice.isOn(day, day) &&
            (ends.any((s) => r.stops.contains(table.stopParent[s])) ||
                r.lines.contains(_key(p.line)) &&
                    r.along.intersection(way).length > 1 &&
                    (!r.notice.isOfStops || ends.any((s) => r.notice.names(table.stopNames[s])))))
          r.notice,
    ]);
  }

  static List<WorkNotice> _sorted(List<WorkNotice> found) {
    // The same words sometimes come once for every stop.
    final seen = <String>{};
    return [
      for (final n in found)
        if (seen.add(n.title)) n,
    ]..sort((a, b) => (a.from ?? 0).compareTo(b.from ?? 0));
  }
}

String _key(Line l) => '${l.name}|${l.operator}';

/// What a message means in one timetable. The feed names only the trips of a day, so their lines count.
class _Reach {
  _Reach(this.notice, this.lines, this.along, this.stops);

  factory _Reach.of(Timetable table, WorkNotice n, Map<String, int> at) {
    final lines = <String>{}, along = <int>{}, patterns = <Pattern>{};
    for (final id in n.trips) {
      final trip = table.tripByIds[id];
      if (trip == null || !patterns.add(table.patternOf(trip << 6))) continue;
      final p = table.patternOf(trip << 6);
      lines.add(_key(p.line));
      along.addAll([for (final s in p.stops) table.stopParent[s]]);
    }
    return _Reach(n, lines, along, {
      for (final id in n.stops)
        if (at[id] case final s?) table.stopParent[s],
    });
  }

  final WorkNotice notice;

  /// The lines, the stations along them, and the stations that are named themselves.
  final Set<String> lines;
  final Set<int> along, stops;
}
