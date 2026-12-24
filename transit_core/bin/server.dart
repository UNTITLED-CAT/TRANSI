import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

/// The small server between the source and the phones.
///
/// The source sends all of Germany, about 2 MB each time. The server fetches it once a
/// minute, keeps the region, and tells each phone only what changed since it last asked.
///
///   dart run bin/server.dart assets/karlsruhe.pack [port]
///
///   GET /pack           the offline timetable
///   GET /live?since=N   changes after version N, or everything for N = 0
///       &trips=a,b      only these trips, to follow a journey in the background
const source = 'https://realtime.gtfs.de/realtime-free.pb';
const every = Duration(seconds: 60);

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: server.dart PACK_FILE [PORT]');
    exit(64);
  }
  final packed = File(args[0]).readAsBytesSync();
  final hub = LiveHub(Timetable.read(Uint8List.fromList(gzip.decode(packed))));
  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..userAgent = 'transit-core/0.1';

  Future<void> poll() async {
    try {
      final response = await (await client.getUrl(Uri.parse(source))).close().timeout(const Duration(seconds: 40));
      if (response.statusCode != 200) throw HttpException('status ${response.statusCode}');
      final body = BytesBuilder(copy: false);
      await response.forEach(body.add).timeout(const Duration(seconds: 40));
      hub.update(readRealtimeFeed(body.takeBytes()));
    } catch (e) {
      // Phones see the age of the data and fall back to the timetable by themselves.
      stderr.writeln('${DateTime.now().toIso8601String()} could not read the source: $e');
    }
  }

  await poll();
  Timer.periodic(every, (_) => poll());

  final server = await HttpServer.bind(InternetAddress.anyIPv4, args.length > 1 ? int.parse(args[1]) : 8080);
  server.autoCompress = true;
  stdout.writeln('listening on ${server.port}, live data from ${clock(hub.time)}');
  await for (final request in server) {
    final out = request.response;
    if (request.method != 'GET') {
      out.statusCode = HttpStatus.methodNotAllowed;
    } else if (request.uri.path == '/pack') {
      out.headers.contentType = ContentType.binary;
      out.add(packed);
    } else if (request.uri.path == '/live') {
      out.headers.contentType = ContentType.json;
      final query = request.uri.queryParameters;
      final trips = query['trips']?.split(',').take(100).toSet();
      out.write(jsonEncode(hub.changesSince(int.tryParse(query['since'] ?? '') ?? 0, trips: trips)));
    } else {
      out.statusCode = HttpStatus.notFound;
    }
    unawaited(out.close().catchError((Object _) {}));
  }
}
