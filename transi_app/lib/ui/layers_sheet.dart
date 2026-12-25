import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/data.dart';
import 'parts.dart';
import 'settings_page.dart';
import 'theme.dart';
import 'tiles.dart';

/// What the map shows. The boards beside the stops have a button of their own on the map.
class LayersSheet extends StatelessWidget {
  const LayersSheet({super.key});

  @override
  Widget build(BuildContext context) => SheetBody(
    'Слои карты',
    action: IconButton(
      tooltip: 'Настройки',
      icon: const Icon(Icons.settings_outlined, color: Hue.accent),
      onPressed: () => open<void>(context, const SettingsPage()),
    ),
    children: const [LayerTiles()],
  );
}

/// The layers themselves, for the window over the map and for the settings.
class LayerTiles extends StatelessWidget {
  const LayerTiles({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), s = m.store, any = s.showsVehicles;
    Widget layer(MapLayer l, IconData icon, String label) => ToggleTile(
      icon: icon,
      label: label,
      on: !s.hidden.contains(l),
      onChanged: (on) => m.showLayer(l, on: on),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text('Транспорт', style: TextStyle(fontWeight: FontWeight.w500)),
            ),
            TextButton(
              onPressed: () => m.showModes(Mode.values, on: !any),
              child: Text(any ? 'Скрыть весь' : 'Показать весь'),
            ),
          ],
        ),
        ModeTiles(
          isOn: (group) => group.modes.any(s.shows),
          onChanged: (group, on) => m.showModes(group.modes, on: on),
          ticket: s.ticketOnly,
          onTicket: m.showTicketOnly,
        ),
        const SizedBox(height: 8),
        TileRow([
          layer(MapLayer.unsure, Icons.schedule, 'Без живых данных'),
          layer(MapLayer.streets, Icons.map_outlined, 'Улицы'),
        ]),
      ],
    );
  }
}
