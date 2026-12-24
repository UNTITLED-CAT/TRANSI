import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:transi/logic/data.dart';
import 'package:transi/ui/street_layer.dart';
import 'package:transi/ui/transit_map.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

/// The whole app over real streets, at the size and density of a real phone.
void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 28, 17, 40);
  const home = PlaceRef('Моё место', 48.9932, 8.3930);

  testWidgets('streets lie under everything, and can be taken away', (tester) async {
    final s = await Phone.open(tester, evening, here: home, streets: true, ratio: 2.625, size: const Size(411, 914));
    final map = tester.widget<TransitMap>(find.byType(TransitMap)).controller;
    await s.sharpen();
    await s.shot('m1-map');
    for (final (name, lat, lon, zoom) in const [
      ('m2-hbf', 48.9915, 8.4011, 15.3),
      ('m3-mathystrasse', 49.0005, 8.3975, 15.6),
      ('m4-close', 48.9925, 8.4005, 17.2),
      ('m5-wide', 48.95, 8.6, 10.2),
    ]) {
      map.move(LatLng(lat, lon), zoom);
      await s.settle();
      await s.sharpen();
      await s.shot(name);
    }
    map.move(const LatLng(49.0045, 8.4005), 14.2);
    await s.tap('Экспресс');
    await s.sharpen();
    await s.shot('m6-express');
    s.model.showLayer(MapLayer.streets, on: false);
    await s.settle();
    expect(find.byType(StreetLayer), findsNothing);
    await s.shot('m7-no-streets');
    await s.close();
  });
}
