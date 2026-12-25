import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/app_model.dart';
import '../logic/clock.dart';
import '../logic/data.dart';
import '../logic/plans.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

const _days = ['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];

/// "по будням", "пн, ср".
String daysText(Set<int> days) => switch (days.length) {
  7 => 'каждый день',
  5 when !days.contains(6) && !days.contains(7) => 'по будням',
  2 when days.contains(6) && days.contains(7) => 'по выходным',
  _ => [
    for (final d in [...days]..sort()) _days[d - 1].toLowerCase(),
  ].join(', '),
};

String _hour(int minute) => '${'${minute ~/ 60}'.padLeft(2, '0')}:${'${minute % 60}'.padLeft(2, '0')}';

/// "по будням, на месте к 08:00".
String planText(Plan p) => '${daysText(p.days)}, ${p.arrive ? 'на месте к' : 'выезд с'} ${_hour(p.minute)}';

/// A plan like a journey: on the day of the week and at the time when it starts.
Plan planLike(Journey j, PlaceRef from, PlaceRef to) {
  final d = DateTime.fromMillisecondsSinceEpoch((j.departure + localOffset(j.departure)) * 1000, isUtc: true);
  final days = d.weekday > 5 ? {d.weekday} : {1, 2, 3, 4, 5};
  return Plan(now(), from, to, d.hour * 60 + d.minute, days);
}

/// When a trip is made every week, and what is told about it.
class PlanSheet extends StatefulWidget {
  const PlanSheet(this.plan, {super.key});

  final Plan plan;

  /// True when it was saved.
  static Future<bool?> open(BuildContext context, Plan plan) => showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => PlanSheet(plan),
  );

  @override
  State<PlanSheet> createState() => _PlanSheetState();
}

class _PlanSheetState extends State<PlanSheet> {
  late Plan _plan = widget.plan;

  void _set(Plan p) => setState(() => _plan = p);

  Future<void> _time() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: _plan.minute ~/ 60, minute: _plan.minute % 60),
    );
    if (t != null) _set(_plan.copyWith(minute: t.hour * 60 + t.minute));
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), text = Theme.of(context).textTheme, p = _plan;
    final isNew = !m.store.plans.any((x) => x.id == p.id);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(m.titleOf(p.to), style: text.titleLarge),
            Text('от ${m.titleOf(p.from)}', style: text.bodySmall),
            const SizedBox(height: 14),
            Segments(
              options: const {false: 'Выезд', true: 'Прибытие'},
              value: p.arrive,
              onChanged: (v) => _set(p.copyWith(arrive: v)),
            ),
            const SizedBox(height: 10),
            OutlinedButton(
              onPressed: _time,
              child: Text(p.arrive ? 'На месте к ${_hour(p.minute)}' : 'Не раньше ${_hour(p.minute)}'),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final (i, name) in _days.indexed)
                  Expanded(
                    child: _Day(
                      name,
                      isOn: p.days.contains(i + 1),
                      onTap: () => _set(
                        p.copyWith(days: p.days.contains(i + 1) ? ({...p.days}..remove(i + 1)) : {...p.days, i + 1}),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Напоминать о выходе и пересадках'),
              subtitle: Text(
                'Если выключено, уведомление придёт, только когда что-то не так: отмена, срыв пересадки, другой путь '
                'или опоздание к нужному времени',
                style: text.bodySmall,
              ),
              value: p.full,
              onChanged: (v) => _set(p.copyWith(full: v)),
            ),
            const SizedBox(height: 10),
            FilledButton(
              onPressed: p.days.isEmpty
                  ? null
                  : () {
                      // Another time is another trip: today may still count.
                      unawaited(m.setPlan(_plan.copyWith(isOn: true)));
                      Navigator.pop(context, true);
                    },
              child: Text(isNew ? 'Повторять' : 'Сохранить'),
            ),
            const SizedBox(height: 8),
            Text(
              'За час до выезда телефон сам найдёт путь на этот день и будет следить за ним.',
              textAlign: TextAlign.center,
              style: text.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class _Day extends StatelessWidget {
  const _Day(this.name, {required this.isOn, required this.onTap});

  final String name;
  final bool isOn;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    selected: isOn,
    child: InkResponse(
      onTap: onTap,
      child: Container(
        height: 48,
        alignment: Alignment.center,
        child: Container(
          width: 40,
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: isOn ? Hue.accent : Colors.transparent,
            border: isOn ? null : Border.all(color: Hue.line),
          ),
          child: Text(
            name,
            style: TextStyle(color: isOn ? Colors.white : Hue.text, fontWeight: FontWeight.w500, fontSize: 14.5),
          ),
        ),
      ),
    ),
  );
}

/// How the next day of a trip looks: "завтра 07:31, на месте в 07:49".
String dueText(AppModel m, Due d) {
  final way = d.way, day = dayText(d.start, now());
  if (way == null) return d.isSilent ? '$day, путь ещё не известен' : '$day, путь не нашёлся';
  return '$day ${clock(way.departure)}, на месте в ${clock(way.arrival)}';
}
