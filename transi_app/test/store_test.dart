import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/settings.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

void main() {
  test('the usual trips start and end at real places of the pack', () {
    final index = PlaceIndex(Phone.data.table);
    for (final p in {
      for (final t in usualTrips) ...[t.from, t.to],
    }) {
      final place = p.now(index);
      expect(index.places.map((x) => x.name), contains(place.name));
      expect(distance(place.lat, place.lon, p.lat, p.lon), lessThan(50), reason: p.name);
    }
  });

  test('everything is remembered, and a damaged file does no harm', () {
    final dir = Directory.systemTemp.createTempSync('store');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/state.json');
    const a = PlaceRef('A', 49, 8), b = PlaceRef('B', 49.1, 8);
    final way = Engine(Phone.data)
        .search(Query(usualTrips.first.from, usualTrips.first.to, localTime(2026, 12, 28, 8), const Filters()))
        .first;
    Store(file)
      ..trips = const [SavedTrip(a, b)]
      ..recent = const [b]
      ..filters = const Filters(without: {Mode.bus}, maxTransfers: 1, margin: 5, maxWalk: 15, pace: 1.3)
      ..followed = Followed(way, a, b, const Filters(), missed: 0)
      ..live = const LiveSettings(onMobile: LiveMode.timetable)
      ..vehicles = const VehicleLook(length: .5, maxLength: 300)
      ..mapBoards = true
      ..express = const ExpressLook(rows: 6)
      ..notices = const NoticeSettings(leaveAhead: 600, off: {NoticeKind.faster})
      ..camera = (49.01, 8.4, 15.5)
      ..stations = const [b, a]
      ..hidden = {MapLayer.unsure}
      ..hiddenModes = {Mode.bus, ...ModeGroup.city.modes}
      ..ticketOnly = true
      ..save();
    final s = Store(file)..load();
    expect(s.trips, const [SavedTrip(a, b)]);
    expect(s.recent, const [b]);
    expect(
      s.filters.toJson(),
      const Filters(without: {Mode.bus}, maxTransfers: 1, margin: 5, maxWalk: 15, pace: 1.3).toJson(),
    );
    expect(s.followed!.journey.rebind(Phone.data.table)!.rides.first.run, way.rides.first.run);
    expect(s.followed!.missed, 0);
    expect((s.live.onWifi, s.live.onMobile), (LiveMode.full, LiveMode.timetable));
    expect((s.vehicles.length, s.vehicles.maxLength, s.vehicles.width), (.5, 300, const VehicleLook().width));
    expect(s.mapBoards, isTrue);
    expect((s.express.rows, s.express.within), (6, 60));
    expect((s.notices.leaveAhead, s.notices.getOffAhead), (600, 150));
    expect((s.notices.tells(NoticeKind.faster), s.notices.tells(NoticeKind.tight)), (false, true));
    expect(s.camera, (49.01, 8.4, 15.5));
    expect(s.isNew, isFalse);
    expect(s.stations, const [b, a]);
    expect(s.hidden, {MapLayer.unsure});
    expect(s.hiddenModes, {Mode.bus, Mode.tram, Mode.subway, Mode.suburban});
    expect(s.ticketOnly, isTrue);
    // As 0.16.4 wrote it.
    final old = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
      ..remove('hiddenModes')
      ..['hidden'] = ['buses', 'streets']
      ..['filters'] = {
        'without': ['tram', 'suburban'],
        'maxWalk': 20,
      };
    file.writeAsStringSync(jsonEncode(old));
    final before = Store(file)..load();
    expect(before.hidden, {MapLayer.streets});
    expect(before.hiddenModes, {Mode.bus});
    expect(before.filters.without, ModeGroup.city.modes);
    expect(before.filters.maxWalk, Filters.anyWalk);
    Filters read(Object without, int walk) => Filters.fromJson({'without': without, 'maxWalk': walk});
    expect(read(['tram'], 10).without, isEmpty);
    expect(read(['tram'], 10).maxWalk, 15);

    file.writeAsStringSync('{"trips": [');
    expect((Store(file)..load()).trips, isEmpty);
    expect(File('${file.path}.damaged').existsSync(), isTrue);
  });

  test('the engine works in an isolate of its own', () async {
    File asset(String n) => File('../transit_core/assets/$n');
    final engine = await IsolateEngine.start(
      asset('karlsruhe.pack').readAsBytesSync(),
      asset('karlsruhe.shapes').readAsBytesSync(),
    );
    addTearDown(engine.close);
    final q = Query(usualTrips[1].from, usualTrips[1].to, localTime(2026, 12, 28, 8, 30), const Filters());
    final ways = await engine.ask(_search(q));
    expect(ways.first.rides.first.line, '2');
    await expectLater(engine.ask(_fail), throwsStateError);
    expect(await engine.ask(_search(q)), isNotEmpty);
  });
}

List<Journey> Function(Engine) _search(Query q) =>
    (e) => e.search(q);
int _fail(Engine e) => throw ArgumentError('no');
