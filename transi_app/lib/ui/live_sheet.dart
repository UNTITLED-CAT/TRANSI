import 'package:material_ui/material_ui.dart';

import '../logic/app_model.dart';
import '../logic/clock.dart';
import '../logic/settings.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'settings_page.dart';

/// How old the delays of the city are, or why there are none.
String liveLine(AppModel m) {
  final age = m.region.age(now());
  if (m.region.isFresh(now())) return 'Живые данные, ${age < 60 ? '$age с' : minutes(age)} назад';
  if (m.fetchingRegion) return 'Загружаю опоздания';
  return switch (m.liveMode) {
    LiveMode.full => 'По расписанию',
    LiveMode.saving => 'Экономия трафика',
    LiveMode.timetable => 'Только расписание',
  };
}

/// How much is live, in one word with its sign, and what that means.
({String word, IconData icon, String about}) liveSign(AppModel m) {
  if (m.region.isFresh(now())) return (word: 'LIVE', icon: Icons.sensors, about: 'Опоздания учтены. ${liveLine(m)}');
  if (m.liveMode == LiveMode.timetable || !m.connected) {
    final why = m.connected ? 'Выбран режим «Только расписание»' : 'Нет интернета';
    return (word: 'OFFLINE', icon: Icons.sensors_off, about: '$why, время без опозданий');
  }
  final why = m.liveMode == LiveMode.saving
      ? 'Экономия трафика'
      : (m.fetchingRegion ? 'Опоздания города загружаются' : 'Опоздания города не загрузились');
  return (
    word: 'HALF',
    icon: Icons.schedule,
    about: '$why. Здесь время по расписанию, опоздания видны в открытой станции или поездке',
  );
}

/// What is fetched from the internet, over Wi-Fi and over mobile data.
class LiveChoice extends StatelessWidget {
  const LiveChoice({this.titled = true, super.key});

  final bool titled;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), live = m.store.live, text = Theme.of(context).textTheme;
    Widget choice(String title, LiveMode mode, ValueChanged<LiveMode> set) => Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          SegmentedButton<LiveMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: LiveMode.full, label: _Name('Весь город')),
              ButtonSegment(value: LiveMode.saving, label: _Name('Экономно')),
              ButtonSegment(value: LiveMode.timetable, label: _Name('Расписание')),
            ],
            selected: {mode},
            onSelectionChanged: (s) => set(s.first),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (titled) Text('Живые данные', style: text.titleMedium),
        choice('По Wi-Fi', live.onWifi, (v) => m.setLive(live.copyWith(onWifi: v))),
        choice('Через мобильный интернет', live.onMobile, (v) => m.setLive(live.copyWith(onMobile: v))),
        const SizedBox(height: 14),
        Text(
          'Весь город: опоздания всех рейсов, по Wi-Fi раз в ${_often(live.everyOnWifi)}, через мобильный интернет раз в '
          '${_often(live.everyOnMobile)}. Каждый раз до 4,3 МБ.\n'
          'Экономно: только открытая станция, ближайшие станции на карте, открытый рейс или поездка и поездка, за '
          'которой вы следите. 3-7 КБ за раз. Сами машины на карте без опозданий.\n'
          'Расписание: из интернета ничего не загружается.',
          style: text.bodySmall,
        ),
        const SizedBox(height: 8),
        Text(usageLine(m), style: text.bodySmall),
      ],
    );
  }
}

String _often(int seconds) => seconds < 60 ? '$seconds с' : minutes(seconds);

class _Name extends StatelessWidget {
  const _Name(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => FittedBox(fit: BoxFit.scaleDown, child: Text(text, maxLines: 1));
}

class LiveSheet extends StatelessWidget {
  const LiveSheet({super.key});

  static Future<void> open(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const LiveSheet(),
  );

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const LiveChoice(),
            if (m.liveMode != LiveMode.timetable) ...[
              const SizedBox(height: 14),
              OutlinedButton(
                onPressed: m.fetchingRegion ? null : () => m.refreshRegion(asked: true),
                child: Text(m.fetchingRegion ? 'Загружаю опоздания' : 'Обновить весь город сейчас, до 4,3 МБ'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
