import 'dart:io';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

/// Shows the logic at work in a terminal.
///
///   dart run bin/demo.dart "хбф" "штутгарт" [2026-12-28T08:00] [--live] [--deutschlandticket]
///       [--direct] [--calm] [--by] [--via "Place"]
///
/// --by treats the time as the latest arrival. --live fetches the present delays once.
Future<void> main(List<String> args) async {
  final flags = args.where((a) => a.startsWith('--')).toSet();
  final viaAt = args.indexOf('--via');
  final via = viaAt >= 0 && viaAt + 1 < args.length ? args[viaAt + 1] : null;
  final words = [
    for (final (i, a) in args.indexed)
      if (!a.startsWith('--') && (via == null || i != viaAt + 1)) a,
  ];
  if (words.length < 2) {
    stderr.writeln('usage: demo.dart FROM TO [LOCAL_TIME] [--live] [--deutschlandticket] [--direct] [--calm] [--by]');
    exit(64);
  }
  final watch = Stopwatch()..start();
  final pack = File.fromUri(Platform.script.resolve('../assets/karlsruhe.pack'));
  final table = Timetable.read(Uint8List.fromList(gzip.decode(pack.readAsBytesSync())));
  final places = PlaceIndex(table);
  Endpoint find(String name) {
    final hits = places.search(name, lat: 49.0094, lon: 8.4044);
    if (hits.isEmpty) {
      stderr.writeln('No place called "$name" in this timetable');
      exit(1);
    }
    return hits.first.endpoint(table);
  }

  final a = find(words[0]), b = find(words[1]);
  final realNow = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  var now = realNow;
  if (words.length > 2) {
    final w = DateTime.parse(words[2]);
    now = localTime(w.year, w.month, w.day, w.hour, w.minute);
  }
  var live = const LiveState.none();
  if (flags.contains('--live')) {
    final client = HttpClient()..userAgent = 'transit-core/0.1';
    final response = await (await client.getUrl(Uri.parse('https://realtime.gtfs.de/realtime-free.pb'))).close();
    final body = BytesBuilder();
    await response.forEach(body.add);
    client.close();
    live = matchFeed(table, readRealtimeFeed(body.takeBytes()));
    print('live data: ${live.runs.length} trips, ${live.age(realNow)} s old');
  }
  final loaded = watch.elapsedMilliseconds;
  final options = SearchOptions(
    avoid: {if (flags.contains('--deutschlandticket')) Mode.longDistance},
    maxTransfers: flags.contains('--direct') ? 0 : 4,
    extraTransferTime: flags.contains('--calm') ? 300 : 0,
  );
  watch.reset();
  final from = flags.contains('--by') ? now - 8 * 3600 : now;
  final router = Router(Network.build(table, from, now + 10 * 3600, live: live), options);
  final ways = flags.contains('--by')
      ? router.searchArriving(a, b, now)
      : via != null
      ? router.searchVia(a, [(find(via), 0)], b, now, now + 3600)
      : router.search(a, b, now, now + 3600);
  print(
    '${a.name} - ${b.name}, ${clock(now)}: ${ways.length} ways in ${watch.elapsedMilliseconds} ms (loaded in $loaded ms)',
  );

  String late(int seconds) => seconds == 0 ? '' : ' (${seconds > 0 ? '+' : ''}${(seconds / 60).round()})';
  final tracker = Tracker(table, a, b, TrackOptions(search: options));
  for (final way in ways) {
    final s = tracker.check(way, now, live);
    print(
      '\n${clock(way.departure)} - ${clock(way.arrival)}, ${(way.arrival - way.departure) ~/ 60} min, changes: ${way.transfers}',
    );
    for (final r in s.rides) {
      print(
        '  ${r.ride.line.padRight(6)} ${clock(r.ride.from.departure)}${late(r.departureDelay)} ${r.ride.from.name}'
        ' - ${clock(r.ride.to.arrival)}${late(r.arrivalDelay)} ${r.ride.to.name}${r.live ? ' [live]' : ''}',
      );
      final v = locate(table, r.ride.run, now, live: live);
      if (v != null) {
        final (y, x) = v.label;
        var metres = 0.0;
        for (var i = 1; i < v.strip.length; i++) {
          metres += distance(v.strip[i - 1].$1, v.strip[i - 1].$2, v.strip[i].$1, v.strip[i].$2);
        }
        print('         now near ${y.toStringAsFixed(4)}, ${x.toStringAsFixed(4)}, strip of ${metres.round()} m');
      }
    }
    for (final c in s.changes) {
      final backup = c.backup;
      print(
        '  change ${c.index + 1}: ${c.risk.name}, ${(c.spare / 60).floor()} min to spare'
        '${backup == null ? '' : '; if it fails: ${backup.rides.map((r) => r.line).join(', ')}, there at ${clock(backup.arrival)}'}',
      );
    }
  }
}
