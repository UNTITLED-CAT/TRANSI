import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../../logic/clock.dart';
import '../../logic/data.dart';
import '../../logic/follower.dart';
import '../../logic/words.dart';
import '../news_box.dart';
import '../parts.dart';
import '../plan_sheet.dart';
import '../shell.dart';
import '../theme.dart';
import '../way_card.dart';
import '../transit_map.dart';
import 'run_panel.dart';

/// One journey as a ribbon, to look at or under way. The same panel says what to do when a
/// change fails.
class JourneyPanel extends StatefulWidget {
  const JourneyPanel(
    Journey this.journey,
    PlaceRef this.from,
    PlaceRef this.to, {
    this.book,
    this.fromChain = false,
    super.key,
  });

  /// The journey under way, whatever its plan is at the moment.
  const JourneyPanel.followed({super.key}) : journey = null, from = null, to = null, book = null, fromChain = false;

  final Journey? journey;
  final PlaceRef? from, to;

  /// Has the trips when the timetable of the phone does not.
  final TripBook? book;
  final bool fromChain;

  @override
  State<JourneyPanel> createState() => _JourneyPanelState();
}

class _JourneyPanelState extends State<JourneyPanel> {
  /// Fetches the platforms and delays while the journey is only looked at.
  Follower? _look;
  Timer? _timer;
  bool _starting = false;

  /// What the panel said last: when that changes, it is shown from its beginning.
  (String, bool)? _said;

  @override
  void initState() {
    super.initState();
    if (widget.journey != null) WidgetsBinding.instance.addPostFrameCallback((_) => _refresh());
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (!mounted || !Shell.of(context).isTop(context)) return;
      setState(() {});
      if (now() - (_look?.fetched ?? now()) >= 60) unawaited(_refresh());
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final f =
        _look ?? await ModelScope.read(context).look(widget.journey!, widget.from!, widget.to!, book: widget.book);
    if (_look != null) await f.refresh(now(), ahead: false);
    if (mounted) setState(() => _look = f);
  }

  static String _key(Journey j) => j.rides.map((r) => '${r.tripId}:${r.to.arrival}').join(',');

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), shell = Shell.of(context), own = m.follower?.journey;
    final looked = widget.journey, following = looked == null;
    if (following && own == null) return const SizedBox.shrink();
    final f = following ? m.follower! : _look ?? m.looked(looked, widget.from!, widget.to!, book: widget.book);
    final t = now(), s = f.check(t, region: m.region)!, gone = s.journey.arrival < t;
    final said = (_key(s.journey), s.broken);
    if (following && _said != null && _said != said) shell.toTop(context);
    _said = said;
    shell.present(
      context,
      map: MapShow(journey: f.journey, book: f.book, live: f.live(m.region, t), followed: following),
      footer: following
          ? null
          : own != null && _key(own) == _key(looked)
          ? FilledButton(onPressed: shell.toFollowed, child: const Text('Вы следите за ней. Открыть'))
          : m.fitsLater(s.journey) && m.store.later.any((x) => _key(x.journey) == _key(looked))
          ? const FilledButton(onPressed: null, child: Text('Уже запланирована'))
          : FilledButton.icon(
              onPressed: _starting || gone
                  ? null
                  : () async {
                      setState(() => _starting = true);
                      if (m.fitsLater(s.journey)) {
                        await m.followLater(s.journey, widget.from!, widget.to!, book: f.book);
                        shell.say('Запланировано. Слежение начнётся за час до выезда');
                      } else {
                        await shell.follow(s.journey, widget.from!, widget.to!, book: f.book);
                      }
                      if (mounted) setState(() => _starting = false);
                    },
              icon: const Icon(Icons.notifications_active_outlined),
              label: Text(
                gone
                    ? 'Поездка уже прошла'
                    : own == null
                    ? 'Следить за поездкой'
                    : m.fitsLater(s.journey)
                    ? 'Запланировать'
                    : 'Следить вместо текущей',
              ),
            ),
    );
    final small = Theme.of(context).textTheme.bodySmall!, day = dayText(s.journey.departure, t);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!s.broken && (following || s.journey.departure - t < 3600 && !gone)) ...[
          StepBox(nextStep(f, s, t)),
          const SizedBox(height: 12),
        ],
        if (s.broken) ...[_broken(s), const SizedBox(height: 14)],
        Ends(
          Text(
            s.broken ? 'Что можно сделать' : 'На месте в ${clock(s.arrival)}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
          Text(
            f.fetched == 0
                ? 'по расписанию'
                : 'проверено ${t - f.fetched < 60 ? '${t - f.fetched} с' : minutes(t - f.fetched)} назад',
            style: small,
          ),
        ),
        if (!s.broken)
          Text(
            [
              if (day != 'сегодня') day,
              'выезд ${clock(s.journey.departure)}',
              'в пути ${minutes(s.arrival - s.journey.departure)}',
              changesText(s.journey),
            ].join(', '),
            style: small.copyWith(fontSize: 14.5),
          ),
        const SizedBox(height: 12),
        if (f.book == null) NewsBox(m.newsOn(s.journey.rides)),
        if (s.broken) ..._ways(f, s, following) else ..._ribbon(f, s),
        if (!s.broken && s.faster != null) ...[
          const SizedBox(height: 14),
          Text('Есть быстрее', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          _OtherWay(s.faster!, s, onTake: () => _take(s.faster!, following), main: false),
        ],
        const SizedBox(height: 14),
        if (following)
          ..._answers(f, s)
        else if (!gone) ...[
          Center(
            child: TextButton.icon(
              onPressed: () =>
                  widget.fromChain ? shell.back() : shell.push(ChainView.of(s.journey, widget.from!, widget.to!)),
              icon: const Icon(Icons.tune, size: 19),
              label: const Text('Изменить по частям'),
            ),
          ),
          Center(
            child: TextButton.icon(
              onPressed: () => PlanSheet.open(context, planLike(s.journey, widget.from!, widget.to!)),
              icon: const Icon(Icons.event_repeat, size: 19),
              label: const Text('Повторять по дням'),
            ),
          ),
          Text(
            'Приложение можно закрыть: придёт уведомление, когда пора выходить или пересадка под угрозой.',
            textAlign: TextAlign.center,
            style: small,
          ),
        ],
      ],
    );
  }

  Future<void> _take(Journey way, bool following) async {
    final shell = Shell.of(context);
    if (following) return ModelScope.read(context).switchTo(way);
    shell.replace(JourneyView(way, widget.from!, widget.to!, book: widget.book));
  }

  // When the plan holds -------------------------------------------------------------------

  List<Widget> _ribbon(Follower f, TrackStatus s) {
    final legs = s.journey.legs, out = <Widget>[], m = ModelScope.of(context);
    Color color(int i) => rideColor(m.shapes, s.rides[i].ride);

    const foot = Colors.transparent;
    final first = legs.first, last = legs.last;
    if (first is Walk && first.seconds >= 60 && s.current == 0 && s.stage == Stage.before) {
      out.add(
        RibbonRow(
          time: s.rides.isEmpty ? null : s.rides.first.departure - first.seconds,
          dot: Hue.soft,
          below: foot,
          child: _name('Пешком ${minutes(first.seconds)}', sub: 'до ${shortName(first.to)}'),
        ),
      );
    }
    for (final (i, r) in s.rides.indexed) {
      final ride = r.ride, online = f.trips[ride.run], c = color(i);
      final change = s.changes.where((c) => c.index == i).firstOrNull;
      void toRun() => Shell.of(context).push(
        f.book == null
            ? RunView(ride.run, board: ride.board, alight: ride.alight, online: online)
            : FarRunView(ride.tripId, ride.own!),
      );
      if (i < s.current) {
        // What is behind takes one line.
        out.add(
          RibbonRow(
            time: r.arrival,
            dot: Hue.rails,
            above: out.isEmpty ? null : foot,
            below: foot,
            onTap: toRun,
            child: _name('${ride.line} до ${shortName(ride.to.name)}', sub: 'позади', soft: true),
          ),
        );
        continue;
      }
      out
        ..add(
          RibbonRow(
            time: r.departure,
            planned: ride.from.departure,
            dot: c,
            above: out.isEmpty ? null : foot,
            below: c,
            child: _name(shortName(ride.from.name), track: online?.tracks[ride.board]),
          ),
        )
        ..add(
          RibbonRow(
            above: c,
            onTap: toRun,
            child: _RideLine(r, number: online == null ? null : trainNumber(online.name)),
          ),
        )
        ..add(
          RibbonRow(
            time: r.arrival,
            planned: ride.to.arrival,
            dot: c,
            above: c,
            below: change != null || last is Walk && last.seconds >= 60 && i == s.rides.length - 1 ? foot : null,
            child: _name(
              shortName(ride.to.name),
              track: online?.tracks[ride.alight],
              strong: i == s.rides.length - 1 || s.stage == Stage.aboard && i == s.current,
            ),
          ),
        );
      if (change != null) {
        final next = s.rides[i + 1].ride, track = f.trips[next.run]?.tracks[next.board]?.$1;
        out.add(
          RibbonRow(
            above: foot,
            child: _Margin(change, to: track),
          ),
        );
      }
    }
    if (last is Walk && last.seconds >= 60) {
      out.add(
        RibbonRow(
          time: s.arrival,
          dot: Hue.text,
          above: out.isEmpty ? null : foot,
          child: _name(shortName(f.followed.to.name), sub: 'пешком ${minutes(last.seconds)}', strong: true),
        ),
      );
    }
    return out;
  }

  Widget _name(String name, {(String, String?)? track, String? sub, bool strong = false, bool soft = false}) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        name,
        style: TextStyle(
          fontSize: 16,
          height: 1.25,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
          color: soft ? Hue.soft : Hue.text,
        ),
      ),
      if (track != null) TrackText(track),
      if (sub != null) Text(sub, style: Theme.of(context).textTheme.bodySmall),
    ],
  );

  // When it does not ---------------------------------------------------------------------

  Widget _broken(TrackStatus s) {
    final c = s.changes.where((c) => c.risk == Risk.broken).firstOrNull;
    final late = c == null || s.rides[c.index].cancelled || s.rides[c.index + 1].cancelled
        ? ''
        : '${s.rides[c.index].ride.line} придёт в ${clock(c.arrival)}, на пересадку нужно ${minutes(c.needed)}, '
              'а ${s.rides[c.index + 1].ride.line} уходит в ${clock(c.departure)}.';
    return Alert(title: brokenTitle(s), text: late, bad: true);
  }

  List<Widget> _ways(Follower f, TrackStatus s, bool following) {
    if (s.options.isEmpty) return const [Text('Других вариантов на ближайшие часы нет.')];
    // One best thing to do, and two more at most: this is read in a hurry.
    final ways = s.options.take(3).toList();
    return [
      for (final (i, w) in ways.indexed) ...[
        if (i > 0) const SizedBox(height: 10),
        _OtherWay(w, s, onTake: () => _take(w, following), main: i == 0),
      ],
    ];
  }

  // What the traveller can say -----------------------------------------------------------

  List<Widget> _answers(Follower f, TrackStatus s) {
    final m = ModelScope.of(context);
    final next = s.stage == Stage.aboard ? s.current + 1 : s.current;
    final line = next < s.rides.length ? s.rides[next].ride.line : '';
    final near = next < s.rides.length && (s.rides[next].departure - now()).abs() < 900 && !s.finished;
    final missed = near && f.followed.missed != next && !s.broken;
    return [
      if (near && f.followed.aboard != next)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: OutlinedButton(
            onPressed: () => m.say(aboard: next),
            child: Text(s.broken ? 'Всё-таки успеваю на $line' : 'Уже в $line'),
          ),
        ),
      if (!s.finished)
        Row(
          children: [
            if (missed) ...[
              Expanded(
                child: OutlinedButton(
                  onPressed: () => m.say(missed: next),
                  child: Text('Не успел на $line'),
                ),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: OutlinedButton(onPressed: () => _others(f, s), child: const Text('Другие пути')),
            ),
          ],
        ),
      if (f.followed.isQuiet)
        TextButton(onPressed: m.followAloud, child: const Text('Напоминать о выходе и пересадках')),
      TextButton(onPressed: m.stopFollowing, child: const Text('Закончить слежение')),
    ];
  }

  /// A search from where the traveller can get off next.
  void _others(Follower f, TrackStatus s) {
    final shell = Shell.of(context), to = f.followed.to;
    if (s.stage == Stage.before || s.rides.isEmpty) return shell.push(WaysView(f.followed.from, to));
    final aboard = s.stage == Stage.aboard, r = s.rides[s.current];
    final c = aboard ? r.ride.to : r.ride.from;
    shell.push(WaysView(PlaceRef(c.name, c.lat, c.lon), to, time: aboard && r.arrival > now() ? r.arrival : null));
  }
}

/// One row of the ribbon: the time, the rail with its stop, and what there is to say.
class RibbonRow extends StatelessWidget {
  const RibbonRow({
    required this.child,
    this.time,
    this.planned,
    this.dot,
    this.above,
    this.below,
    this.onTap,
    super.key,
  });

  final int? time, planned;
  final Color? dot, above, below;
  final Widget child;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = time, p = planned, moved = t != null && p != null && (t - p).abs() >= 60;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: MediaQuery.textScalerOf(context).scale(46),
              child: t == null
                  ? null
                  : Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            clock(t),
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 15.5,
                              height: 1.25,
                              fontWeight: FontWeight.w700,
                              color: moved ? Hue.late : Hue.text,
                            ),
                          ),
                          if (moved)
                            Text(
                              clock(p),
                              style: const TextStyle(
                                fontSize: 12.5,
                                color: Hue.soft,
                                decoration: TextDecoration.lineThrough,
                              ),
                            ),
                        ],
                      ),
                    ),
            ),
            SizedBox(
              width: 34,
              child: CustomPaint(
                painter: RailPainter(above: above, below: below, dot: dot, at: 14),
              ),
            ),
            Expanded(
              child: Padding(padding: const EdgeInsets.fromLTRB(2, 4, 0, 10), child: child),
            ),
          ],
        ),
      ),
    );
  }
}

class _RideLine extends StatelessWidget {
  const _RideLine(this.status, {required this.number});

  final RideStatus status;
  final String? number;

  @override
  Widget build(BuildContext context) {
    final r = status.ride;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            RideChip(r),
            const SizedBox(width: 9),
            Expanded(
              child: LiveMark(
                status.departureDelay,
                live: status.live,
                cancelled: status.cancelled,
                more: number == null ? '' : 'поезд $number',
              ),
            ),
            const Icon(Icons.chevron_right, size: 20, color: Hue.soft),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          'до ${shortName(r.headsign)}, ${stopsText(r.alight - r.board)}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// The margin of a change: how long the way takes, what is left, and what follows otherwise.
class _Margin extends StatelessWidget {
  const _Margin(this.change, {required this.to});

  final ChangeStatus change;
  final String? to;

  @override
  Widget build(BuildContext context) {
    final c = change, stay = c.stays.firstOrNull, tight = c.risk != Risk.safe, ink = tight ? Hue.warnText : Hue.text;
    final left = c.spare < 0 ? 0 : c.spare, total = c.needed + left;
    final b = c.backup, small = Theme.of(context).textTheme.bodySmall!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 11),
          decoration: BoxDecoration(
            color: tight ? Hue.warnBack : const Color(0xFFF1F5F5),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                alignment: WrapAlignment.spaceBetween,
                spacing: 10,
                children: [
                  Text(
                    tight
                        ? 'Впритык: ${spareText(c)}'
                        : (stay == null
                              ? 'Запас ${minutes(left)}'
                              : 'Пауза ${minutes(pauseOf(c))}: ${shortName(stay.place)}'),
                    style: TextStyle(fontWeight: FontWeight.w700, color: ink),
                  ),
                  Text(
                    stay == null
                        ? 'идти ${minutes(c.needed)}${to == null ? '' : ' на путь $to'}'
                        : 'не меньше ${minutes(stay.seconds)}',
                    style: small.copyWith(color: ink, fontSize: 14),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              // What is needed against the time that remains.
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 8,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: total == 0 ? 1 : c.needed,
                        child: ColoredBox(color: tight ? Hue.warnText : Hue.accent),
                      ),
                      if (left > 0) ...[
                        const SizedBox(width: 2),
                        Expanded(
                          flex: left,
                          child: ColoredBox(color: tight ? const Color(0xFFF2A65A) : const Color(0xFFB5DCC8)),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        if (b != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: CustomPaint(
              painter: const _Dashes(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      b.rides.isEmpty
                          ? 'Не успеете: пешком'
                          : 'Не успеете: ${b.rides.first.line} в ${clock(b.rides.first.from.departure)}',
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                    Text('на месте в ${clock(b.arrival)}', style: small),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// The border of what is only a second choice.
class _Dashes extends CustomPainter {
  const _Dashes();

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = Hue.good
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final way = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12)));
    for (final part in way.computeMetrics()) {
      for (var d = 0.0; d < part.length; d += 9) {
        canvas.drawPath(part.extractPath(d, d + 5), p);
      }
    }
  }

  @override
  bool shouldRepaint(_Dashes old) => false;
}

class _OtherWay extends StatelessWidget {
  const _OtherWay(this.way, this.now, {required this.onTake, required this.main});

  final Journey way;
  final TrackStatus now;
  final VoidCallback onTake;
  final bool main;

  @override
  Widget build(BuildContext context) {
    final diff = way.arrival - now.arrival, m = (diff.abs() / 60).round() * 60;
    return Panel(
      border: main ? Hue.accent : Hue.line,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Ends(
            AtGoal(way.arrival),
            Text(
              m == 0 ? '' : 'на ${minutes(m)} ${diff > 0 ? 'позже' : 'раньше'}',
              style: const TextStyle(color: Hue.soft),
            ),
          ),
          const SizedBox(height: 7),
          if (way.rides.isEmpty) const Text('Пешком'),
          for (final r in way.rides)
            Text(
              '${r.line} в ${clock(r.from.departure)} из ${shortName(r.from.name)}, выйти: ${shortName(r.to.name)}',
              style: const TextStyle(fontSize: 14.5, height: 1.4),
            ),
          const SizedBox(height: 9),
          WayStrip(way),
          const SizedBox(height: 11),
          if (main)
            FilledButton(onPressed: onTake, child: const Text('Ехать так'))
          else
            OutlinedButton(onPressed: onTake, child: const Text('Выбрать этот')),
        ],
      ),
    );
  }
}
