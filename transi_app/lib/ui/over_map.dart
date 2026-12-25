import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/clock.dart';
import '../logic/data.dart';
import '../logic/settings.dart';
import '../logic/words.dart';
import 'data_page.dart';
import 'live_sheet.dart';
import 'parts.dart';
import 'settings_page.dart';
import 'theme.dart';

/// What floats over the map and stands above the menu.

String _short(int seconds) {
  final (n, unit) = seconds < 60 ? (seconds, 'с') : (seconds ~/ 60, 'м');
  return '$n$unit';
}

/// How old the delays on the map are, as "26с" or "2м". Without any there is only the sign. A touch
/// opens what is fetched and when.
class AgePill extends StatefulWidget {
  const AgePill({super.key});

  @override
  State<AgePill> createState() => _AgePillState();
}

class _AgePillState extends State<AgePill> {
  /// The seconds go on by themselves, as long as somebody sees them.
  Timer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _timer?.cancel();
    final runs = TickerMode.valuesOf(context).enabled && ModelScope.of(context).region.isFresh(now());
    _timer = runs ? Timer.periodic(const Duration(seconds: 1), (_) => setState(() {})) : null;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), fresh = m.region.isFresh(now()), age = m.region.age(now());
    final color = fresh ? Hue.good : Hue.soft;
    return Tooltip(
      message: liveLine(m),
      child: Material(
        color: Colors.white,
        elevation: 2,
        shape: const StadiumBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => LiveSheet.open(context),
          child: Container(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            // The pill grows and shrinks with its text, the space around that stays.
            child: AnimatedSize(
              duration: const Duration(milliseconds: 250),
              curve: Curves.easeInOut,
              alignment: Alignment.centerLeft,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(liveSign(m).icon, size: 20, color: color),
                  if (fresh) ...[
                    const SizedBox(width: 6),
                    Text(
                      _short(age),
                      // All digits are equally wide, or the pill would tremble every second.
                      style: TextStyle(
                        fontSize: 14.5,
                        color: color,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Says that the timetable on the phone ends soon, and leads to where a new one comes from.
class EndingPill extends StatelessWidget {
  const EndingPill({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), last = m.table.validity.$2;
    return Material(
      color: Hue.warnBack,
      elevation: 2,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => open<void>(context, const DataPage()),
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.warning_amber_rounded, size: 17, color: Hue.warnText),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  last < now() ? 'Расписание закончилось' : 'Расписание до ${dayText(last - 3600, 0)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13.5, color: Hue.warnText),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Switches the boards beside the stops.
class ExpressPill extends StatelessWidget {
  const ExpressPill({required this.on, required this.onTap, super.key});

  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: on,
    hint: 'Ближайшие рейсы у станций',
    child: Material(
      color: on ? Hue.accent : Colors.white,
      elevation: 4,
      shape: const StadiumBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.fromLTRB(14, 0, 18, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.bolt, size: 22, color: on ? Colors.white : Hue.accent),
              const SizedBox(width: 6),
              Text(
                'Экспресс',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: on ? Colors.white : Hue.accent),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// The journey under way while something else is on the screen.
class JourneyBar extends StatelessWidget {
  const JourneyBar(this.status, {required this.onTap, super.key});

  /// Null when the timetable at hand does not know its trips any more.
  final TrackStatus? status;
  final VoidCallback onTap;

  /// How high it is with the letters of the phone.
  static double heightOf(BuildContext context) => 30 + MediaQuery.textScalerOf(context).scale(39);

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), s = status;
    final step = s == null
        ? (lead: 'Расписание обновилось, найдите поездку заново', deed: 'Этих рейсов больше нет', left: '')
        : nextStep(m.follower!, s, now());
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: StepBox(step, risk: s?.risk ?? Risk.broken, onTap: onTap, small: true),
    );
  }
}

/// What the map shows besides the network.
class LayersSheet extends StatelessWidget {
  const LayersSheet({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), small = Theme.of(context).textTheme.bodySmall;
    Widget layer(MapLayer l, String title, [String? hint]) => SwitchListTile(
      title: Text(title),
      subtitle: hint == null ? null : Text(hint, style: small),
      value: !m.store.hidden.contains(l),
      onChanged: (on) => m.showLayer(l, on: on),
    );
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          SwitchListTile(
            title: const Text('Экспресс'),
            subtitle: Text('Ближайшие рейсы у станций', style: small),
            value: m.store.mapBoards,
            onChanged: m.setMapBoards,
          ),
          if (m.store.mapBoards)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Буквы: в какую сторону света едет рейс', style: small),
                  const SizedBox(height: 6),
                  SegmentedButton<CompassLetters>(
                    showSelectedIcon: false,
                    segments: [
                      for (final l in CompassLetters.values)
                        ButtonSegment(value: l, label: Text(l.all), tooltip: l.title),
                    ],
                    selected: {m.store.express.letters},
                    onSelectionChanged: (s) => m.setExpress(m.store.express.copyWith(letters: s.first)),
                  ),
                ],
              ),
            ),
          layer(MapLayer.vehicles, 'Транспорт', 'Где он сейчас по расчёту, это не GPS'),
          layer(MapLayer.unsure, 'Транспорт без живых данных', 'Его полосы бледнее'),
          layer(MapLayer.buses, 'Автобусы', 'Видны, когда карта приближена'),
          layer(MapLayer.streets, 'Улицы'),
          ListTile(
            title: const Text('Все настройки'),
            subtitle: Text('Вид транспорта, живые данные, уведомления, регионы', style: small),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => open<void>(context, const SettingsPage()),
          ),
        ],
      ),
    );
  }
}
