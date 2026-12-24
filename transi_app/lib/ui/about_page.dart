import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/system.dart';
import '../logic/updates.dart';
import '../logic/words.dart';
import 'data_page.dart';
import 'parts.dart';
import 'update_sheet.dart';

/// What the timetable covers, and whose data it is.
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
          const _Version(),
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
            'Карта и линии пути: © OpenStreetMap contributors, Overture Maps Foundation, ODbL.\n'
            'Улицы там, где нет своей карты: OpenFreeMap © OpenMapTiles.',
          ),
          const _Link('Источники Transitous', 'https://transitous.org/sources/'),
          const _Link('Карта: OpenStreetMap', 'https://www.openstreetmap.org/copyright'),
          const _Link('Код приложения, GPL-3.0', 'https://github.com/UNTITLED-CAT/TRANSI'),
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

/// Which version this is, and whether there is a newer one.
class _Version extends StatefulWidget {
  const _Version();

  @override
  State<_Version> createState() => _VersionState();
}

class _VersionState extends State<_Version> {
  String? _said;

  Future<void> _check() async {
    setState(() => _said = 'Проверяю');
    final m = ModelScope.read(context), answered = await m.checkUpdate(asked: true);
    if (!mounted) return;
    setState(() => _said = answered ? (m.updates.next == null ? 'Новее пока нет' : null) : 'GitHub не ответил');
    if (m.updates.next != null) await UpdateSheet.open(context);
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('Версия $appVersion'),
    subtitle: _said == null ? null : Text(_said!),
    trailing: TextButton(onPressed: _check, child: const Text('Проверить обновление')),
  );
}

class _Link extends StatelessWidget {
  const _Link(this.name, this.address);

  final String name, address;

  @override
  Widget build(BuildContext context) => ListTile(
    dense: true,
    contentPadding: EdgeInsets.zero,
    title: Text(name, style: const TextStyle(fontSize: 15)),
    subtitle: Text(address.replaceFirst('https://', '')),
    trailing: const Icon(Icons.open_in_new, size: 19),
    onTap: () => unawaited(const System().open(address)),
  );
}
