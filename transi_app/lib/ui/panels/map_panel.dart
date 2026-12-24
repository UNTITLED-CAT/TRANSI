import 'package:material_ui/material_ui.dart';

import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/words.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../shell.dart';
import '../theme.dart';
import '../transit_map.dart';

/// Under the map: finding a station, and those with a star. During a journey the map shows
/// its way.
class MapPanel extends StatelessWidget {
  const MapPanel({super.key});

  static const _field = 52.0, _chip = 44.0;

  /// The handle, the field and the first row of the stations.
  static double heightOf(BuildContext context) =>
      26 + _field + 14 + (ModelScope.of(context).store.stations.isEmpty ? 0 : _chip + 10);

  Future<void> _find(BuildContext context) async {
    final shell = Shell.of(context);
    final p = await open<PlaceRef>(context, const PickerPage(hint: 'Название станции', here: false));
    if (p != null) shell.pick(StationView(p));
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), f = m.follower;
    shell.present(
      context,
      map: f?.journey == null
          ? const MapShow()
          : MapShow(journey: f!.journey, book: f.book, live: f.live(m.region, now()), followed: true, around: true),
    );
    final stations = [...m.store.stations];
    if (m.here case final here?) stations.sort((a, b) => here.walkTo(a) - here.walkTo(b));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: const Color(0xFFEDF2F2),
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => _find(context),
            child: Container(
              constraints: const BoxConstraints(minHeight: _field),
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: const Row(
                children: [
                  Icon(Icons.search, color: Hue.accent),
                  SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Найти станцию',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 14),
        if (stations.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18),
            child: Text(
              'Нажмите на звезду у станции, и она будет всегда здесь.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final p in stations)
                Material(
                  color: Colors.white,
                  shape: const StadiumBorder(side: BorderSide(color: Color(0xFFC9D5D7))),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => p.isPoint ? shell.plan(null, p) : shell.pick(StationView(p)),
                    child: Container(
                      constraints: const BoxConstraints(minHeight: _chip),
                      padding: const EdgeInsets.fromLTRB(11, 0, 15, 0),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.star, size: 17, color: Hue.accent),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              m.titleOf(p),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontWeight: FontWeight.w500),
                            ),
                          ),
                          if (m.walkTo(p) case final w?)
                            Text(', ${minutes(w + 59)}', style: const TextStyle(color: Hue.soft)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
