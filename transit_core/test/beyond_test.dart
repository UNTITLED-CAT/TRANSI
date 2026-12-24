import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:transit_core/transit_core.dart';

/// Real answers of Transitous, shortened: Karlsruhe to Freiburg on 28 December 2026.
final Map<String, dynamic> answers = jsonDecode(File('test/beyond.json').readAsStringSync()) as Map<String, dynamic>;

void main() {
  test('places: the town stands behind the name when that leaves it out, and nothing comes twice', () {
    final places = readPlaces(answers['places'] as List<dynamic>);
    expect(places.first.full, 'Freiburg Hauptbahnhof');
    expect([for (final p in places) p.full], contains('Hauptbahnhof Süd, München'));
    expect({for (final p in places) p.full}, hasLength(places.length));
  });

  test('a way: rides with platforms, the walk at a change, and what is left there', () {
    final ways = readPlan(answers['plan'] as Map<String, dynamic>, 'A', 'B');
    expect(ways, hasLength(2));
    final w = ways.first;
    expect([for (final r in w.rides) (r.ride.line, trainNumber(r.name))], [('RE2', '4727'), ('RB26', '17123')]);
    expect(w.way.transfers, 1);
    expect(w.rides.first.ride.from.name, 'Karlsruhe Hauptbahnhof');
    expect(w.rides.first.from.track, '7');
    expect((w.way.legs.first as Walk).from, 'A');
    expect((w.way.legs.last as Walk).to, 'B');
    expect(w.way.departure, localTime(2026, 12, 28, 14, 7));
    final change = w.way.legs.whereType<Walk>().elementAt(1).seconds;
    expect(w.way.spare, w.rides[1].departure - w.rides[0].arrival - change);
    expect(ways[1].way.spare, Journey.noChange);
    expect(readPlan(const {}, 'A', 'B'), isEmpty);
  });

  test('the question for ways names what is allowed', () {
    final t = localTime(2026, 12, 28, 18);
    expect(planPath(49, 8.4, 48, 7.8, t), isNot(contains('transitModes')));
    final path = planPath(
      49,
      8.4,
      48,
      7.8,
      t,
      arrive: true,
      options: const SearchOptions(avoid: {Mode.longDistance}, maxTransfers: 2, extraTransferTime: 300),
    );
    final q = Uri.parse(path).queryParameters;
    expect(q['time'], startsWith('2026-12-28T17:00:00'));
    expect((q['arriveBy'], q['maxTransfers'], q['additionalTransferTime']), ('true', '2', '5'));
    expect(q['transitModes']!.split(','), allOf(contains('REGIONAL_RAIL'), isNot(contains('HIGHSPEED_RAIL'))));
  });

  test('departures tell their kind', () {
    final calls = readDepartures(answers['departures'] as Map<String, dynamic>);
    expect(calls.first.name, 'RB26 (17126)');
    expect(modeOf(calls.first.kind), Mode.regional);
    expect(modeOf('GONDOLA'), Mode.other);
  });
}
