import 'package:transit_core/transit_core.dart';

import 'data.dart';

/// A trip as the traveller puts it together, before the phone looks for the rides in it.
class Draft {
  Draft(this.places, {List<int>? stays, List<Journey?>? pins, this.time, this.arrive = false})
    : stays = stays ?? List.filled(places.length, 0),
      pins = pins ?? List.filled(places.length - 1, null);

  /// The parts of a journey, each from one change to the next, with the ways that it took.
  static (Draft, List<Journey>) of(Journey j, PlaceRef from, PlaceRef to) {
    final places = [from], stays = [0], links = <Journey>[];
    var part = <Leg>[];
    void end(PlaceRef place, int stay) {
      if (part.isNotEmpty) {
        links.add(_part(part, links.lastOrNull?.arrival ?? j.departure));
        places.add(place);
        stays.add(stay);
      } else {
        // Two pauses at one place, or one before anything else.
        stays.last += stay;
      }
      part = [];
    }

    for (final (i, leg) in j.legs.indexed) {
      if (leg is Stay) {
        end(PlaceRef(leg.place, leg.lat, leg.lon), leg.seconds);
        continue;
      }
      // At one and the same stop there is no way to go.
      if (leg is Walk && leg.from == leg.to && i > 0) continue;
      part.add(leg);
      final next = j.legs.skip(i + 1).where((l) => l is! Walk).firstOrNull;
      if (leg is Ride && next is Ride) end(PlaceRef(leg.to.name, leg.to.lat, leg.to.lon), 0);
    }
    if (part.isNotEmpty) end(to, 0);
    places.last = to;
    stays.last = 0;
    return (Draft(places, stays: stays, time: j.departure), links);
  }

  static Journey _part(List<Leg> legs, int start) {
    final at = legs.indexWhere((l) => l is Ride);
    int length(Iterable<Leg> walks) => walks.fold(0, (sum, l) => sum + (l is Walk ? l.seconds : 0));
    if (at < 0) return Journey(legs, start, start + length(legs));
    final rides = legs.whereType<Ride>();
    final last = legs.lastIndexWhere((l) => l is Ride);
    return Journey(
      legs,
      rides.first.from.departure - length(legs.take(at)),
      rides.last.to.arrival + length(legs.skip(last + 1)),
    );
  }

  final List<PlaceRef> places;

  /// Seconds at each place. A longer stay may come out, a shorter one not.
  final List<int> stays;

  /// The ways that were chosen by hand, by link.
  final List<Journey?> pins;

  /// Null is now.
  final int? time;
  final bool arrive;

  Draft at(int? time, {required bool arrive}) => Draft(places, stays: stays, pins: pins, time: time, arrive: arrive);

  Draft pin(int link, Journey? way) =>
      Draft(places, stays: stays, pins: [...pins]..[link] = way, time: time, arrive: arrive);

  Draft stay(int place, int seconds) =>
      Draft(places, stays: [...stays]..[place] = seconds, pins: pins, time: time, arrive: arrive);

  /// Another place at [i]. What was chosen for the ways beside it is gone.
  Draft replace(int i, PlaceRef p) => _with([...places]..[i] = p, stays);

  /// One more place, which then has the number [i].
  Draft insert(int i, PlaceRef p) => _with([...places]..insert(i, p), [...stays]..insert(i, 0));

  Draft remove(int i) => _with([...places]..removeAt(i), [...stays]..removeAt(i));

  /// Changes the order of place [i] and the one after it. Each takes its pause along.
  Draft swap(int i) => _with(
    [...places]
      ..[i] = places[i + 1]
      ..[i + 1] = places[i],
    [...stays]
      ..[i] = stays[i + 1]
      ..[i + 1] = stays[i],
  );

  Draft _with(List<PlaceRef> places, List<int> stays) {
    // A way stays chosen when it still leads from the same place to the same next one.
    Journey? kept(PlaceRef a, PlaceRef b) {
      for (var i = 0; i < pins.length; i++) {
        if (this.places[i] == a && this.places[i + 1] == b) return pins[i];
      }
      return null;
    }

    return Draft(
      places,
      stays: [...stays]
        ..first = 0
        ..last = 0,
      pins: [for (var i = 0; i + 1 < places.length; i++) kept(places[i], places[i + 1])],
      time: time,
      arrive: arrive,
    );
  }

  /// Without the rides: those belong to one day.
  SavedChain saved(PlaceRef? here) => SavedChain(
    [if (places.first != here) places.first, ...places.skip(1)],
    [...stays],
    fromHere: places.first == here,
  );
}

/// A chain that the traveller keeps for another day.
class SavedChain {
  const SavedChain(this.places, this.stays, {this.fromHere = false});

  factory SavedChain.fromJson(Map<String, dynamic> j) => SavedChain(
    [for (final p in j['places'] as List<dynamic>) PlaceRef.fromJson(p as Map<String, dynamic>)],
    (j['stays'] as List<dynamic>).cast<int>(),
    fromHere: j['fromHere'] as bool? ?? false,
  );

  /// Without the first one when the chain starts where the traveller is, see [fromHere].
  final List<PlaceRef> places;

  /// With the start and the goal.
  final List<int> stays;
  final bool fromHere;

  Map<String, Object> toJson() => {
    'places': [for (final p in places) p.toJson()],
    'stays': stays,
    if (fromHere) 'fromHere': true,
  };

  Draft from(PlaceRef? here) => Draft([if (fromHere) here!, ...places], stays: stays);

  @override
  bool operator ==(Object other) =>
      other is SavedChain &&
      other.fromHere == fromHere &&
      other.places.length == places.length &&
      [for (final (i, p) in places.indexed) p == other.places[i]].every((x) => x) &&
      [for (final (i, s) in stays.indexed) s == other.stays[i]].every((x) => x);

  @override
  int get hashCode => Object.hashAll([fromHere, ...places, ...stays]);
}
