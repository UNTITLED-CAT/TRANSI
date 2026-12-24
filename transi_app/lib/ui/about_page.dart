import 'package:material_ui/material_ui.dart';

import '../logic/words.dart';
import 'data_page.dart';
import 'live_sheet.dart';
import 'parts.dart';

/// Data use, what the timetable covers, and whose data it is.
class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), small = Theme.of(context).textTheme.bodySmall;
    final (first, last) = m.table.validity;
    return Scaffold(
      appBar: AppBar(title: const Text('О приложении и данных')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          const LiveChoice(),
          const Divider(height: 28),
          Text('Расписание на телефоне', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          Text('${m.info.name} с окрестностями, с ${dayText(first, 0)} по ${dayText(last - 3600, 0)}.'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Регионы и расписание'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => open<void>(context, const DataPage()),
          ),
          const Divider(height: 28),
          Text('Чьи это данные', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 4),
          const Text(
            'Расписание: DELFI e.V. через gtfs.de, CC BY 4.0.\n'
            'Опоздания: gtfs.de и Transitous.\n'
            'Платформы и номера поездов: Transitous.\n'
            'Карта и линии пути: © OpenStreetMap contributors, Overture Maps Foundation, ODbL.',
          ),
          const SizedBox(height: 10),
          Text('Место транспорта на карте рассчитано по расписанию и опозданию, это не GPS.', style: small),
          const SizedBox(height: 10),
          TextButton(
            onPressed: () => showLicensePage(context: context, applicationName: 'Transi'),
            child: const Text('Лицензии'),
          ),
        ],
      ),
    );
  }
}
