import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/data.dart';
import '../../logic/clock.dart';
import '../../logic/words.dart';
import '../parts.dart';
import '../shell.dart';
import '../theme.dart';
import 'journey_panel.dart';
import 'run_panel.dart';

/// A way beyond the region, with its tracks and delays as they were when it was found. It can
/// be looked at, not followed.
class FarPanel extends StatelessWidget {
  const FarPanel(this.journey, this.from, this.to, {super.key});

  final OnlineJourney journey;
  final PlaceRef from, to;

  @override
  Widget build(BuildContext context) {
    final w = journey.way,
        text = Theme.of(context).textTheme,
        small = text.bodySmall!,
        day = dayText(w.departure, now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Назад',
              icon: const Icon(Icons.arrow_back, color: Hue.accent),
              onPressed: Shell.of(context).back,
            ),
            const SizedBox(width: 4),
            Expanded(child: Text('На месте в ${clock(w.arrival)}', style: text.titleLarge)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          [
            if (day != 'сегодня') day,
            'выезд ${clock(w.departure)}',
            'в пути ${minutes(w.arrival - w.departure)}',
            transfersText(w.transfers),
          ].join(', '),
          style: small.copyWith(fontSize: 14.5),
        ),
        const SizedBox(height: 12),
        ..._ribbon(context),
        const SizedBox(height: 14),
        Text(
          'Найдено через Transitous. Следить за такой поездкой приложение пока не умеет: '
          'для этого её город должен быть загружен как регион.',
          textAlign: TextAlign.center,
          style: small,
        ),
      ],
    );
  }

  List<Widget> _ribbon(BuildContext context) {
    final out = <Widget>[], w = journey.way;
    const foot = Colors.transparent;
    var at = 0;
    for (final (i, leg) in w.legs.indexed) {
      final last = i == w.legs.length - 1;
      switch (leg) {
        case Stay() || Walk(seconds: < 60):
        case Walk() when i > 0 && !last:
          break;
        case Walk(:final seconds, to: final goal):
          out.add(
            RibbonRow(
              time: last ? w.arrival : w.departure,
              dot: last ? Hue.text : Hue.soft,
              above: out.isEmpty ? null : foot,
              below: last ? null : foot,
              child: last
                  ? _Stop(shortName(to.name), sub: 'пешком ${minutes(seconds)}', strong: true)
                  : _Stop('Пешком ${minutes(seconds)}', sub: 'до ${shortName(goal)}'),
            ),
          );
        case Ride():
          final r = journey.rides[at], next = at + 1 < journey.rides.length ? journey.rides[at + 1] : null;
          final color = farColor(r.colour, leg.mode), delay = r.departure - leg.from.departure;
          at++;
          out
            ..add(
              RibbonRow(
                time: r.departure,
                planned: leg.from.departure,
                dot: color,
                above: out.isEmpty ? null : foot,
                below: color,
                child: _Stop(shortName(leg.from.name), track: _track(r.from)),
              ),
            )
            ..add(
              RibbonRow(
                above: color,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        LineChip(leg.line, leg.mode, color: color),
                        const SizedBox(width: 9),
                        Expanded(
                          child: LiveMark(
                            delay,
                            live: r.live,
                            cancelled: r.cancelled,
                            more: r.number.isEmpty ? '' : 'поезд ${r.number}',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text('до ${shortName(leg.headsign)}', style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
            )
            ..add(
              RibbonRow(
                time: r.arrival,
                planned: leg.to.arrival,
                dot: color,
                above: color,
                below: last ? null : foot,
                child: _Stop(
                  shortName(leg.to.name),
                  track: _track(r.to),
                  strong: next == null,
                  sub: next == null ? null : 'на пересадку ${minutes(next.departure - r.arrival)}',
                ),
              ),
            );
      }
    }
    return out;
  }

  static (String, String?)? _track(OnlineCall c) => c.track == null ? null : (c.track!, c.plannedTrack);
}

class _Stop extends StatelessWidget {
  const _Stop(this.name, {this.track, this.sub, this.strong = false});

  final String name;
  final (String, String?)? track;
  final String? sub;
  final bool strong;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(name, style: TextStyle(fontSize: 16, height: 1.25, fontWeight: strong ? FontWeight.w700 : FontWeight.w500)),
      if (track case final t?) TrackText(t),
      if (sub case final s?) Text(s, style: Theme.of(context).textTheme.bodySmall),
    ],
  );
}
