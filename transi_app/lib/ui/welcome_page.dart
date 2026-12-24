import 'package:material_ui/material_ui.dart';

import 'data_page.dart';
import 'parts.dart';
import 'theme.dart';

/// The first screen on a new phone: the two things that the app cannot know by itself.
class WelcomePage extends StatelessWidget {
  const WelcomePage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.filters, text = Theme.of(context).textTheme;
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 36, 20, 20),
          children: [
            const Align(
              alignment: Alignment.centerLeft,
              child: Icon(Icons.tram, size: 44, color: Hue.accent),
            ),
            const SizedBox(height: 14),
            Text('Transi', style: text.headlineSmall!.copyWith(fontSize: 28)),
            const SizedBox(height: 6),
            const Text('Маршруты, табло и транспорт на карте. Расписание лежит на телефоне и работает без интернета.'),
            const SizedBox(height: 26),
            Panel(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('Регион: ${m.info.name}', style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('Другой можно загрузить через интернет', style: text.bodySmall),
                trailing: const Icon(Icons.chevron_right, color: Hue.soft),
                onTap: () => open<void>(context, const DataPage()),
              ),
            ),
            const SizedBox(height: 12),
            Panel(
              padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
              child: SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('У меня Deutschlandticket', style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('Тогда поиск обходится без ICE и IC', style: text.bodySmall),
                value: f.deutschlandticket,
                onChanged: (on) => m.setFilters(f.copyWith(deutschlandticket: on)),
              ),
            ),
            const SizedBox(height: 14),
            Text('Всё это можно изменить потом: «Поездки», значок настроек.', style: text.bodySmall),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(onPressed: m.begin, child: const Text('Открыть карту')),
        ),
      ),
    );
  }
}
