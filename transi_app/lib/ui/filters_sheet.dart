import 'package:material_ui/material_ui.dart';

import '../logic/data.dart';
import 'parts.dart';
import 'theme.dart';
import 'tiles.dart';

/// The way to the filters, in one sign. It says how many of them are on.
class FilterButton extends StatelessWidget {
  const FilterButton({super.key});

  @override
  Widget build(BuildContext context) {
    final n = ModelScope.of(context).filters.count;
    return IconButton(
      tooltip: n == 0 ? 'Фильтры' : 'Фильтры: $n',
      style: IconButton.styleFrom(backgroundColor: n == 0 ? null : Hue.tint),
      icon: Badge(
        label: Text('$n'),
        isLabelVisible: n > 0,
        backgroundColor: Hue.accent,
        child: const Icon(Icons.tune, color: Hue.accent),
      ),
      onPressed: () => openSheet(context, const FiltersSheet()),
    );
  }
}

/// All filters of the search at once. Each works as soon as it is touched.
class FiltersSheet extends StatelessWidget {
  const FiltersSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.filters;
    return SheetBody(
      'Фильтры',
      action: f.count == 0
          ? null
          : TextButton(onPressed: () => m.setFilters(f.cleared()), child: const Text('Сбросить')),
      children: [
        TileRow([
          ToggleTile(
            icon: Icons.confirmation_number_outlined,
            label: 'Deutschlandticket',
            on: f.deutschlandticket,
            onChanged: (on) => m.setFilters(f.copyWith(deutschlandticket: on)),
          ),
        ]),
        ModeTiles(
          isOn: (mode) => !f.options.avoid.contains(mode),
          onChanged: (mode, on) {
            final next = f.withMode(mode, on: on);
            // Without any transport there would be nothing to find.
            if (!next.options.avoid.containsAll(mainModes)) m.setFilters(next);
          },
        ),
        const SizedBox(height: 4),
        _Choice(
          'Пересадки',
          const {0: 'Без', 1: '1', 2: '2', 4: 'Все'},
          f.maxTransfers,
          (n) => m.setFilters(f.copyWith(maxTransfers: n)),
        ),
        _Choice(
          'Запас, мин',
          const {0: '0', 3: '+3', 5: '+5', 10: '+10'},
          f.margin,
          (n) => m.setFilters(f.copyWith(margin: n)),
        ),
        _Choice(
          'Пешком, мин',
          const {5: '5', 10: '10', 20: '20'},
          f.maxWalk,
          (n) => m.setFilters(f.copyWith(maxWalk: n)),
        ),
      ],
    );
  }
}

/// One line: what it is about, and its values.
class _Choice extends StatelessWidget {
  const _Choice(this.title, this.options, this.value, this.onChanged);

  final String title;
  final Map<int, String> options;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final name = Text(title, style: const TextStyle(fontWeight: FontWeight.w500));
    final values = Segments(options: options, value: value, onChanged: onChanged);
    // With large type the values need the whole width.
    final large = MediaQuery.textScalerOf(context).scale(1) > 1.4;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: title,
        child: large
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [name, const SizedBox(height: 4), values],
              )
            : Row(
                children: [
                  SizedBox(width: 104 * MediaQuery.textScalerOf(context).scale(1), child: name),
                  Expanded(child: values),
                ],
              ),
      ),
    );
  }
}
