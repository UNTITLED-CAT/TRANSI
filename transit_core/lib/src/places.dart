import 'dart:math' as math;

import 'router.dart';
import 'timetable.dart';

/// Stops that a traveller sees as one place, such as a station and its forecourt.
class Place {
  Place(this.name, this.lat, this.lon, this.stops, this.calls);

  final String name;
  final double lat, lon;
  final List<int> stops;

  /// How many trips call here. Sorts busy places first.
  final int calls;

  /// The place as start or goal: its own stops at once, others nearby on foot.
  Endpoint endpoint(Timetable table, {double radius = 600}) {
    final e = Endpoint.at(table, name, lat, lon, radius: radius);
    return Endpoint(name, lat, lon, {...e.stops, for (final s in stops) s: 0});
  }
}

/// Finds places by name, also misspelt, shortened or typed in Cyrillic.
class PlaceIndex {
  PlaceIndex(this.table) {
    final byParent = <int, List<int>>{};
    for (var s = 0; s < table.stopCount; s++) {
      (byParent[table.stopParent[s]] ??= []).add(s);
    }
    final groups = byParent.values.toList();
    final folded = <String, String>{};
    String fold(String name) => folded[name] ??= _fold(name);
    final common = _commonWords(fold);
    final cores = [
      for (final g in groups)
        {
          for (final w in fold(table.stopNames[g.first]).split(' '))
            if (!common.contains(w)) w,
        },
    ];
    final centre = [for (final g in groups) (_mean(g, table.lat), _mean(g, table.lon))];
    double apart(int a, int b) => distance(centre[a].$1, centre[a].$2, centre[b].$1, centre[b].$2);
    final root = List.generate(groups.length, (i) => i);
    int find(int i) => root[i] == i ? i : root[i] = find(root[i]);
    final byWord = <String, List<int>>{};
    for (var i = 0; i < groups.length; i++) {
      for (final w in cores[i]) {
        (byWord[w] ??= []).add(i);
      }
    }
    for (final same in byWord.values) {
      for (var a = 0; a < same.length; a++) {
        for (var b = a + 1; b < same.length; b++) {
          final x = same[a], y = same[b];
          if (!cores[x].containsAll(cores[y]) && !cores[y].containsAll(cores[x])) continue;
          if (apart(x, y) < 300) root[find(x)] = find(y);
        }
      }
    }
    // Stops this close are one place under any name: "Durlach Bahnhof", "Karlsruhe-Durlach".
    final bySouth = List.generate(groups.length, (i) => i)..sort((a, b) => centre[a].$1.compareTo(centre[b].$1));
    for (var a = 0; a < bySouth.length; a++) {
      for (var b = a + 1; b < bySouth.length && centre[bySouth[b]].$1 - centre[bySouth[a]].$1 < 0.0008; b++) {
        if (apart(bySouth[a], bySouth[b]) < 80) root[find(bySouth[a])] = find(bySouth[b]);
      }
    }
    final joined = <int, List<int>>{};
    for (var i = 0; i < groups.length; i++) {
      (joined[find(i)] ??= []).addAll(groups[i]);
    }
    for (final stops in joined.values) {
      final weight = <String, int>{};
      var calls = 0, y = 0.0, x = 0.0;
      for (final s in stops) {
        var c = 0;
        for (final (p, _) in table.calls[s]) {
          c += table.firstTrip[p + 1] - table.firstTrip[p];
        }
        weight[table.stopNames[s]] = (weight[table.stopNames[s]] ?? 0) + c;
        calls += c;
        y += table.lat[s];
        x += table.lon[s];
      }
      final name = weight.keys.reduce((a, b) => weight[b]! > weight[a]! ? b : a);
      places.add(Place(name, y / stops.length, x / stops.length, stops, calls));
      final names = {for (final n in weight.keys) fold(n)};
      _names.add(names);
      _cores.add([
        for (final n in names)
          {
            for (final w in n.split(' '))
              if (!common.contains(w)) w,
          },
      ]);
    }
  }

  static String _fold(String name) => fold(name);

  /// The main stations, each with the word that its name begins with: the town. In some networks the
  /// stops do not name their town, "Schlossplatz" is one in Stuttgart.
  late final Map<Place, String> _main = {
    for (final (i, p) in places.indexed)
      if (_names[i].any((n) => n.endsWith(' hbf'))) p: fold(p.name).split(' ').first,
  };

  /// Farther from its main station than this no stop is taken for one of a town, in metres.
  static const _townRadius = 12000;

  /// The towns that a place may be in, by its number.
  late final _towns = [
    for (final p in places)
      [
        for (final MapEntry(key: m, value: word) in _main.entries)
          if (distance(p.lat, p.lon, m.lat, m.lon) < _townRadius) word,
      ],
  ];

  /// The main station that is nearest to a place, and how far it is in metres. Null when there is
  /// none near, or for the station itself.
  (Place, double)? mainStation(Place place) {
    var least = _townRadius.toDouble();
    Place? main;
    for (final m in _main.keys) {
      final d = distance(place.lat, place.lon, m.lat, m.lon);
      if (d < least) (least, main) = (d, m);
    }
    return main == null || main == place ? null : (main, least);
  }

  static double _mean(List<int> stops, List<double> of) => stops.fold(0.0, (sum, s) => sum + of[s]) / stops.length;

  final Timetable table;
  final places = <Place>[];

  /// The numbers of the places from south to north.
  late final _bySouth = List.generate(places.length, (i) => i)..sort((a, b) => places[a].lat.compareTo(places[b].lat));

  /// The places less than so many [metres] away, in the order of [places].
  List<Place> near(double lat, double lon, double metres) {
    // A degree is 111 km. A little more does no harm: the distance decides.
    final reach = metres / 110000;
    var a = 0, b = _bySouth.length;
    while (a < b) {
      final mid = (a + b) >> 1;
      places[_bySouth[mid]].lat < lat - reach ? a = mid + 1 : b = mid;
    }
    final found = <int>[];
    for (; a < _bySouth.length && places[_bySouth[a]].lat <= lat + reach; a++) {
      final p = places[_bySouth[a]];
      if (distance(p.lat, p.lon, lat, lon) < metres) found.add(_bySouth[a]);
    }
    return [for (final i in found..sort()) places[i]];
  }

  final _names = <Set<String>>[];

  /// The words of each name, and all of them as one at the end.
  late final _words = [
    for (final names in _names)
      [
        for (final n in names) [...n.split(' '), n.replaceAll(' ', '')],
      ],
  ];

  /// The words of each name that tell it apart from others.
  final _cores = <List<Set<String>>>[];

  Set<String> _commonWords(String Function(String) fold) {
    final count = <String, int>{};
    for (final name in table.stopNames.toSet()) {
      for (final w in fold(name).split(' ')) {
        count[w] = (count[w] ?? 0) + 1;
      }
    }
    return {
      for (final e in count.entries)
        if (e.value >= 40 && e.key != 'hbf') e.key,
    };
  }

  /// Best matches first. [lat] and [lon] prefer places nearby.
  List<Place> search(String query, {double? lat, double? lon, int limit = 8}) {
    final q = fold(query).split(' ').where((w) => w.isNotEmpty).toList();
    if (q.isEmpty) return const [];
    final scored = <(double, Place)>[], known = <String, Map<String, double>>{};
    double alike(String a, String b) => (known[a] ??= {})[b] ??= _alike(a, b);
    for (var i = 0; i < places.length; i++) {
      final match = _words[i].map((n) => _score(q, n, _towns[i], alike)).reduce(math.max);
      if (match < 0.62) continue;
      final p = places[i];
      var score = match * 10 + math.log(p.calls + 1) * 0.25;
      // The name says no more than was asked: "Durlach" is the station, not a street there.
      if (_cores[i].any((c) => c.every((w) => q.any((x) => alike(x, w) > 0.6)))) score += 1;
      // Only the town was asked for.
      if (_main[p] case final town? when q.every((w) => alike(w, town) > 0.6)) score += 3;
      if (lat != null && lon != null) score -= math.min(2.5, distance(lat, lon, p.lat, p.lon) / 20000);
      scored.add((score, p));
    }
    scored.sort((a, b) => b.$1.compareTo(a.$1));
    return [for (final s in scored.take(limit)) s.$2];
  }

  /// 1 when every word is found, less for misspelt words. The town may be asked for where only the
  /// place itself is named.
  static double _score(
    List<String> query,
    List<String> words,
    List<String> towns,
    double Function(String, String) alike,
  ) {
    var sum = 0.0, own = false, inTown = false;
    for (final q in query) {
      var best = 0.0;
      for (final w in words) {
        best = math.max(best, alike(q, w));
      }
      if (best >= 0.62) own = true;
      if (best < 0.62 && towns.isNotEmpty) {
        final town = towns.map((t) => alike(q, t)).reduce(math.max) * 0.9;
        if (town > 0.62) (best, inTown) = (town, true);
      }
      sum += best;
    }
    // "europa plac" and "europaplatz": compare without the gaps too.
    final joined = query.join();
    var best = inTown && !own ? 0.0 : sum / query.length;
    for (final w in words) {
      best = math.max(best, alike(joined, w));
    }
    return best;
  }

  static double _alike(String q, String w) {
    if (q == w) return 1;
    if (q.length >= 2 && w.startsWith(q)) return 0.93;
    if (q.length < 4 || w.length < 3) return 0;
    // Compared with the start of the word, so that unfinished words count.
    final head = w.length > q.length + 1 ? w.substring(0, q.length + 1) : w;
    final miss = math.min(_edits(q, w), _edits(q, head));
    return math.max(0, 0.95 - 1.1 * miss / q.length);
  }

  static int _edits(String a, String b) {
    var row = List.generate(b.length + 1, (i) => i);
    for (var i = 1; i <= a.length; i++) {
      final next = List.filled(b.length + 1, i);
      for (var j = 1; j <= b.length; j++) {
        next[j] = math.min(math.min(next[j - 1], row[j]) + 1, row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1));
      }
      row = next;
    }
    return row.last;
  }
}

const _cyrillic = {
  'а': 'a', 'б': 'b', 'в': 'v', 'г': 'g', 'д': 'd', 'е': 'e', 'ё': 'e', 'ж': 's', 'з': 's', 'и': 'i', 'й': 'i', //
  'к': 'k', 'л': 'l', 'м': 'm', 'н': 'n', 'о': 'o', 'п': 'p', 'р': 'r', 'с': 's', 'т': 't', 'у': 'u', 'ф': 'f',
  'х': 'h', 'ц': 'z', 'ч': 'c', 'ш': 's', 'щ': 's', 'ъ': '', 'ы': 'i', 'ь': '', 'э': 'e', 'ю': 'u', 'я': 'a',
  'і': 'i', 'ї': 'i', 'є': 'e', 'ґ': 'g',
};

/// Reduces a name to a rough sound, the same for "Mühlburger Tor" and "мюльбургер тор".
String fold(String name) {
  final low = name.toLowerCase();
  final b = StringBuffer();
  for (final c in low.split('')) {
    b.write(_cyrillic[c] ?? c);
  }
  var s = b
      .toString()
      .replaceAll(RegExp('[äæ]'), 'e')
      .replaceAll('ö', 'o')
      .replaceAll('ü', 'u')
      .replaceAll('ß', 'ss')
      .replaceAll(RegExp('[éèê]'), 'e')
      .replaceAll(RegExp(r'\bka\b'), 'karlsruhe')
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'hauptbahnhof|\bhauptbf\b'), 'hbf')
      .replaceAll(RegExp(r'(straße|strasse|str)\b'), 'strase')
      .replaceAll(RegExp(r'\bbf\b'), 'bahnhof');
  // Letters that sound alike.
  const alike = [
    ('sch', 's'), ('tz', 'z'), ('ck', 'k'), ('ch', 'h'), ('ph', 'f'), ('ae', 'e'), ('oe', 'o'), ('ue', 'u'), //
    ('ay', 'ai'), ('ei', 'ai'), ('eu', 'oi'), ('w', 'v'), ('y', 'i'), ('c', 'k'), ('x', 'ks'), ('ie', 'i'),
  ];
  for (final (a, z) in alike) {
    s = s.replaceAll(a, z);
  }
  // An h after a vowel is silent: Mühlburg, Bahnhof. Doubled letters count once.
  s = s.replaceAllMapped(RegExp('([aeiou])h(?=[^aeiou ])'), (m) => m[1]!);
  return s.replaceAllMapped(RegExp(r'([a-z])\1+'), (m) => m[1]!);
}
