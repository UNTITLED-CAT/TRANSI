import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:transi/logic/chain.dart';
import 'package:transi/logic/data.dart';
import 'package:transi/logic/engine.dart';
import 'package:transi/ui/panels/chain_panel.dart';
import 'package:transi/ui/panels/journey_panel.dart';
import 'package:transi/ui/parts.dart';
import 'package:transi/ui/way_card.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

void main() {
  setUpAll(loadFonts);
  final engine = Engine(Phone.data);
  const ebert = PlaceRef('Karlsruhe Ebertstraße', 48.99455, 8.39507);
  const europa = PlaceRef('Karlsruhe Europaplatz', 49.00991, 8.39431);
  const durlach = PlaceRef('Karlsruhe-Durlach', 49.00214, 8.46266);
  const stuttgart = PlaceRef('Stuttgart Hbf', 48.785, 9.18292);
  final start = localTime(2026, 12, 28, 14, 0);
  const filters = Filters(deutschlandticket: true);

  test('changing the order keeps what still leads from the same place to the same next one', () {
    final way = engine.chain(Draft([ebert, europa], time: start), start, filters).links.single!;
    final d = Draft([ebert, europa, durlach, stuttgart], stays: [0, 600, 0, 0], pins: [way, null, null]);
    expect(d.insert(3, ebert).pins, [way, null, null, null]);
    expect(d.remove(2).pins, [way, null]);
    expect(
      [d.swap(1).pins, d.swap(1).stays],
      [
        [null, null, null],
        [0, 0, 600, 0],
      ],
    );
    expect(d.replace(1, durlach).pins, [null, null, null]);
    final saved = d.saved(ebert);
    expect([saved.fromHere, saved.places.length], [true, 3]);
    expect(SavedChain.fromJson(saved.toJson()), saved);
    expect(saved.from(durlach).places.first, durlach);
  });

  test('every way that is found falls into parts and fits together again', () {
    for (final to in [stuttgart, durlach]) {
      for (final way in engine.search(Query(ebert, to, start, filters))) {
        final (d, links) = Draft.of(way, ebert, to);
        expect(links.length, way.transfers + 1);
        final plan = ChainPlan(chainOf(d, start, engine.index), links, filters.options), whole = plan.whole!;
        expect([whole.departure, whole.arrival, whole.transfers], [way.departure, way.arrival, way.transfers]);
      }
    }
  });

  testWidgets('a trip with a pause and a chosen train is put together, kept and followed', (tester) async {
    final p = await Phone.open(tester, start, prepare: (s) => s.trips = [const SavedTrip(ebert, stuttgart)]);
    Finder chain(Finder what) => find.descendant(of: find.byType(ChainPanel), matching: what);
    await p.section('Маршрут');
    await p.tap('Stuttgart Hbf');
    await p.tap('Остановка по пути');
    await tester.enterText(find.byType(TextField), 'Durlach Bahnhof');
    await p.settle();
    await p.tap(find.byType(ListTile));
    expect(chain(find.byIcon(Icons.push_pin_outlined)), findsNWidgets(2));
    await p.shot('80-chain');

    // Beside the name counts too.
    final name = chain(find.text('Stuttgart Hbf'));
    expect(name, findsOneWidget);
    await tester.tapAt(tester.getCenter(name).translate(160, 0));
    await p.settle();
    expect(find.text('Куда: остановка'), findsOneWidget);
    await p.swipeBack();
    await p.settle();

    await p.tap('Пауза');
    await p.shot('81-pause');
    await p.tap('45 мин');
    expect(find.text('Пауза от 45 мин'), findsOneWidget);
    expect(find.textContaining('дальше в'), findsOneWidget);

    // Another train for the second part.
    await p.tap(chain(find.byType(RideChip)).last);
    await p.shot('82-choices');
    final cards = find.byType(WayCard);
    final later = tester.widget<WayCard>(cards.at(3)).way;
    await p.tap(cards.at(3));
    expect(chain(find.byIcon(Icons.push_pin)), findsOneWidget);
    expect(find.textContaining('дальше в ${clock(later.departure)}'), findsOneWidget);
    await p.shot('83-pinned');

    await p.tap(find.byTooltip('Добавить в мои поездки').last);
    expect(p.model.store.chains.single.stays, [0, 2700, 0]);

    await p.tap('Показать поездку');
    expect(find.textContaining('1 пауза'), findsOneWidget);
    await p.shot('84-journey');
    await p.tap('Следить за поездкой');
    final s = p.model.status!;
    expect([s.risk, s.changes.where((c) => c.stays.isNotEmpty).length, s.journey.picked], [Risk.safe, 1, true]);
    await p.see(find.textContaining('не меньше 45 мин'));
    await p.shot('85-followed');

    await p.tap('Закончить слежение');
    await p.section('Поездки');
    await p.see(find.text('Поездки по частям'));
    await p.shot('86-kept');
    await p.close();
  });

  testWidgets('a way that was found can be changed by its parts', (tester) async {
    final p = await Phone.open(tester, start, prepare: (s) => s.trips = [const SavedTrip(ebert, stuttgart)]);
    await p.section('Маршрут');
    await p.tap('Stuttgart Hbf');
    await p.tap(find.byType(WayCard));
    final way = tester.widget<JourneyPanel>(find.byType(JourneyPanel)).journey!;
    await p.tap('Изменить по частям');
    final chips = find.descendant(of: find.byType(ChainPanel), matching: find.byType(RideChip));
    expect(chips, findsNWidgets(way.rides.length));
    // Two chosen rides that do not fit are said, not hidden.
    await p.tap(chips.last);
    await p.tap(find.byType(WayCard).first);
    await p.shot('87-parts');
    await p.close();
  });
}
