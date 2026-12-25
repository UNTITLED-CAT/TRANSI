import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/app_model.dart';
import '../logic/data.dart';
import '../logic/settings.dart';
import '../logic/words.dart';
import 'about_page.dart';
import 'data_page.dart';
import 'filters_page.dart';
import 'live_sheet.dart';
import 'parts.dart';
import 'theme.dart';

/// Everything that can be set, in a few groups. Each line says how things are now.
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), s = m.store, small = Theme.of(context).textTheme.bodySmall;
    Widget group(IconData icon, String title, String now, Widget page) => ListTile(
      leading: Icon(icon, color: Hue.accent),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(now, style: small),
      trailing: const Icon(Icons.chevron_right, color: Hue.soft),
      onTap: () => open<void>(context, page),
    );
    final hidden = s.hidden, notices = s.notices;
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          group(
            Icons.map_outlined,
            'Карта и транспорт',
            hidden.contains(MapLayer.vehicles)
                ? 'Транспорт не показан'
                : 'Транспорт показан, ${hidden.contains(MapLayer.buses) ? 'без автобусов' : 'с автобусами'}',
            const _MapSettings(),
          ),
          group(
            Icons.bolt,
            'Экспресс',
            s.mapBoards ? 'Включён, рейсов в окне: ${s.express.rows}, буквы ${s.express.letters.all}' : 'Выключен',
            const _ExpressSettings(),
          ),
          group(
            Icons.sensors,
            'Живые данные',
            'По Wi-Fi: ${_mode(s.live.onWifi)}. Мобильный интернет: ${_mode(s.live.onMobile)}',
            const _LivePage(),
          ),
          group(
            Icons.route_outlined,
            'Маршрут',
            'Deutschlandticket: ${s.filters.deutschlandticket ? 'да' : 'нет'}, '
                'шаг: ${_paces[s.filters.pace]?.toLowerCase() ?? 'свой'}',
            const _RouteSettings(),
          ),
          group(
            Icons.notifications_none,
            'Уведомления в поездке',
            notices.tells(NoticeKind.leave)
                ? 'Напомнить о выходе за ${minutes(notices.leaveAhead)}'
                : 'О выходе из дома не напоминать',
            const _NoticePage(),
          ),
          group(Icons.download_outlined, 'Регионы и расписание', m.info.name, const DataPage()),
          group(Icons.info_outline, 'О приложении и данных', 'Источники и лицензии', const AboutPage()),
        ],
      ),
    );
  }

  static String _mode(LiveMode mode) => switch (mode) {
    LiveMode.full => 'весь город',
    LiveMode.saving => 'экономно',
    LiveMode.timetable => 'расписание',
  };
}

final _paces = {1.3: 'Медленный', 1.0: 'Обычный', .8: 'Быстрый'};

/// A page of settings, with a way back to the usual ones where something differs from them.
class _Page extends StatelessWidget {
  const _Page(this.title, this.children, {this.onUsual});

  final String title;
  final List<Widget> children;

  /// Null: everything is as usual.
  final VoidCallback? onUsual;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.white,
    appBar: AppBar(
      backgroundColor: Colors.white,
      title: Text(title),
      actions: [if (onUsual != null) TextButton(onPressed: onUsual, child: const Text('Как было'))],
    ),
    body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: children),
  );
}

class _Group extends StatelessWidget {
  const _Group(this.title, this.child, {this.hint});

  final String title;
  final String? hint;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        child,
        if (hint case final h?)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(h, style: Theme.of(context).textTheme.bodySmall),
          ),
      ],
    ),
  );
}

class _Switch extends StatelessWidget {
  const _Switch(this.title, this.hint, {required this.on, required this.onChanged});

  final String title, hint;
  final bool on;

  /// Null: it cannot be changed.
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(title),
    subtitle: hint.isEmpty ? null : Text(hint, style: Theme.of(context).textTheme.bodySmall),
    value: on,
    onChanged: onChanged,
  );
}

/// A value on a scale. It is kept when the finger leaves, not at every step.
class _Scale extends StatefulWidget {
  const _Scale(this.title, this.value, this.from, this.to, this.steps, this.say, this.onChanged);

  final String title;
  final double value, from, to;
  final int steps;
  final String Function(double) say;

  /// [done] tells that the finger has left.
  final void Function(double value, {required bool done}) onChanged;

  @override
  State<_Scale> createState() => _ScaleState();
}

class _ScaleState extends State<_Scale> {
  double? _moving;

  @override
  Widget build(BuildContext context) {
    final w = widget, value = (_moving ?? w.value).clamp(w.from, w.to);
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Ends(
            Text(w.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            Text(
              w.say(value),
              style: const TextStyle(color: Hue.accent, fontWeight: FontWeight.w700),
            ),
          ),
          Slider(
            value: value,
            min: w.from,
            max: w.to,
            divisions: w.steps,
            semanticFormatterCallback: w.say,
            onChanged: (v) {
              setState(() => _moving = v);
              w.onChanged(v, done: false);
            },
            onChangeEnd: (v) {
              setState(() => _moving = null);
              w.onChanged(v, done: true);
            },
          ),
        ],
      ),
    );
  }
}

// The map ---------------------------------------------------------------------------------

class _MapSettings extends StatefulWidget {
  const _MapSettings();

  @override
  State<_MapSettings> createState() => _MapSettingsState();
}

class _MapSettingsState extends State<_MapSettings> {
  /// While a finger moves a value: only the picture follows it.
  VehicleLook? _trying;

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), look = _trying ?? m.store.vehicles, hidden = m.store.hidden;
    void set(VehicleLook next, {bool done = true}) {
      setState(() => _trying = done ? null : next);
      if (done) m.setVehicles(next);
    }

    Widget layer(MapLayer l, String title, String hint) => _Switch(
      title,
      hint,
      on: !hidden.contains(l),
      onChanged: (on) => m.showLayer(l, on: on),
    );
    return _Page('Карта и транспорт', onUsual: look.toJson().isEmpty ? null : () => set(const VehicleLook()), [
      layer(MapLayer.vehicles, 'Транспорт', 'Где он сейчас по расчёту, это не GPS'),
      layer(MapLayer.unsure, 'Транспорт без живых данных', 'Его полосы бледнее'),
      layer(MapLayer.buses, 'Автобусы', ''),
      layer(MapLayer.streets, 'Улицы', ''),
      _Group(
        'Моя поездка над меню',
        Segments(
          options: const {TripBarMode.always: 'Всегда', TripBarMode.once: 'Один раз', TripBarMode.never: 'Никогда'},
          value: m.store.tripBar,
          onChanged: m.setTripBar,
        ),
        hint: 'Ближайшая из сохранённых поездок снизу карты. «Один раз»: после запуска, пока вы не откроете что-нибудь другое.',
      ),
      _Details([
        _Preview(look),
        _Scale(
          'Длина полосы',
          look.length,
          .25,
          2,
          7,
          (v) => '× ${_number(v)}',
          (v, {required done}) => set(look.copyWith(length: v), done: done),
        ),
        _Scale(
          'Не длиннее',
          look.maxLength,
          100,
          1500,
          14,
          (v) => '${v.round()} м',
          (v, {required done}) => set(look.copyWith(maxLength: v), done: done),
        ),
        _Scale(
          'Толщина',
          look.width,
          2,
          10,
          8,
          _number,
          (v, {required done}) => set(look.copyWith(width: v), done: done),
        ),
        const SizedBox(height: 6),
        Text(
          'Полоса показывает, где транспорт может быть сейчас. Чем она длиннее, тем больше запас на неточность.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        _Switch(
          'Встречные по разным сторонам пути',
          'Иначе полосы идут по середине и накладываются',
          on: look.sides,
          onChanged: (on) => set(look.copyWith(sides: on)),
        ),
        if (!hidden.contains(MapLayer.buses))
          _Group(
            'Автобусы видны',
            Segments(
              options: {13.0: 'Издалека', 14.0: 'Обычно', 15.0: 'Вблизи'},
              value: look.busesFrom,
              onChanged: (v) => set(look.copyWith(busesFrom: v)),
            ),
          ),
      ]),
    ]);
  }
}

/// What few people change stays out of the way until it is asked for.
class _Details extends StatelessWidget {
  const _Details(this.children);

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
    child: ExpansionTile(
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      title: const Text('Подробно', style: TextStyle(fontWeight: FontWeight.w500)),
      children: children,
    ),
  );
}

String _number(double v) =>
    v == v.roundToDouble() ? '${v.round()}' : v.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '').replaceAll('.', ',');

/// Two trams on a stretch of 1.2 km, drawn as on the map.
class _Preview extends StatelessWidget {
  const _Preview(this.look);

  final VehicleLook look;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Пример: два трамвая на отрезке пути',
    child: ExcludeSemantics(
      child: Container(
        height: 104,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(color: Hue.land, borderRadius: BorderRadius.circular(16)),
        child: CustomPaint(painter: _PreviewPainter(look, MediaQuery.textScalerOf(context))),
      ),
    ),
  );
}

class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.look, this.scaler);

  final VehicleLook look;
  final TextScaler scaler;

  @override
  void paint(Canvas canvas, Size size) {
    const stretch = 1200.0, speed = 30 / 3.6;
    final rail = Paint()
      ..color = Hue.rails
      ..strokeWidth = 2;
    for (final (row, live) in [(0, true), (1, false)]) {
      final y = size.height * (row == 0 ? .28 : .68), way = row == 0 ? 1 : -1;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), rail);
      final metres = (2 * speed * uncertainty(live: live, age: 0) * look.length).clamp(
        look.minLength,
        look.maxLength < look.minLength ? look.minLength : look.maxLength,
      );
      final long = metres / stretch * size.width, side = look.sides ? look.side * way : 0.0;
      final a = Offset((size.width - long) / 2, y + side), b = a + Offset(long, 0), color = live ? Hue.accent : null;
      final brush = Paint()
        ..strokeCap = StrokeCap.round
        ..color = Colors.white
        ..strokeWidth = look.width + 2.4;
      canvas
        ..drawLine(a, b, brush)
        ..drawLine(
          a,
          b,
          brush
            ..color = color ?? Color.alphaBlend(Hue.accent.withValues(alpha: .5), Colors.white)
            ..strokeWidth = look.width,
        );
      final number = _text(live ? '2' : '4', 12, live ? Colors.white : Hue.soft, FontWeight.w700);
      final box = Rect.fromCenter(center: a + Offset(long / 2, 0), width: number.width + 12, height: number.height + 5);
      final round = RRect.fromRectAndRadius(box, const Radius.circular(6));
      canvas
        ..drawRRect(round, Paint()..color = Colors.white)
        ..drawRRect(
          round.deflate(1.6),
          Paint()..color = color ?? Color.alphaBlend(Hue.accent.withValues(alpha: .3), Colors.white),
        );
      number.paint(canvas, box.center - Offset(number.width / 2, number.height / 2));
      _text(live ? 'с живыми данными' : 'по расписанию', 11.5, Hue.soft).paint(canvas, Offset(12, y + 11));
    }
  }

  TextPainter _text(String text, double size, Color color, [FontWeight weight = FontWeight.w400]) => TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontFamily: 'Roboto', fontSize: size, color: color, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
    textScaler: scaler.clamp(maxScaleFactor: 1.2),
  )..layout();

  @override
  bool shouldRepaint(_PreviewPainter old) => old.look != look || old.scaler != scaler;
}

// The express mode ------------------------------------------------------------------------

class _ExpressSettings extends StatelessWidget {
  const _ExpressSettings();

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), look = m.store.express;
    return _Page('Экспресс', onUsual: look.toJson().isEmpty ? null : () => m.setExpress(const ExpressLook()), [
      _Switch(
        'Ближайшие рейсы у станций',
        'Номер линии, сторона света и минуты до отправления',
        on: m.store.mapBoards,
        onChanged: m.setMapBoards,
      ),
      _Group(
        'Рейсов в окне, не больше',
        Segments(
          options: const {2: '2', 3: '3', 4: '4', 5: '5', 6: '6'},
          value: look.rows,
          onChanged: (n) => m.setExpress(look.copyWith(rows: n)),
        ),
      ),
      _Group(
        'Буквы сторон света',
        Segments(
          options: {for (final l in CompassLetters.values) l: l.all},
          value: look.letters,
          onChanged: (l) => m.setExpress(look.copyWith(letters: l)),
        ),
        hint: 'Север, юг, запад, восток.',
      ),
      _Details([
        _Group(
          'Показывать рейсы в ближайшие',
          Segments(
            options: const {15: '15 мин', 30: '30 мин', 60: '60 мин'},
            value: look.within,
            onChanged: (n) => m.setExpress(look.copyWith(within: n)),
          ),
        ),
        _Group(
          'Окна появляются',
          Segments(
            options: {11.0: 'Издалека', 12.0: 'Обычно', 14.0: 'Вблизи'},
            value: look.from,
            onChanged: (z) => m.setExpress(look.copyWith(from: z)),
          ),
        ),
        _Group(
          'Окон на экране, не больше',
          Segments(
            options: const {8: '8', 16: '16', 24: '24', 40: '40'},
            value: look.most,
            onChanged: (n) => m.setExpress(look.copyWith(most: n)),
          ),
          hint: 'Каждое окно ставится, только если ему хватает места.',
        ),
      ]),
    ]);
  }
}

// Live data -------------------------------------------------------------------------------

class _LivePage extends StatelessWidget {
  const _LivePage();

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), live = m.store.live;
    return _Page('Живые данные', onUsual: live.toJson().isEmpty ? null : () => m.setLive(const LiveSettings()), [
      const LiveChoice(titled: false),
      if (live.onWifi == LiveMode.full)
        _Group(
          'Обновлять весь город по Wi-Fi',
          Segments(
            options: const {30: '30 с', 60: '1 мин', 120: '2 мин', 300: '5 мин'},
            value: live.everyOnWifi,
            onChanged: (n) => m.setLive(live.copyWith(everyOnWifi: n)),
          ),
          hint:
              'Каждый раз до 4,3 МБ. Открытая станция и поездка, за которой вы следите, обновляются чаще, отдельно от '
              'города.',
        ),
      if (live.onMobile == LiveMode.full)
        _Group(
          'Обновлять весь город через мобильный интернет',
          Segments(
            options: const {30: '30 с', 60: '1 мин', 120: '2 мин', 300: '5 мин'},
            value: live.everyOnMobile,
            onChanged: (n) => m.setLive(live.copyWith(everyOnMobile: n)),
          ),
          hint: 'До ${(4.3 * 3600 / live.everyOnMobile).round()} МБ за час с открытым приложением.',
        ),
      const SizedBox(height: 14),
      _Switch(
        'Новые места через мобильный интернет',
        'Карта и расписание соседних мест докачиваются, пока вы листаете карту, и остаются на телефоне. Экран '
            'города занимает до 1 МБ, расписание города с окрестностями до 0,5 МБ',
        on: live.mapOnMobile && live.onMobile != LiveMode.timetable,
        onChanged: live.onMobile == LiveMode.timetable ? null : (on) => m.setLive(live.copyWith(mapOnMobile: on)),
      ),
    ]);
  }
}

// Routes ----------------------------------------------------------------------------------

class _RouteSettings extends StatelessWidget {
  const _RouteSettings();

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), f = m.filters;
    return _Page('Маршрут', [
      _Switch(
        'Deutschlandticket',
        'Без ICE, IC и других дальних поездов',
        on: f.deutschlandticket,
        onChanged: (on) => m.setFilters(f.copyWith(deutschlandticket: on)),
      ),
      _Group(
        'Мой шаг',
        Segments(
          options: _paces,
          value: f.pace,
          onChanged: (p) => m.setFilters(f.copyWith(pace: p)),
        ),
        hint:
            'Около ${_number((45 / f.pace).round() / 10)} км/ч. От этого зависит, когда выходить и на какую пересадку '
            'вы успеваете.',
      ),
      const SizedBox(height: 12),
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('Все фильтры поиска'),
        subtitle: Text(
          'Виды транспорта, пересадки, запас, ходьба до остановки',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        trailing: const Icon(Icons.chevron_right, color: Hue.soft),
        onTap: () => open<void>(context, const FiltersPage()),
      ),
    ]);
  }
}

// Notices ---------------------------------------------------------------------------------

class _NoticePage extends StatelessWidget {
  const _NoticePage();

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), n = m.store.notices;
    Widget kind(NoticeKind k, String title, String hint) => _Switch(
      title,
      hint,
      on: n.tells(k),
      onChanged: (on) => m.setNotices(n.turn(k, on: on)),
    );
    return _Page(
      'Уведомления в поездке',
      onUsual: n.toJson().isEmpty ? null : () => m.setNotices(const NoticeSettings()),
      [
        Text(
          'Они приходят, пока вы следите за поездкой, даже если приложение закрыто.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        kind(NoticeKind.leave, 'Пора выходить из дома', ''),
        if (n.tells(NoticeKind.leave))
          Segments(
            options: const {180: 'За 3 мин', 300: 'За 5 мин', 600: 'За 10 мин', 900: 'За 15 мин'},
            value: n.leaveAhead,
            onChanged: (s) => m.setNotices(n.copyWith(leaveAhead: s)),
          ),
        const SizedBox(height: 10),
        kind(NoticeKind.getOff, 'Скоро ваша остановка', ''),
        if (n.tells(NoticeKind.getOff))
          Segments(
            options: const {60: 'За 1 мин', 150: 'За 2,5 мин', 300: 'За 5 мин'},
            value: n.getOffAhead,
            onChanged: (s) => m.setNotices(n.copyWith(getOffAhead: s)),
          ),
        const SizedBox(height: 10),
        kind(NoticeKind.track, 'Сменился путь', ''),
        kind(NoticeKind.tight, 'Пересадка впритык', 'С запасным вариантом, если не успеть'),
        kind(NoticeKind.faster, 'Есть путь быстрее', ''),
        const _Switch('План больше не держится', 'Об этом приложение говорит всегда', on: true, onChanged: null),
        const SizedBox(height: 14),
        Text(
          'Звук и вибрация настраиваются в Android: нажмите на уведомление и удерживайте его.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}

/// How much was received this month, in words.
String usageLine(AppModel m) {
  String size(int bytes) =>
      bytes < 1 << 20 ? '${(bytes / 1024).round()} КБ' : '${_number((bytes / 104857.6).round() / 10)} МБ';
  final u = m.usage;
  return 'Загружено в этом месяце: ${size(u.mobile)} через мобильный интернет, ${size(u.wifi)} по Wi-Fi.';
}
