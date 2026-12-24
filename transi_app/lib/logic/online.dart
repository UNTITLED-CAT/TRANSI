import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:transit_core/transit_core.dart';

import 'clock.dart';

/// Fetches from the internet. Null always means "not now": the app then goes on with what
/// it has. Tests put their own answers in place of [get].
class Online {
  Online({Future<Map<String, dynamic>?> Function(String path)? get}) : _isReal = get == null {
    final fetch = get ?? _get;
    this.get = (path) async => allowed ? await fetch(path) : null;
  }

  /// False: the traveller wants the timetable only, and nothing is fetched.
  bool allowed = true;

  /// Whether the phone is on Wi-Fi or a cable, where the size of an answer is no matter.
  static bool isWifi(List<ConnectivityResult> now) =>
      now.contains(ConnectivityResult.wifi) || now.contains(ConnectivityResult.ethernet);

  late final Future<Map<String, dynamic>?> Function(String path) get;
  final bool _isReal;

  /// When the source answered last, whatever it said.
  int answered = 0;

  /// Fetches a long list and lets [parse] make something of it, beside the screen: the vehicles of
  /// a large city are half a megabyte of text.
  Future<T?> read<T>(String path, T Function(List<dynamic> list) parse) async {
    if (!allowed) return null;
    if (!_isReal) {
      final answer = await get(path);
      return answer == null ? null : parse(answer['list'] as List<dynamic>);
    }
    final body = await _fetch(path);
    return body == null ? null : _parse(body, parse);
  }

  static Future<T?> _parse<T>(Uint8List body, T Function(List<dynamic> list) parse) async {
    try {
      return await Isolate.run(() => parse(jsonDecode(utf8.decode(body)) as List<dynamic>));
    } on Object {
      return null;
    }
  }

  static const _host = 'https://api.transitous.org';
  static const agent = 'transit-core-app/0.1';
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..userAgent = agent;

  /// Bytes received so far, to show how much data the app uses.
  static int received = 0;

  Future<Uint8List?> _fetch(String path) async {
    try {
      final request = await _client.getUrl(Uri.parse('$_host$path'));
      final response = await request.close().timeout(const Duration(seconds: 15));
      answered = now();
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      return await _read(response);
    } on Object {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _get(String path) async {
    final body = await _fetch(path);
    if (body == null) return null;
    try {
      // Lists of places come without a name.
      return switch (jsonDecode(utf8.decode(body))) {
        final List<dynamic> list => {'list': list},
        final other => other as Map<String, dynamic>,
      };
    } on Object {
      return null;
    }
  }

  static Future<Uint8List> _read(HttpClientResponse response) async {
    final body = BytesBuilder(copy: false);
    await response.forEach(body.add).timeout(const Duration(seconds: 30));
    // The size on the way, before unpacking, where the server tells it.
    received += response.contentLength > 0 ? response.contentLength : body.length;
    return body.takeBytes();
  }

  /// Finds [ride] in the online source and reads its present state.
  Future<OnlineTrip?> trip(Timetable table, Ride ride, {String? id}) async {
    if (id != null) {
      final answer = await get(tripPath(id));
      return answer == null ? null : readTrip(answer, table, ride, id: id);
    }
    final from = ride.from;
    final near = await get(departuresPath(from.lat, from.lon, from.departure - 60, count: 40));
    if (near == null) return null;
    for (final c in candidates(readDepartures(near), ride).take(3)) {
      final answer = await get(tripPath(c.tripId));
      final found = answer == null ? null : readTrip(answer, table, ride, id: c.tripId);
      if (found != null) return found;
    }
    return null;
  }
}

/// The delays of all Germany, from which the phone keeps its region: up to 4.3 MB each time.
/// A server of our own would send a few kilobytes instead, see bin/server.dart of the core.
class RegionFeed {
  static final _source = Uri.parse('https://realtime.gtfs.de/realtime-free.pb');
  String? _tag;

  /// Null when nothing is new or the source does not answer.
  Future<LiveState?> fetch(Timetable table) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..autoUncompress = false
      ..userAgent = Online.agent;
    try {
      final request = await client.getUrl(_source);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'gzip');
      if (_tag != null) request.headers.set(HttpHeaders.ifNoneMatchHeader, _tag!);
      final response = await request.close().timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        await response.drain<void>();
        return null;
      }
      final body = await Online._read(response);
      final packed = response.headers.value(HttpHeaders.contentEncodingHeader) == 'gzip';
      final state = matchFeed(table, readRealtimeFeed(packed ? Uint8List.fromList(gzip.decode(body)) : body));
      _tag = response.headers.value(HttpHeaders.etagHeader);
      return state;
    } on Object {
      return null;
    } finally {
      client.close();
    }
  }
}
