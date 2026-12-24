import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/clock.dart';
import '../logic/words.dart';
import 'parts.dart';

/// Departure or arrival, day and hour.
class TimeSheet extends StatefulWidget {
  const TimeSheet(this.time, this.arrive, {super.key});

  final int time;
  final bool arrive;

  @override
  State<TimeSheet> createState() => _TimeSheetState();
}

class _TimeSheetState extends State<TimeSheet> {
  late int _time = widget.time;
  late bool _arrive = widget.arrive;

  DateTime get _wall => DateTime.fromMillisecondsSinceEpoch((_time + localOffset(_time)) * 1000, isUtc: true);

  Future<void> _day() async {
    final (first, last) = ModelScope.of(context).table.validity;
    DateTime day(int t) => DateTime.fromMillisecondsSinceEpoch((t + localOffset(t)) * 1000, isUtc: true);
    final w = _wall;
    final d = await showDatePicker(context: context, initialDate: w, firstDate: day(first), lastDate: day(last - 3600));
    if (d != null) setState(() => _time = localTime(d.year, d.month, d.day, w.hour, w.minute));
  }

  Future<void> _hour() async {
    final w = _wall;
    final h = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: w.hour, minute: w.minute),
    );
    if (h != null) setState(() => _time = localTime(w.year, w.month, w.day, h.hour, h.minute));
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Segments(
            options: const {false: 'Отправление', true: 'Прибытие'},
            value: _arrive,
            onChanged: (v) => setState(() => _arrive = v),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(onPressed: _day, child: Text(dayText(_time, now()))),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton(onPressed: _hour, child: Text(clock(_time))),
              ),
            ],
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.pop(context, (_time, _arrive)),
            child: const Text('Показать варианты'),
          ),
          TextButton(onPressed: () => Navigator.pop(context, (null, false)), child: const Text('Ехать сейчас')),
        ],
      ),
    ),
  );
}
