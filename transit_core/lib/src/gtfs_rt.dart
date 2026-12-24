import 'dart:convert';
import 'dart:typed_data';

/// What a GTFS-Realtime feed says about one trip on one day.
class TripUpdate {
  TripUpdate(this.tripId, this.date, this.cancelled, this.stops);

  final String tripId;

  /// "20261224"
  final String date;
  final bool cancelled;
  final List<StopUpdate> stops;
}

class StopUpdate {
  StopUpdate(this.sequence, this.arrival, this.departure, {this.skipped = false});

  final int sequence;

  /// Delay in seconds, or null when the feed gives none.
  final int? arrival, departure;
  final bool skipped;
}

class RealtimeFeed {
  RealtimeFeed(this.time, this.trips);

  /// When the source made the feed.
  final int time;
  final List<TripUpdate> trips;
}

/// Reads the trip updates of a GTFS-Realtime message. Only the fields needed here are
/// decoded, so the package needs no protobuf dependency.
RealtimeFeed readRealtimeFeed(Uint8List bytes) {
  var time = 0;
  final trips = <TripUpdate>[];
  final feed = _Proto(bytes);
  while (feed.next()) {
    if (feed.field == 1) {
      final head = feed.message();
      while (head.next()) {
        if (head.field == 3) time = head.integer();
      }
    } else if (feed.field == 2) {
      final entity = feed.message();
      while (entity.next()) {
        if (entity.field == 3) trips.add(_tripUpdate(entity.message()));
      }
    }
  }
  return RealtimeFeed(time, trips);
}

TripUpdate _tripUpdate(_Proto m) {
  var id = '', date = '', relation = 0;
  final stops = <StopUpdate>[];
  while (m.next()) {
    if (m.field == 1) {
      final trip = m.message();
      while (trip.next()) {
        if (trip.field == 1) id = trip.text();
        if (trip.field == 3) date = trip.text();
        if (trip.field == 4) relation = trip.integer();
      }
    } else if (m.field == 2) {
      final s = m.message();
      var sequence = 0, rel = 0;
      int? arrival, departure;
      while (s.next()) {
        if (s.field == 1) sequence = s.integer();
        if (s.field == 2) arrival = _delay(s.message());
        if (s.field == 3) departure = _delay(s.message());
        if (s.field == 5) rel = s.integer();
      }
      if (rel != 2) stops.add(StopUpdate(sequence, arrival, departure, skipped: rel == 1));
    }
  }
  // Some sources cancel a trip by skipping every stop of it.
  final gone = relation == 3 || relation == 7 || (stops.isNotEmpty && stops.every((s) => s.skipped));
  return TripUpdate(id, date, gone, stops);
}

int? _delay(_Proto m) {
  int? out;
  while (m.next()) {
    if (m.field == 1) out = m.integer();
  }
  return out;
}

class _Proto {
  _Proto(this._b);

  final Uint8List _b;
  int _i = 0, field = 0, _wire = 0, _value = 0;
  Uint8List _data = Uint8List(0);

  /// Reads the next field whole, so that unread fields are skipped.
  bool next() {
    if (_i >= _b.length) return false;
    final tag = _varint();
    field = tag >> 3;
    _wire = tag & 7;
    switch (_wire) {
      case 0:
        _value = _varint();
      case 1:
        _take(8);
      case 2:
        _take(_varint());
      case 5:
        _take(4);
      default:
        throw FormatException('Broken realtime feed: wire type $_wire at byte $_i');
    }
    return true;
  }

  void _take(int n) {
    if (n < 0 || _i + n > _b.length) throw FormatException('Broken realtime feed: cut off at byte $_i');
    _data = Uint8List.sublistView(_b, _i, _i += n);
  }

  int _varint() {
    var out = 0, shift = 0;
    while (true) {
      if (_i >= _b.length) throw FormatException('Broken realtime feed: cut off at byte $_i');
      final b = _b[_i++];
      out |= (b & 127) << shift;
      if (b < 128) return out;
      shift += 7;
    }
  }

  int integer() => _wire == 0 ? _value : 0;
  String text() => utf8.decode(_data, allowMalformed: true);
  _Proto message() => _Proto(_wire == 2 ? _data : Uint8List(0));
}
