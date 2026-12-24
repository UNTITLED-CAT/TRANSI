import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/app_model.dart';
import 'package:transi/logic/beyond.dart';
import 'package:transi/logic/cells.dart';
import 'package:transi/logic/clock.dart' as clock;
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/online.dart';
import 'package:transi/logic/packs.dart';
import 'package:transi/logic/service.dart';
import 'package:transi/logic/squares.dart';
import 'package:transi/logic/updates.dart';
import 'package:transi/main.dart';
import 'package:transi/ui/street_layer.dart';
import 'package:transi/ui/vehicles.dart';
import 'package:transit_core/transit_core.dart';

const _hbf = PlaceRef('Karlsruhe Hbf', 48.99328, 8.40113);

/// What a traveller in Karlsruhe has saved.
const usualTrips = [
  SavedTrip(_hbf, PlaceRef('Stuttgart Hbf', 48.785, 9.18292)),
  SavedTrip(
    PlaceRef('Karlsruhe Ebertstraße', 48.99455, 8.39507),
    PlaceRef('Karlsruhe Mühlburger Tor', 49.0107, 8.3831),
  ),
  SavedTrip(PlaceRef('Karlsruhe Europaplatz', 49.00991, 8.39431), _hbf),
  SavedTrip(_hbf, PlaceRef('Karlsruhe-Durlach', 49.00214, 8.46266)),
];

/// The whole app on a phone-sized stage, with the real timetable, a clock that the test
/// sets, and an internet that answers what the test says.
class Phone {
  Phone(this.tester, this.model);

  static RegionData data = _region('../transit_core/assets/karlsruhe');

  static RegionData _region(String path) =>
      RegionData.parse(File('$path.pack').readAsBytesSync(), File('$path.shapes').readAsBytesSync());

  static Uint8List _asset(String kind) => File('../transit_core/assets/karlsruhe.$kind').readAsBytesSync();

  static RegionInfo info = RegionInfo.fromJson(
    jsonDecode(File('../transit_core/assets/karlsruhe.json').readAsStringSync()) as Map<String, dynamic>,
  );

  /// The regions on a phone that has only what came with the app.
  static Packs packs(Directory dir, {Uint8List? Function(String name)? fetch}) => Packs(
    dir,
    asset: (name) async => File('../transit_core/assets/$name').readAsBytesSync(),
    fetch: (name, {progress}) async => fetch?.call(name),
  );

  static Streets streets = Streets.read(
    Uint8List.fromList(gzip.decode(File('../transit_core/assets/karlsruhe.streets').readAsBytesSync())),
  );

  static Future<Phone> open(
    WidgetTester tester,
    int time, {
    Map<String, dynamic>? Function(String path)? online,
    Map<Run, RunLive> delays = const {},
    void Function(Store)? prepare,
    PlaceRef? here,
    double textScale = 1,
    Size size = const Size(390, 844),
    double ratio = 2,
    bool streets = false,
    Uint8List? Function(String name)? files,
    MapSquares Function(Directory dir, Streets streets)? squares,
    FollowService? service,
    CellStore Function(Directory dir, String source)? cells,
    Future<void> Function()? reopen,
    bool beyond = false,
    Updates Function(Directory dir)? updates,
  }) async {
    clock.now = () => time + tester.binding.clock.now().difference(_start).inSeconds;
    clock.exactNow = () => time + tester.binding.clock.now().difference(_start).inMilliseconds / 1000;
    _start = tester.binding.clock.now();
    debugDisableShadows = false;
    tester.view
      ..physicalSize = size * ratio
      ..devicePixelRatio = ratio
      // A clock at the top and a line for gestures at the bottom, as on the phone.
      ..padding = FakeViewPadding(top: 30 * ratio, bottom: 20 * ratio)
      ..viewPadding = FakeViewPadding(top: 30 * ratio, bottom: 20 * ratio);
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('dev.fluttercommunity.plus/connectivity'),
      (_) async => ['mobile'],
    );
    messenger.setMockStreamHandler(
      const EventChannel('dev.fluttercommunity.plus/connectivity_status'),
      MockStreamHandler.inline(onListen: (_, _) {}),
    );
    Phone.here = here;
    messenger.setMockMethodCallHandler(const MethodChannel('flutter.baseflow.com/geolocator'), (call) async {
      final p = Phone.here;
      return switch (call.method) {
        // Denied, or allowed while the app is in use.
        'checkPermission' || 'requestPermission' => p == null ? 0 : 2,
        'getCurrentPosition' => {'latitude': p!.lat, 'longitude': p.lon, 'timestamp': 0},
        _ => null,
      };
    });
    final dir = Directory.systemTemp.createTempSync('transi');
    addTearDown(() => dir.deleteSync(recursive: true));
    final store = Store(File('${dir.path}/state.json'))
      ..trips = [...usualTrips]
      ..filters = const Filters(deutschlandticket: true);
    prepare?.call(store);
    final engine = Engine(data), live = LiveState(delays.isEmpty ? 0 : time, delays);
    engine.live = live;
    final net = Online(get: (p) async => online?.call(p));
    final model =
        AppModel(
            data,
            DirectEngine(engine),
            store,
            net,
            service ?? FollowService(),
            info: info,
            packs: packs(Directory('${dir.path}/regions'), fetch: files),
            streets: streets ? Phone.streets : null,
            cells: cells?.call(Directory('${dir.path}/times'), data.table.source),
            base: (pack: _asset('pack'), shapes: _asset('shapes')),
            squares: squares?.call(Directory('${dir.path}/map'), Phone.streets),
            beyond: beyond ? Beyond(net, Directory('${dir.path}/stops')) : null,
            reopen: reopen,
            updates: updates?.call(dir),
          )
          ..region = live
          ..here = here;
    await tester.pumpWidget(RepaintBoundary(key: _root, child: TransiApp((_) => model)));
    final stage = Phone(tester, model);
    await stage.settle();
    return stage;
  }

  /// Where the phone says it is. Null: the traveller does not allow it.
  static PlaceRef? here;
  static late DateTime _start;
  static const _root = ValueKey('root');

  final WidgetTester tester;
  final AppModel model;

  /// Lets answers arrive and movements end. The app itself never stops: its map ticks on.
  Future<void> settle() async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// Waits until the streets are drawn. Images come from outside of the time of the test.
  Future<void> sharpen() async {
    final paint = find.descendant(of: find.byType(StreetLayer), matching: find.byType(CustomPaint));
    StreetSheets sheets() => (tester.widget<CustomPaint>(paint.first).painter as dynamic).sheets as StreetSheets;
    for (var i = 0; i < 2000 && !sheets().isComplete; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1)));
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(sheets().isComplete, isTrue);
  }

  /// Scrolls the panel until it shows [f].
  Future<void> see(Finder f) async {
    if (f.evaluate().isEmpty) {
      final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
      await tester.scrollUntilVisible(f, 150, scrollable: list.last);
    }
    await tester.ensureVisible(f.first);
    await tester.pump(const Duration(milliseconds: 300));
  }

  /// Touches a section of the menu.
  Future<void> section(String name) => tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(name)));

  /// The back gesture of the phone.
  Future<void> swipeBack() async {
    await tester.binding.handlePopRoute();
    await settle();
  }

  Future<void> tap(Object what) async {
    final f = what is Finder ? what : find.text(what as String);
    await see(f);
    await tester.ensureVisible(f.first);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(f.first);
    await settle();
  }

  /// Writes a picture when SHOTS names a folder.
  Future<void> shot(String name) async {
    final dir = Platform.environment['SHOTS'];
    if (dir == null) return;
    await tester.runAsync(() async {
      final box = tester.renderObject<RenderRepaintBoundary>(find.byKey(_root));
      final image = await box.toImage(pixelRatio: tester.view.devicePixelRatio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$dir/$name.png').writeAsBytesSync(bytes!.buffer.asUint8List());
    });
  }

  /// The vehicles as they stand on the map.
  VehicleScene get scene => tester.widget<VehiclesLayer>(find.byType(VehiclesLayer)).scene;

  /// Touches the number of a line on the map.
  Future<void> tapVehicle(String line) async {
    await tester.tapAt(scene.shown.firstWhere((v) => v.line.name == line && v.number != null).number!.center);
    await settle();
  }

  /// Takes the app down, so that no timer is left behind.
  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    model.dispose();
    await tester.pump(const Duration(seconds: 5));
    debugDisableShadows = true;
  }
}

Future<void> loadFonts() async {
  final dir = '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  Future<void> font(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(File('$dir/$f').readAsBytes().then((b) => b.buffer.asByteData()));
    }
    await loader.load();
  }

  await font('Roboto', ['Roboto-Regular.ttf', 'Roboto-Medium.ttf', 'Roboto-Bold.ttf']);
  await font('MaterialIcons', ['MaterialIcons-Regular.otf']);
}
