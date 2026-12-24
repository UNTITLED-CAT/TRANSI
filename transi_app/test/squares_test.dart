import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/settings.dart';
import 'package:transi/logic/squares.dart';
import 'package:transit_core/transit_core.dart';

/// The real square west of Karlsruhe, with only two of its small parts.
const _source = '../transit_core/test/map';

void main() {
  late Directory dir;
  late List<String> asked;
  var time = 1000000;
  Uint8List? Function(String name, Uint8List body) answer = (_, body) => body;

  Streets region() =>
      Streets.read(Uint8List.fromList(gzip.decode(File('../transit_core/assets/karlsruhe.streets').readAsBytesSync())));

  MapSquares open(Streets streets, {bool allowed = true}) => MapSquares(
    dir,
    streets,
    fetch: (name, {from = 0, size}) async {
      asked.add(size == null ? name : 'part $size');
      final all = File('$_source/$name').readAsBytesSync();
      return answer(name, size == null ? all : Uint8List.sublistView(all, from, from + size));
    },
    fetchOpen: (zoom, x, y) async {
      asked.add('open $zoom $x $y');
      return File('../transit_core/test/forest-14-8574-5640.pbf').readAsBytesSync();
    },
  )..allowed = allowed;

  /// Looks at the middle between the two small parts, and waits until everything has come.
  Future<void> look(MapSquares s, {double zoom = 14, double more = 0}) async {
    const x = 2140 / 4096, y = 1406.5 / 4096;
    s.show(zoom, x - .00004 - more, y - .00004, x + .00004, y + .00004);
    await Future<void>.delayed(const Duration(milliseconds: 900));
  }

  bool both(Streets s) => s.level(15)!.has(2139 * 8, 1406 * 8, 2141 * 8, 1407 * 8);

  setUp(() {
    dir = Directory.systemTemp.createTempSync('map');
    asked = [];
    answer = (_, body) => body;
    clock.now = () => time;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  test('what is looked at is fetched once and is there without internet', () async {
    var streets = region(), s = open(streets);
    await look(s, zoom: 9);
    expect(asked, ['map.json', 'far-f53b5eea45a9.map']);
    await look(s);
    expect(asked.skip(2), unorderedEquals(['part 211971', 'part 34930', 'part 30693']));
    expect(both(streets), isTrue);
    await look(s, more: .00001);
    expect(asked, hasLength(5));
    expect(s.size, greaterThan(300000));
    s.dispose();

    streets = region();
    s = open(streets, allowed: false);
    await look(s);
    expect((asked.length, both(streets)), (5, true));
    s
      ..clear()
      ..dispose();
    expect(s.size, lessThan(10000));
  });

  test('the region itself is not fetched again, and nothing where it is not allowed', () async {
    final s = open(region());
    final (x, y) = Streets.project(49.009, 8.404);
    s.show(15, x - .00001, y - .00001, x + .00001, y + .00001);
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(asked.where((a) => a.startsWith('part')), isEmpty);
    s.dispose();
    asked.clear();
    dir.deleteSync(recursive: true);
    dir.createSync();
    final off = open(region(), allowed: false);
    await look(off);
    expect(asked, isEmpty);
    // The network is back.
    off
      ..allowed = true
      ..retry();
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(asked, isNotEmpty);
    off.dispose();
  });

  test('a broken part is not kept and is asked for again later', () async {
    final streets = region(), s = open(streets);
    answer = (name, body) => name.startsWith('267') ? Uint8List(body.length) : body;
    await look(s);
    expect(both(streets), isFalse);
    expect(dir.listSync().map((f) => f.uri.pathSegments.last), unorderedEquals(['map.json', startsWith('0-0-0.')]));
    answer = (_, body) => body;
    final before = asked.length;
    await look(s, more: .00001);
    expect(asked, hasLength(before));
    time += 61;
    await look(s, more: .00002);
    expect(both(streets), isTrue);
    s.dispose();
  });

  test('an older part is shown while there is no newer one', () async {
    final s = open(region());
    await look(s);
    s.dispose();
    for (final f in dir.listSync().whereType<File>()) {
      final name = f.uri.pathSegments.last;
      if (name.startsWith('12-')) f.renameSync('${dir.path}/${name.split('.').first}.0123456789ab');
    }
    final streets = region(), later = open(streets, allowed: false);
    await look(later);
    expect(both(streets), isTrue);
    later.dispose();
  });

  test('the map over mobile data can be switched off', () {
    const live = LiveSettings();
    expect((live.mapAllowed(wifi: true), live.mapAllowed(wifi: false)), (true, true));
    expect(live.copyWith(mapOnMobile: false).mapAllowed(wifi: false), isFalse);
    expect(live.copyWith(onWifi: LiveMode.timetable).mapAllowed(wifi: true), isFalse);
    expect(LiveSettings.fromJson(live.copyWith(mapOnMobile: false).toJson()).mapOnMobile, isFalse);
  });

  test('where we have no squares the open map stands in, and stays on the phone', () async {
    var streets = region(), s = open(streets);
    final (x, y) = (8801.5 / 16384, 5374.5 / 16384);
    Future<void> there(double zoom) async {
      s.show(zoom, x - .00001, y - .00001, x + .00001, y + .00001);
      await Future<void>.delayed(const Duration(milliseconds: 900));
    }

    await there(15);
    expect(asked.where((a) => a.startsWith('open')), ['open 14 8801 5374']);
    expect(streets.level(14)!.has(8801, 5374, 8802, 5375), isTrue);
    expect(s.isOpenSeen, isTrue);
    s.dispose();

    streets = region();
    s = open(streets, allowed: false);
    await there(15);
    expect(asked.where((a) => a.startsWith('open')), hasLength(1));
    expect(streets.level(14)!.has(8801, 5374, 8802, 5375), isTrue);
    s.dispose();

    // At home our own map is enough.
    asked.clear();
    s = open(region());
    await look(s);
    expect(asked.where((a) => a.startsWith('open')), isEmpty);
    s.dispose();
  });
}
