import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transi/ui/street_layer.dart';
import 'package:transi/ui/theme.dart';
import 'package:transit_core/transit_core.dart';

const _root = ValueKey('root');
const _ratio = 2.625;

Future<void> _fonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  final loader = FontLoader('Roboto');
  for (final f in ['Regular', 'Medium', 'Bold']) {
    loader.addFont(File('$dir/Roboto-$f.ttf').readAsBytes().then((b) => b.buffer.asByteData()));
  }
  await loader.load();
}

/// A phone that shows nothing but the map.
class _Stage {
  _Stage(this.tester);

  static final streets = Streets.read(
    Uint8List.fromList(gzip.decode(File('../transit_core/assets/karlsruhe.streets').readAsBytesSync())),
  );

  final WidgetTester tester;
  final map = MapController();

  StreetSheets get sheets =>
      (tester
                      .widgetList<CustomPaint>(
                        find.descendant(of: find.byType(StreetLayer), matching: find.byType(CustomPaint)),
                      )
                      .first
                      .painter
                  as dynamic)
              .sheets
          as StreetSheets;

  Future<void> open(double lat, double lon, double zoom) async {
    tester.view
      ..physicalSize = const Size(411, 914) * _ratio
      ..devicePixelRatio = _ratio;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      RepaintBoundary(
        key: _root,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: FlutterMap(
            mapController: map,
            options: MapOptions(
              initialCenter: LatLng(lat, lon),
              initialZoom: zoom,
              minZoom: 8,
              maxZoom: 18,
              backgroundColor: Hue.land,
            ),
            children: [StreetLayer(streets: streets)],
          ),
        ),
      ),
    );
  }

  /// Waits until the map is sharp. Images come from outside of the time of the test.
  Future<int> settle() async {
    final clock = Stopwatch()..start();
    for (var i = 0; i < 2000 && !sheets.isComplete; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(sheets.isComplete, isTrue);
    return clock.elapsedMilliseconds;
  }

  /// Moves the map as a finger does: in many small steps, one for each frame.
  Future<void> move(double lat, double lon, double zoom, {int frames = 30}) async {
    final c = map.camera;
    for (var i = 1; i <= frames; i++) {
      final t = i / frames;
      map.move(
        LatLng(c.center.latitude + (lat - c.center.latitude) * t, c.center.longitude + (lon - c.center.longitude) * t),
        c.zoom + (zoom - c.zoom) * t,
      );
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      expect(sheets.bytes, lessThanOrEqualTo(StreetSheets.limit));
    }
  }

  /// The names on the screen, each with its place on the ground.
  Map<(String, int, int), Offset> names() {
    final c = map.camera, o = c.pixelOrigin;
    return {
      for (final (name, at) in sheets.names.seen(StreetView(c.zoom, o.dx, o.dy, c.size)))
        (name, (at.dx + o.dx).round(), (at.dy + o.dy).round()): at,
    };
  }

  Future<void> idle() async {
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await tester.pump(const Duration(milliseconds: 10));
    }
  }

  Future<ui.Image> picture() async => (await tester.runAsync(
    () => tester.renderObject<RenderRepaintBoundary>(find.byKey(_root)).toImage(pixelRatio: _ratio),
  ))!;

  /// Writes a picture when SHOTS names a folder.
  Future<void> shot(String name) async {
    final dir = Platform.environment['SHOTS'];
    if (dir == null) return;
    final image = await picture();
    final bytes = await tester.runAsync(() => image.toByteData(format: ui.ImageByteFormat.png));
    File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    image.dispose();
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }
}

void main() {
  setUpAll(_fonts);

  for (final (name, lat, lon, zoom) in const [
    ('hbf_13.4', 48.9933, 8.4011, 13.4),
    ('hbf_15.3', 48.9933, 8.4011, 15.3),
    ('hbf_17', 48.9933, 8.4011, 17.0),
    ('city_14.5', 49.0095, 8.4037, 14.5),
    ('wide_9.5', 48.90, 8.75, 9.5),
    ('city_16', 49.0095, 8.4037, 16.0),
    ('region_11.5', 48.9933, 8.4011, 11.5),
    ('stuttgart_15', 48.7838, 9.1817, 15.0),
    ('edge_14', 48.94, 8.60, 14.0),
  ]) {
    testWidgets('draws $name', (tester) async {
      final stage = _Stage(tester);
      await stage.open(lat, lon, zoom);
      final time = await stage.settle();
      debugPrint('$name: sharp after $time ms, ${stage.sheets.bytes >> 20} MB');
      expect(stage.sheets.bytes, lessThanOrEqualTo(StreetSheets.limit));
      await stage.shot(name);
      await stage.close();
    });
  }

  testWidgets('a pinch shows the old picture until a sharp one is there', (tester) async {
    final stage = _Stage(tester);
    await stage.open(49.0095, 8.4037, 14.5);
    await stage.settle();
    await stage.move(49.0095, 8.4037, 15.2);
    expect(stage.sheets.isComplete, isFalse);
    await stage.shot('moving_in');
    await stage.settle();
    await stage.shot('moving_in_done');
    // The view from afar comes when all else is done.
    await stage.idle();
    await stage.move(49.0095, 8.4037, 13.9);
    await stage.shot('moving_out');
    await stage.settle();
    // All the way out and in again, faster than anything can be drawn.
    await stage.move(48.9, 8.6, 9, frames: 12);
    await stage.move(48.7838, 9.1817, 16, frames: 12);
    await stage.settle();
    await stage.shot('moving_far_done');
    await stage.close();
  });

  testWidgets('more of the map arrives during a pinch, and the picture stays', (tester) async {
    final stage = _Stage(tester);
    await stage.open(49.0095, 8.4037, 14.5);
    await stage.settle();
    // The view from afar is there too.
    await stage.idle();
    await stage.move(49.0095, 8.4037, 14.3, frames: 4);
    for (final tell in [..._Stage.streets.listeners]) {
      tell(_Stage.streets.area, null);
    }
    await stage.move(49.0095, 8.4037, 14, frames: 4);
    final pixels = (await tester.runAsync((await stage.picture()).toByteData))!;
    const land = [0xEE, 0xF2, 0xF1];
    var empty = 0, all = 0;
    for (var i = 0; i < pixels.lengthInBytes; i += 40, all++) {
      if ([for (var k = 0; k < 3; k++) pixels.getUint8(i + k)].indexed.every((x) => x.$2 == land[x.$1])) empty++;
    }
    expect(empty / all, lessThan(.2));
    await stage.close();
  });

  testWidgets('names keep their place while the map is moved', (tester) async {
    final stage = _Stage(tester);
    await stage.open(48.9933, 8.4011, 15.3);
    await stage.settle();
    final before = stage.names();
    expect({for (final (name, _, _) in before.keys) name}, containsAll(['Ebertstraße', 'Ettlinger Straße', 'Alb']));
    await stage.move(48.9983, 8.4041, 15.3, frames: 60);
    await stage.shot('moved');
    await stage.settle();
    final after = stage.names();
    const inner = Rect.fromLTRB(20, 20, 391, 894);
    final o = stage.map.camera.pixelOrigin;
    var kept = 0;
    for (final MapEntry(:key) in before.entries) {
      if (!inner.contains(Offset(key.$2 - o.dx, key.$3 - o.dy))) continue;
      kept++;
      expect(after.keys, contains(key));
    }
    expect(kept, greaterThan(5));
    await stage.close();
  });

  testWidgets('at rest the picture has the full resolution of the screen', (tester) async {
    final stage = _Stage(tester);
    await stage.open(49.0095, 8.4037, 15.37);
    await stage.settle();
    final shown = await stage.picture();
    // The same part of the map, drawn straight to an image of that size.
    final c = stage.map.camera, x = (c.pixelOrigin.dx * _ratio).round(), y = (c.pixelOrigin.dy * _ratio).round();
    final recorder = ui.PictureRecorder(), canvas = Canvas(recorder)..scale(_ratio);
    final part = Offset(x / _ratio, y / _ratio) & const Size(411, 914);
    stage.sheets.ground.draw(canvas, c.zoom, part).forEach((_) {});
    final direct = (await tester.runAsync(() => recorder.endRecording().toImage(shown.width, shown.height)))!;
    final a = (await tester.runAsync(shown.toByteData))!, b = (await tester.runAsync(direct.toByteData))!;
    var same = 0;
    for (var i = 0; i < a.lengthInBytes; i += 4) {
      // Names are drawn only on one of the two.
      if ((a.getUint8(i) - b.getUint8(i)).abs() < 12) same++;
    }
    expect(same / (a.lengthInBytes / 4), greaterThan(.93));
    await stage.close();
  });
}
