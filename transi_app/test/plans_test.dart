import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/logic/service.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/plan_sheet.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'fake_transitous.dart';
import 'phone.dart';

/// Remembers when the phone is to wake up.
class _Alarm extends FollowService {
  int? time;
  int asked = 0;

  @override
  Future<void> schedule(int? at) async => time = at;

  @override
  Future<bool> allowNotices() async => ++asked > 0;
}

void main() {
  setUpAll(loadFonts);
  final evening = localTime(2026, 12, 27, 21);
  const here = PlaceRef('Моё место', 48.9932, 8.3930);
  final fake = FakeTransitous(Phone.data.table);
  Finder text(String t) => find.textContaining(t, findRichText: true);

  testWidgets('a trip of every week: made, paused for a day, changed and removed', (tester) async {
    final alarm = _Alarm(), p = await Phone.open(tester, evening, online: fake.call, service: alarm, here: here);
    await p.section('Поездки');
    await p.shot('b0-home');
    await p.tap(find.byTooltip('Добавить поездку по дням'));
    await p.tap('Куда?');
    await tester.enterText(find.byType(TextField), 'Mühlburger Tor');
    await p.settle();
    await p.tap(find.byType(ListTile));
    await p.tap('От моего места');
    expect(find.text('Моё место'), findsOneWidget);
    await p.shot('b1-chosen');
    await p.tap('Выбрать дни и время');
    expect(find.byType(PlanSheet), findsOneWidget);
    expect(find.text('На месте к 08:00'), findsOneWidget);
    await p.shot('b1-plan');
    await p.tap('Пт');
    await p.tap('Повторять');
    await p.settle();

    expect(find.text('Мои поездки'), findsOneWidget);
    final plan = p.model.store.plans.single, due = p.model.ahead.single;
    expect(plan.days, {1, 2, 3, 4});
    expect((plan.from.name, alarm.asked), ('Место на карте', 1));
    expect(due.way!.arrival, lessThanOrEqualTo(localTime(2026, 12, 28, 8)));
    expect(alarm.time, due.way!.departure - 3600);
    await p.see(text('пн, вт, ср, чт, на месте к 08:00'));
    expect(text('завтра 07:'), findsOneWidget);
    await p.shot('b2-planned');

    Future<void> choose(String what) async {
      await p.tap(find.byTooltip('Изменить поездку: Mühlburger Tor'));
      await p.tap(text(what));
      await p.settle();
    }

    await choose('Пропустить: завтра');
    expect(alarm.time, due.way!.departure - 3600 + 86400);
    await choose('Поставить на паузу');
    expect((find.text('на паузе').evaluate().length, alarm.time), (1, null));
    await choose('Дни и время');
    await p.tap('Выезд');
    await p.tap('Сохранить');
    await p.settle();
    expect(text('выезд с 08:00'), findsOneWidget);
    expect(alarm.time, isNotNull);
    expect((Store(p.model.store.file)..load()).plans.single.arrive, isFalse);
    // A tap shows the way of that day.
    await p.tap(text('выезд с 08:00'));
    expect(find.byType(JourneyPanel), findsOneWidget);
    await p.swipeBack();
    await choose('Удалить');
    expect((p.model.store.plans.length, alarm.time), (0, null));
    await p.close();
  });

  testWidgets('while one journey is followed another one waits for its time', (tester) async {
    final alarm = _Alarm(), start = localTime(2026, 12, 28, 7);
    final p = await Phone.open(tester, start, online: fake.call, service: alarm);
    await p.section('Поездки');
    await p.tap('Stuttgart Hbf');
    await p.tap(find.byType(WayCard).first);
    await p.tap('Следить за поездкой');
    final own = p.model.follower!.journey!;
    final later = p.model.store.trips[1];
    final ways = await p.model.search(Query(later.from, later.to, own.arrival + 3600, p.model.filters));
    expect(p.model.fitsLater(ways.first), isTrue);
    expect(p.model.fitsLater(own), isFalse);
    await p.model.followLater(ways.first, later.from, later.to);
    // One step back from the journey under way.
    await p.tap(find.byTooltip('Назад'));
    await p.see(text('один раз'));
    await p.shot('b4-later');
    expect(p.model.store.followed!.journey.departure, own.departure);
    expect((Store(p.model.store.file)..load()).later.single.journey.departure, ways.first.departure);
    // It opens like any other, and says that it waits already.
    await p.tap(text('один раз'));
    expect(find.byType(JourneyPanel), findsOneWidget);
    expect(find.text('Уже запланирована'), findsOneWidget);
    await p.tap(find.byTooltip('Назад'));
    await p.tap(find.byTooltip('Убрать из запланированных'));
    expect(p.model.store.later, isEmpty);
    await p.close();
  });

  testWidgets('a journey that was found is repeated on the same days', (tester) async {
    final p = await Phone.open(tester, localTime(2026, 12, 28, 7), online: fake.call, service: _Alarm());
    await p.section('Поездки');
    await p.tap('Stuttgart Hbf');
    await p.tap(find.byType(WayCard).first);
    await p.see(text('Повторять по дням'));
    await p.shot('b5-journey');
    await p.tap('Повторять по дням');
    expect(text('Не раньше 07:'), findsOneWidget);
    await p.tap('Повторять');
    expect(p.model.store.plans.single.days, {1, 2, 3, 4, 5});
    await p.close();
  });
}
