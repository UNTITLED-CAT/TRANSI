import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:transit_core/transit_core.dart';

/// Prints the stops of a pack and in which order lines serve them, for server/build_shapes.py.
void main(List<String> args) {
  final table = Timetable.read(Uint8List.fromList(gzip.decode(File(args.single).readAsBytesSync())));
  stdout.write(
    jsonEncode({
      'stops': [
        for (var s = 0; s < table.stopCount; s++) [table.lat[s], table.lon[s]],
      ],
      'patterns': [
        for (final (i, p) in table.patterns.indexed)
          [p.line.mode.name, table.firstTrip[i + 1] - table.firstTrip[i], p.stops],
      ],
      'lines': [
        for (final p in table.patterns) [p.line.name.replaceAll(' ', ''), p.line.operator],
      ],
    }),
  );
}
