import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/data.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'picker_page.dart';
import 'theme.dart';

/// The filters that are used most, to switch with one touch, and the way to all of them.
class FilterChips extends StatelessWidget {
  const FilterChips({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.filters;
    Widget chip(String text, bool on, Filters next) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: FilterChip(
        label: Text(text),
        selected: on,
        showCheckmark: true,
        checkmarkColor: Colors.white,
        selectedColor: Hue.accent,
        backgroundColor: Colors.white,
        labelStyle: TextStyle(fontSize: 14, color: on ? Colors.white : Hue.text),
        shape: const StadiumBorder(side: BorderSide(color: Color(0xFFC9D5D7))),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
        onSelected: (_) => m.setFilters(next),
      ),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: const Icon(Icons.tune, size: 18, color: Hue.accent),
              label: Text(f.count == 0 ? 'Фильтры' : 'Фильтры: ${f.count}'),
              backgroundColor: Colors.white,
              shape: const StadiumBorder(side: BorderSide(color: Color(0xFFC9D5D7))),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              onPressed: () => open<void>(context, const FiltersPage()),
            ),
          ),
          chip('Deutschlandticket', f.deutschlandticket, f.copyWith(deutschlandticket: !f.deutschlandticket)),
          chip('Без пересадок', f.maxTransfers == 0, f.copyWith(maxTransfers: f.maxTransfers == 0 ? 4 : 0)),
          chip('Запас +5 мин', f.margin == 5, f.copyWith(margin: f.margin == 5 ? 0 : 5)),
          if (f.via != null) chip('Через ${shortName(f.via!.name)}', true, f.copyWith(via: () => null)),
        ],
      ),
    );
  }
}

class FiltersPage extends StatelessWidget {
  const FiltersPage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.filters, small = Theme.of(context).textTheme.bodySmall;
    Widget group(String title, Widget child, [String? hint]) => Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          child,
          if (hint != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(hint, style: small),
            ),
        ],
      ),
    );
    const modes = [Mode.tram, Mode.suburban, Mode.bus, Mode.regional, Mode.longDistance];
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        backgroundColor: Colors.white,
        title: const Text('Фильтры'),
        actions: [
          if (f.count > 0) TextButton(onPressed: () => m.setFilters(const Filters()), child: const Text('Сбросить')),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        children: [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Deutschlandticket', style: TextStyle(fontWeight: FontWeight.w500)),
            subtitle: Text('Без ICE, IC и других дальних поездов', style: small),
            value: f.deutschlandticket,
            onChanged: (on) => m.setFilters(f.copyWith(deutschlandticket: on)),
          ),
          const SizedBox(height: 14),
          group(
            'На чём ехать',
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final mode in modes)
                  FilterChip(
                    label: Text(modeName(mode)),
                    selected: !f.options.avoid.contains(mode),
                    selectedColor: Hue.tint,
                    checkmarkColor: Hue.accent,
                    backgroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 9),
                    onSelected: mode == Mode.longDistance && f.deutschlandticket
                        ? null
                        : (on) => m.setFilters(
                            f.copyWith(without: on ? ({...f.without}..remove(mode)) : {...f.without, mode}),
                          ),
                  ),
              ],
            ),
          ),
          group(
            'Пересадки',
            Segments(
              options: const {0: 'Без', 1: 'До 1', 2: 'До 2', 4: 'Любые'},
              value: f.maxTransfers,
              onChanged: (n) => m.setFilters(f.copyWith(maxTransfers: n)),
            ),
          ),
          group(
            'Запас на пересадку',
            Segments(
              options: const {0: 'Обычный', 3: '+3 мин', 5: '+5 мин', 10: '+10 мин'},
              value: f.margin,
              onChanged: (n) => m.setFilters(f.copyWith(margin: n)),
            ),
            'Время на дорогу между остановками уже учтено.',
          ),
          group(
            'Идти пешком до остановки',
            Segments(
              options: const {5: 'До 5 мин', 10: 'До 10 мин', 20: 'До 20 мин'},
              value: f.maxWalk,
              onChanged: (n) => m.setFilters(f.copyWith(maxWalk: n)),
            ),
          ),
          group(
            'Через остановку',
            f.via == null
                ? OutlinedButton.icon(
                    icon: const Icon(Icons.add),
                    label: const Text('Добавить остановку'),
                    onPressed: () async {
                      final p = await open<PlaceRef>(context, const PickerPage(hint: 'Через: остановка', here: false));
                      if (p != null) m.setFilters(m.filters.copyWith(via: () => p));
                    },
                  )
                : InputChip(
                    label: Text(shortName(f.via!.name)),
                    deleteButtonTooltipMessage: 'Убрать',
                    onDeleted: () => m.setFilters(f.copyWith(via: () => null)),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Готово')),
        ),
      ),
    );
  }
}
