import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/plans.dart';
import '../../logic/words.dart';
import '../naming.dart';
import '../parts.dart';
import '../picker_page.dart';
import '../plan_sheet.dart';
import '../settings_page.dart';
import '../shell.dart';
import '../theme.dart';
import '../update_sheet.dart';
import 'ways_panel.dart' show chainText, openChain;

/// The trips that are made often, with the time to set out, and the stations with a star.
class HomePanel extends StatelessWidget {
  const HomePanel({super.key});

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: Shell.of(context).nextRides,
    builder: (context, next, _) => _list(context, next),
  );

  Widget _list(BuildContext context, Map<SavedTrip, List<Journey>> next) {
    final m = ModelScope.of(context), shell = Shell.of(context), title = Theme.of(context).textTheme.titleMedium;
    // The nearest start first: that is most likely the trip that is wanted now.
    final trips = m.tripsFromHere;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: Text('Мои поездки', style: Theme.of(context).textTheme.headlineSmall)),
            IconButton(
              tooltip: 'Настройки',
              icon: const Icon(Icons.settings_outlined, color: Hue.accent),
              onPressed: () => open<void>(context, const SettingsPage()),
            ),
          ],
        ),
        const SizedBox(height: 10),
        const UpdateLine(),
        if (m.status != null) const FollowedCard(),
        Row(
          children: [
            Expanded(child: Text('Маршруты', style: title)),
            TextButton.icon(
              onPressed: () => _addTrip(context),
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Добавить'),
            ),
          ],
        ),
        if (trips.isEmpty)
          Text(
            'Добавьте маршрут или нажмите на звезду у найденного, он появится здесь.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (final t in trips) ...[_TripRow(t, next[t]), const Divider(height: 1)],
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(child: Text('Запланированные', style: title)),
            TextButton.icon(
              onPressed: () => _addPlan(context),
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Добавить'),
            ),
          ],
        ),
        if (m.store.plans.isEmpty && m.store.later.isEmpty)
          Text(
            'Поездки по дням недели. За час до выезда приложение проверит путь и сообщит, если что-то не так.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (final d in m.ahead)
          d.plan == null
              ? _LaterRow(d.later!)
              : _PlanRow(m.store.plans.where((p) => p.id == d.plan!.id).firstOrNull ?? d.plan!, d),
        // Those that rest, and new ones that are still looked for.
        for (final p in m.store.plans)
          if (!m.ahead.any((d) => d.plan?.id == p.id)) _PlanRow(p, null),
        if (m.store.chains.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('Поездки по частям', style: title),
          for (final c in m.store.chains)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(shortName(c.places.last.name), style: const TextStyle(fontWeight: FontWeight.w500)),
              subtitle: Text(chainText(c), style: Theme.of(context).textTheme.bodySmall),
              trailing: const Icon(Icons.chevron_right, color: Hue.soft),
              onTap: () => openChain(context, c),
            ),
        ],
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(child: Text('Места', style: title)),
            TextButton.icon(
              onPressed: () => _add(context),
              icon: const Icon(Icons.add, size: 19),
              label: const Text('Добавить'),
            ),
          ],
        ),
        if (m.store.stations.isEmpty)
          Text(
            'Остановка или место, где вы сейчас, под вашим названием.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        for (final p in m.store.stations)
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(m.titleOf(p), style: const TextStyle(fontWeight: FontWeight.w500)),
            subtitle: switch ([
              if (p.label != null) shortName(p.name),
              if (m.walkTo(p) case final w?) w < 60 ? 'рядом с вами' : 'идти ${minutes(w + 59)}',
            ]) {
              [] => null,
              final about => Text(about.join(', '), style: Theme.of(context).textTheme.bodySmall),
            },
            trailing: PopupMenuButton<VoidCallback>(
              tooltip: 'Изменить: ${m.titleOf(p)}',
              icon: const Icon(Icons.more_vert, color: Hue.soft),
              onSelected: (does) => does(),
              itemBuilder: (_) => [
                PopupMenuItem(value: () => nameIt(context, p), child: const Text('Подписать')),
                PopupMenuItem(value: () => m.toggleStar(p), child: const Text('Убрать')),
              ],
            ),
            onTap: () => p.isPoint ? shell.plan(null, p) : shell.push(StationView(p)),
          ),
      ],
    );
  }
}

Future<void> _add(BuildContext context) async {
  final m = ModelScope.read(context);
  final p = await open<PlaceRef>(context, const PickerPage(hint: 'Остановка или ваше место'));
  if (p == null || !context.mounted) return;
  if (p != m.here) {
    if (!m.isStarred(p)) m.toggleStar(p);
    return nameIt(context, p);
  }
  // A point is nothing without a name.
  final name = await askName(context, 'Как назвать это место?', '');
  if (name != null && name.isNotEmpty) m.toggleStar(PlaceRef.point(name, p.lat, p.lon));
}

Future<void> _addTrip(BuildContext context) async {
  final from = await open<PlaceRef>(context, const PickerPage(hint: 'Откуда', here: false));
  if (from == null || !context.mounted) return;
  final to = await open<PlaceRef>(context, const PickerPage(hint: 'Куда', here: false));
  if (to == null || !context.mounted) return;
  final m = ModelScope.read(context), trip = SavedTrip(from, to);
  if (m.named(from) == m.named(to)) return Shell.of(context).say('Это одно и то же место');
  if (m.isSaved(trip)) return Shell.of(context).say('Этот маршрут уже есть');
  m.toggleSaved(trip);
}

Future<void> _addPlan(BuildContext context) async {
  final from = await open<PlaceRef>(context, const PickerPage(hint: 'Откуда'));
  if (from == null || !context.mounted) return;
  final to = await open<PlaceRef>(context, const PickerPage(hint: 'Куда'));
  if (to == null || !context.mounted) return;
  // "My place" is somewhere else tomorrow.
  PlaceRef fixed(PlaceRef p) => p == ModelScope.read(context).here ? PlaceRef.point('Место на карте', p.lat, p.lon) : p;
  await PlanSheet.open(context, Plan(now(), fixed(from), fixed(to), 8 * 60, const {1, 2, 3, 4, 5}, arrive: true));
}

/// A trip of every week, with its next day.
class _PlanRow extends StatelessWidget {
  const _PlanRow(this.plan, this.due);

  final Plan plan;
  final Due? due;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), small = Theme.of(context).textTheme.bodySmall!, d = due, way = d?.way;
    final works = way != null && d!.book == null && m.newsOn(way.rides).isNotEmpty;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        m.titleOf(plan.to),
        style: TextStyle(fontWeight: FontWeight.w500, color: plan.isOn ? null : Hue.soft),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('от ${m.titleOf(plan.from)}', style: small),
          Text(planText(plan), style: small),
          if (!plan.isOn)
            Text('на паузе', style: small)
          else if (d != null)
            Text(dueText(m, d), style: small.copyWith(color: way == null ? Hue.late : Hue.accent)),
          if (works) Text('на пути ремонт', style: small.copyWith(color: Hue.warnText)),
        ],
      ),
      trailing: PopupMenuButton<VoidCallback>(
        tooltip: 'Изменить поездку: ${m.titleOf(plan.to)}',
        icon: const Icon(Icons.more_vert, color: Hue.soft),
        onSelected: (does) => does(),
        itemBuilder: (_) => [
          PopupMenuItem(value: () => PlanSheet.open(context, plan), child: const Text('Дни и время')),
          if (d != null)
            PopupMenuItem(
              value: () => m.setPlan(plan.copyWith(done: d.day)),
              child: Text('Пропустить: ${dayText(d.start, now())}'),
            ),
          PopupMenuItem(
            value: () => m.setPlan(plan.copyWith(isOn: !plan.isOn)),
            child: Text(plan.isOn ? 'Поставить на паузу' : 'Включить'),
          ),
          PopupMenuItem(value: () => m.removePlan(plan), child: const Text('Удалить')),
        ],
      ),
      onTap: () => way == null
          ? PlanSheet.open(context, plan)
          : Shell.of(context).push(JourneyView(way, plan.from, plan.to, book: d!.book)),
    );
  }
}

/// A journey that is followed when its time comes.
class _LaterRow extends StatelessWidget {
  const _LaterRow(this.journey);

  final Followed journey;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), j = journey.journey, small = Theme.of(context).textTheme.bodySmall!;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(m.titleOf(journey.to), style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(
        'от ${m.titleOf(journey.from)}, один раз\n${dayText(j.departure, now())} ${clock(j.departure)}, '
        '${ridesText(j)}',
        style: small,
      ),
      trailing: IconButton(
        tooltip: 'Убрать из запланированных',
        icon: const Icon(Icons.close, color: Hue.soft),
        onPressed: () => m.dropLater(journey),
      ),
    );
  }
}

/// Said of a trip that the timetable on the phone does not have.
const farTrip = 'поиск через интернет';

/// Whether only the internet can tell when this trip starts: the phone found nothing, and it has
/// not everything that leaves there.
bool _isFar(BuildContext context, SavedTrip trip, List<Journey> ways) {
  final m = ModelScope.of(context);
  return ways.isEmpty && !m.isInside(trip.from, trip.to) || !m.covers(trip.from, trip.to);
}

/// How the next departures of a trip are told: from the door when it is known how far the
/// stop is, otherwise from the stop.
({int? go, int walk, List<Journey> ways}) _timing(BuildContext context, SavedTrip t, List<Journey>? next) {
  final walk = ModelScope.of(context).walkTo(t.from) ?? 0;
  final ways = [
    for (final j in next ?? const <Journey>[])
      if (j.rides.isNotEmpty && j.departure - walk >= now() - 30) j,
  ];
  return (go: ways.isEmpty ? null : ways.first.departure - walk, walk: walk, ways: ways);
}

/// The nearest trip in one line, over the menu.
class TripBar extends StatelessWidget {
  const TripBar({required this.onTap, required this.onClose, super.key});

  final ValueChanged<SavedTrip> onTap;
  final VoidCallback onClose;

  static const height = 52.0;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: Shell.of(context).nextRides,
    builder: (context, next, _) {
      final m = ModelScope.of(context), trip = m.tripsFromHere.first;
      final (:go, :walk, :ways) = _timing(context, trip, next[trip]);
      final near = go != null && go - now() < 60;
      return Material(
        color: const Color(0xFFF0F8F9),
        shape: const Border(top: BorderSide(color: Color(0xFFB9D9DF))),
        child: InkWell(
          onTap: () => onTap(trip),
          child: Padding(
            padding: const EdgeInsets.only(left: 16),
            child: Row(
              children: [
                if (ways.isNotEmpty) ...[RideChip(ways.first.rides.first, size: 13), const SizedBox(width: 10)],
                Expanded(
                  child: Text(
                    m.titleOf(trip.to),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.w500),
                  ),
                ),
                const SizedBox(width: 10),
                if (go != null)
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(text: near ? (walk >= 60 ? 'выходите ' : '') : (walk >= 60 ? 'выйти ' : '')),
                        TextSpan(
                          text: near
                              ? 'сейчас'
                              : (go - now() < 3600 ? 'через ${minutes(go - now())}' : 'в ${clock(go)}'),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                    maxLines: 1,
                    style: const TextStyle(color: Hue.accent),
                  )
                else if (next.containsKey(trip))
                  Text(
                    _isFar(context, trip, ways) ? 'через интернет' : 'рейсов нет',
                    style: const TextStyle(color: Hue.soft),
                  ),
                IconButton(
                  tooltip: 'Скрыть поездку',
                  icon: const Icon(Icons.close, size: 20, color: Hue.soft),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// The journey under way. All about it opens with a touch, so that the rest of the section stays at hand.
class FollowedCard extends StatelessWidget {
  const FollowedCard({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.follower!, s = m.status!, step = nextStep(f, s, now());
    final ride = s.broken ? null : s.rides.elementAtOrNull(s.current)?.ride;
    final small = Theme.of(context).textTheme.bodySmall!;
    final (back, edge, ink) = switch (s.risk) {
      Risk.broken => (Hue.badBack, Hue.badText, Hue.badText),
      Risk.tight => (Hue.warnBack, Hue.warnText, Hue.warnText),
      _ => (const Color(0xFFF0F8F9), const Color(0xFFB9D9DF), Hue.accent),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Panel(
        color: back,
        border: edge,
        onTap: Shell.of(context).toFollowed,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(m.titleOf(f.followed.to), style: Theme.of(context).textTheme.titleLarge),
                      Text(
                        s.broken || s.finished ? step.lead : 'слежу, на месте в ${clock(s.arrival)}',
                        style: small.copyWith(fontSize: 14),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                if (step.left.isEmpty)
                  Icon(Icons.chevron_right, color: ink)
                else
                  Text(
                    step.left,
                    style: TextStyle(fontSize: 23, height: 1.15, fontWeight: FontWeight.w700, color: ink),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                // Its name is not said twice.
                if (ride != null && !step.deed.startsWith(ride.line)) ...[
                  RideChip(ride, size: 13),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text(
                    step.deed,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// When the first vehicle leaves, with its delay.
int leavesAt(Journey j) => j.departure + (j.legs.first is Walk ? (j.legs.first as Walk).seconds : 0);

class _TripRow extends StatelessWidget {
  const _TripRow(this.trip, this.next);

  final SavedTrip trip;
  final List<Journey>? next;

  @override
  Widget build(BuildContext context) {
    final (:go, walk: _, :ways) = _timing(context, trip, next);
    final m = ModelScope.of(context), small = Theme.of(context).textTheme.bodySmall;
    final known = m.covers(trip.from, trip.to);
    final far = !known || next != null && _isFar(context, trip, ways);
    return InkWell(
      onTap: () => Shell.of(context).push(WaysView(trip.from, trip.to)),
      child: Container(
        constraints: const BoxConstraints(minHeight: 60),
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          children: [
            SizedBox(
              width: 58,
              child: ways.isEmpty
                  ? null
                  : Align(
                      alignment: Alignment.centerLeft,
                      child: FittedBox(child: RideChip(ways.first.rides.first)),
                    ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.titleOf(trip.to), style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                  Text(
                    'от ${m.titleOf(trip.from)}'
                    '${far ? ', $farTrip' : ''}',
                    style: small,
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (go != null)
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    go - now() < 60 ? 'сейчас' : (go - now() < 3600 ? minutes(go - now()) : clock(go)),
                    style: const TextStyle(fontSize: 16.5, fontWeight: FontWeight.w700),
                  ),
                  Text([for (final j in ways.take(2)) clock(leavesAt(j))].join(', '), style: small),
                ],
              )
            else if (next != null && !far)
              Text('нет рейсов', style: small),
          ],
        ),
      ),
    );
  }
}
