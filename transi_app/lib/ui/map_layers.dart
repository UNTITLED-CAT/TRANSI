import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/data.dart';
import '../logic/words.dart';
import 'theme.dart';

LatLng toMap(Point p) => LatLng(p.$1, p.$2);

/// A stop on the map.
class MapStop {
  const MapStop(this.place, {this.strong = false, this.closed = false, this.color = Hue.soft});

  final PlaceRef place;

  /// What the screen is about: larger, and its name goes first.
  final bool strong;

  /// Closed for works: nothing stops there for now.
  final bool closed;
  final Color color;

  LatLng get at => LatLng(place.lat, place.lon);
}

/// A stop with the place on the screen that was found for it.
class PlacedStop {
  const PlacedStop(this.stop, this.dot, this.name);

  final MapStop stop;
  final Rect dot;

  /// Null where there is no room for the name.
  final Rect? name;

  /// Finds room for the [stops], the first ones first, beside what is [taken]. No name goes over
  /// [here], where the traveller is. The [kept] stand in any case: a board belongs to them.
  static List<PlacedStop> all(
    MapCamera camera,
    List<MapStop> stops, {
    required List<Rect> taken,
    required double scale,
    Set<PlaceRef> kept = const {},
    Rect? here,
  }) {
    final size = camera.nonRotatedSize, out = <PlacedStop>[];
    taken = [...taken];
    for (final s in stops) {
      final at = camera.latLngToScreenOffset(s.at), dot = s.strong ? 17.0 : 11.0;
      if (at.dx < -20 || at.dy < -20 || at.dx > size.width + 20 || at.dy > size.height + 20) continue;
      final spot = Rect.fromCenter(center: at, width: dot, height: dot);
      if (!s.strong && !kept.contains(s.place) && taken.any(spot.overlaps)) continue;
      taken.add(spot);
      final wide = StopsLayer._wide(shortName(s.place.name), StopsLayer._style(strong: s.strong, scale: scale));
      final high = 16.0 * scale, r = dot / 2;
      final name = [
        Rect.fromCenter(center: at.translate(0, r + 2 + high / 2), width: wide, height: high),
        Rect.fromCenter(center: at.translate(0, -r - 2 - high / 2), width: wide, height: high),
        Rect.fromLTWH(at.dx + r + 4, at.dy - high / 2, wide, high),
        Rect.fromLTWH(at.dx - r - 4 - wide, at.dy - high / 2, wide, high),
      ].where((box) => ![...taken, ?here].any(box.inflate(1).overlaps)).firstOrNull;
      if (name != null) taken.add(name);
      out.add(PlacedStop(s, spot, name));
    }
    return out;
  }
}

/// Stops with their names. Where there is no room for a name, only the stop stands; where
/// there is none for the stop either, it is left out.
class StopsLayer extends StatelessWidget {
  const StopsLayer(this.stops, {required this.scale, this.onStop, super.key});

  final List<PlacedStop> stops;
  final double scale;
  final ValueChanged<PlaceRef>? onStop;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      // The important ones on top.
      for (final p in stops.reversed) ...[
        Positioned.fromRect(
          rect: Rect.fromCenter(center: p.dot.center, width: 40, height: 40),
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: onStop == null ? null : () => onStop!(p.stop.place),
            child: Center(
              child: Container(
                width: p.dot.width,
                height: p.dot.height,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  border: Border.all(color: p.stop.color, width: p.stop.strong ? 4 : 2.2),
                ),
                child: p.stop.closed ? Icon(Icons.close, size: 7, color: p.stop.color) : null,
              ),
            ),
          ),
        ),
        if (p.name case final box?)
          Positioned.fromRect(
            rect: box,
            child: GestureDetector(
              onTap: onStop == null ? null : () => onStop!(p.stop.place),
              child: Text(
                shortName(p.stop.place.name),
                maxLines: 1,
                softWrap: false,
                overflow: TextOverflow.visible,
                textScaler: TextScaler.noScaling,
                style: _style(strong: p.stop.strong, scale: scale).copyWith(color: p.stop.closed ? Hue.closed : null),
              ),
            ),
          ),
      ],
    ],
  );

  static TextStyle _style({required bool strong, required double scale}) => TextStyle(
    fontFamily: 'Roboto',
    fontSize: (strong ? 13 : 12) * scale,
    height: 1.2,
    fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
    color: strong ? Hue.text : const Color(0xFF33474D),
    shadows: const [
      Shadow(color: Colors.white, blurRadius: 3),
      Shadow(color: Colors.white, blurRadius: 3),
      Shadow(color: Colors.white, blurRadius: 3),
    ],
  );

  static final _widths = <(String, double), double>{};

  static double _wide(String name, TextStyle style) => _widths[(name, style.fontSize!)] ??= () {
    final p = TextPainter(
      text: TextSpan(text: name, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    final w = p.width + 1;
    p.dispose();
    return w;
  }();
}
