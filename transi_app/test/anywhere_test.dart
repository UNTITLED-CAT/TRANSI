import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:transi/logic/beyond.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/settings.dart';
import 'package:transi/ui/map_boards.dart';
import 'package:transi/ui/panels/far_run_panel.dart';
import 'package:transi/ui/panels/station_panel.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

/// A town far from every region, with one tram that comes every ten minutes. The internet knows
/// it, the phone does not.
class Town {
  Town(this.start);

  final int start;
  final asked = <String>[];
  bool silent = false;
  int late = 0;

  static const lat = 52.52, lon = 13.40;
  static const names = ['Hafen (Berlin)', 'Markt (Berlin)', 'Museum (Berlin)', 'Zoo (Berlin)'];
  static double _lon(int i) => lon - .012 + i * .008;

  int count(String what) => asked.where((p) => p.contains(what)).length;

  String _iso(int t) => DateTime.fromMillisecondsSinceEpoch(t * 1000, isUtc: true).toIso8601String();

  Map<String, Object> _place(int i) => {'name': names[i], 'lat': lat, 'lon': _lon(i)};

  /// The first tram left the harbour a minute before the start, and takes three minutes a stop.
  int _leaves(int trip, int stop) => start - 60 + trip * 600 + stop * 180;

  Map<String, dynamic>? call(String path) {
    asked.add(path);
    if (silent) return null;
    if (path.contains('/map/stops')) {
      return {
        'list': [
          // The four tiles around the town ask one after the other.
          for (var i = 0; i < names.length; i++)
            if (_inside(path, lat, _lon(i)))
              {
                ..._place(i),
                'importance': .01,
                'modes': ['TRAM'],
              },
        ],
      };
    }
    if (path.contains('/map/trips')) {
      return {
        'list': [
          for (var trip = 0; trip < 3; trip++)
            for (var i = 0; i + 1 < names.length; i++)
              {
                'trips': [
                  {'tripId': 'tram$trip', 'displayName': 'M7'},
                ],
                'mode': 'TRAM',
                'routeColor': '0055aa',
                'realTime': true,
                'from': _place(i),
                'to': _place(i + 1),
                'scheduledDeparture': _iso(_leaves(trip, i)),
                'departure': _iso(_leaves(trip, i) + late),
                'scheduledArrival': _iso(_leaves(trip, i + 1) - 20),
                'arrival': _iso(_leaves(trip, i + 1) - 20 + late),
                'polyline': '',
              },
        ],
      };
    }
    if (path.contains('/trip?')) {
      Map<String, Object> call(int i) => {
        ..._place(i),
        'scheduledDeparture': _iso(_leaves(0, i)),
        'departure': _iso(_leaves(0, i)),
        'scheduledArrival': _iso(_leaves(0, i) - 20),
        'arrival': _iso(_leaves(0, i) - 20),
      };
      return {
        'legs': [
          {
            'displayName': 'M7',
            'mode': 'TRAM',
            'routeColor': '0055aa',
            'realTime': true,
            'headsign': 'Zoo (Berlin)',
            'agencyName': 'Stadtwerke',
            'from': call(0),
            'intermediateStops': [call(1), call(2)],
            'to': call(3),
          },
        ],
      };
    }
    return {'stopTimes': <dynamic>[]};
  }

  static bool _inside(String path, double lat, double lon) {
    final q = Uri.parse(path).queryParameters;
    final [south, west] = [for (final v in q['min']!.split(',')) double.parse(v)];
    final [north, east] = [for (final v in q['max']!.split(',')) double.parse(v)];
    return lat >= south && lat < north && lon >= west && lon < east;
  }
}

void main() {
  setUpAll(loadFonts);
  final start = localTime(2026, 12, 28, 10);

  Future<(Phone, Town)> open(
    WidgetTester tester, {
    LiveMode mode = LiveMode.saving,
    void Function(Town)? before,
    void Function(Store)? prepare,
  }) async {
    final town = Town(start);
    before?.call(town);
    final p = await Phone.open(
      tester,
      start,
      online: town.call,
      beyond: true,
      prepare: (s) {
        s
          ..trips = const []
          ..live = LiveSettings(onMobile: mode);
        prepare?.call(s);
      },
    );
    expect(town.count('/map/'), 0, reason: 'the region is on the phone');
    return (p, town);
  }

  void go(WidgetTester tester, double lat, double lon, double zoom) =>
      tester.widget<TransitMap>(find.byType(TransitMap)).controller.move(LatLng(lat, lon), zoom);

  testWidgets('a town that the phone knows nothing of: vehicles, stops, express, trip', (tester) async {
    final (p, town) = await open(tester);
    go(tester, Town.lat, Town.lon, 14.5);
    await p.settle();
    expect(town.count('/map/trips'), 1);
    final tram = p.scene.shown.single;
    expect(tram.line.name, 'M7');
    expect(tram.live, isTrue);
    expect(Beyond.isFar(tram.run), isTrue);
    expect(find.bySemanticsLabel(RegExp('^Markt')), findsWidgets);

    await p.tap('Экспресс');
    await p.settle();
    final markt = tester.widgetList<BoardCard>(find.byType(BoardCard)).firstWhere((b) => b.place.name == Town.names[1]);
    // The trams go to the east, the next one is there in two minutes.
    expect(
      [for (final r in markt.rows) (r.departure.line.name, r.time - start)],
      [('M7', 120), ('M7', 720), ('M7', 1320)],
    );
    expect(p.model.directions(markt.place).side(markt.rows.first.departure.line, Town.names[3])!.name, 'east');
    await p.shot('98-town');
    await p.tap('Экспресс');

    await p.tapVehicle('M7');
    expect(find.byType(FarRunPanel), findsOne);
    expect(find.text('подъезжает: Markt (Berlin)'), findsOne);
    expect(p.scene.shown.single.run, tram.run);
    // A stop of the trip is a station like any other.
    await p.tap(find.descendant(of: find.byType(FarRunPanel), matching: find.text('Museum (Berlin)')));
    expect(tester.widget<StationPanel>(find.byType(StationPanel)).place.name, Town.names[2]);
    await p.swipeBack();
    await p.swipeBack();

    // Back at home nothing of it is left.
    go(tester, 49.009, 8.404, 14.5);
    await p.settle();
    expect(p.scene.shown.where((v) => Beyond.isFar(v.run)), isEmpty);
    expect(p.scene.shown, isNotEmpty);
    await p.close();
  });

  testWidgets('who saves data asks seldom, who does not gets new delays', (tester) async {
    for (final (mode, times) in [(LiveMode.saving, 1), (LiveMode.full, 4)]) {
      final (p, town) = await open(tester, mode: mode);
      go(tester, Town.lat, Town.lon, 14.5);
      await p.settle();
      final before = p.scene.shown.single.strip.first;
      town.late = 60;
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(seconds: 10));
      }
      expect(town.count('/map/trips'), closeTo(times, mode == LiveMode.full ? 1 : 0), reason: mode.name);
      expect(town.count('/map/stops'), lessThanOrEqualTo(4));
      expect(p.scene.shown.first.strip.first.dx, greaterThan(before.dx));
      await p.close();
    }
  });

  testWidgets('without the internet the stops that were seen are still there', (tester) async {
    final (p, town) = await open(tester);
    go(tester, Town.lat, Town.lon, 14.5);
    await p.settle();
    town.silent = true;
    p.model.setLive(const LiveSettings(onMobile: LiveMode.timetable));
    final asked = town.asked.length;
    go(tester, 49.009, 8.404, 14.5);
    await p.settle();
    go(tester, Town.lat, Town.lon, 14.5);
    await p.settle();
    expect(town.asked, hasLength(asked));
    expect(p.model.beyond!.places.map((x) => x.ref.name), unorderedEquals(Town.names));
    expect(p.scene.shown, isEmpty);
    await p.close();
  });

  testWidgets('an internet that does not answer is not asked all the time', (tester) async {
    final (p, town) = await open(tester, before: (t) => t.silent = true);
    go(tester, Town.lat, Town.lon, 14.5);
    await p.settle();
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(seconds: 10));
    }
    expect(town.count('/map/trips'), inInclusiveRange(1, 7));
    await p.close();
  });
}
