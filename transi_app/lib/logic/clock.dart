import 'package:transit_core/transit_core.dart' show localOffset;

/// The present moment in seconds since 1970. Tests put their own clock here.
int Function() now = () => DateTime.now().millisecondsSinceEpoch ~/ 1000;

/// The same with its fractions, for what moves on the screen.
double Function() exactNow = () => DateTime.now().millisecondsSinceEpoch / 1000;

/// The day here, in days since 1970.
int dayOf(int time) => (time + localOffset(time)) ~/ 86400;
