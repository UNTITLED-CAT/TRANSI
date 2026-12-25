import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' show LatLng;
import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/clock.dart';
import '../logic/beyond.dart';
import '../logic/chain.dart';
import '../logic/data.dart';
import '../logic/settings.dart';
import 'layers_sheet.dart';
import 'over_map.dart';
import 'panels/chain_panel.dart';
import 'panels/far_run_panel.dart';
import 'panels/home_panel.dart';
import 'panels/journey_panel.dart';
import 'panels/map_panel.dart';
import 'panels/run_panel.dart';
import 'panels/station_panel.dart';
import 'panels/ways_panel.dart';
import 'parts.dart';
import 'theme.dart';
import 'tiles.dart';
import 'transit_map.dart';

/// What the panel over the map can show. New screens are added here: one case, one panel.
sealed class View {
  const View();

  Widget panel();

  /// How much of the screen the panel takes when it opens.
  double get height => Shell.half;

  /// The panel covers the map.
  bool get full => height == Shell.full;

  /// The panel has its own way back: the map shows none.
  bool get ownBack => full;
}

/// The map itself, with a line to find a station.
class MapView extends View {
  const MapView();

  @override
  double get height => Shell.line;

  @override
  Widget panel() => const MapPanel();
}

/// The saved trips and stations.
class HomeView extends View {
  const HomeView();

  @override
  bool get ownBack => true;

  @override
  Widget panel() => const HomePanel();
}

class StationView extends View {
  const StationView(this.place);

  final PlaceRef place;

  @override
  Widget panel() => StationPanel(place);
}

class RunView extends View {
  const RunView(this.run, {this.board, this.alight, this.online});

  final Run run;

  /// Where the traveller gets on and off, when that is known.
  final int? board, alight;
  final OnlineTrip? online;

  @override
  Widget panel() => RunPanel(run, board: board, alight: alight, online: online);
}

/// A trip that only the internet knows.
class FarRunView extends View {
  const FarRunView(this.trip, this.line, {this.run});

  /// The trip as the source calls it.
  final String trip;
  final Line line;

  /// Its number on the map, when it was touched there.
  final Run? run;

  @override
  Widget panel() => FarRunPanel(trip, line, run: run);
}

class WaysView extends View {
  const WaysView(this.from, this.to, {this.time, this.arrive = false, this.isOpen = false}) : keep = null;

  /// The same panel, but what is chosen there is added to the trips.
  const WaysView.add(Keep this.keep) : from = null, to = null, time = null, arrive = false, isOpen = true;

  /// Without a start it is the present place, unless [isOpen]. Without a goal the panel asks for it.
  final PlaceRef? from, to;

  /// The start is not chosen yet: nobody looks for the present place before the traveller says so.
  final bool isOpen;

  /// Null is now.
  final int? time;

  /// [time] is the latest arrival.
  final bool arrive;
  final Keep? keep;

  @override
  bool get ownBack => true;

  @override
  Widget panel() => WaysPanel(from, to, time: time, arrive: arrive, keep: keep, isOpen: isOpen);
}

/// A trip that the traveller puts together out of parts.
class ChainView extends View {
  const ChainView(this.draft) : links = null;

  /// The parts of a journey that was found.
  ChainView.of(Journey journey, PlaceRef from, PlaceRef to) : this._(Draft.of(journey, from, to));
  ChainView._((Draft, List<Journey>) parts) : draft = parts.$1, links = parts.$2;

  final Draft draft;

  /// The ways to begin with. Null: they have to be found.
  final List<Journey>? links;

  @override
  double get height => Shell.full;

  @override
  Widget panel() => ChainPanel(draft, links: links);
}

/// A journey that is looked at.
class JourneyView extends View {
  const JourneyView(this.journey, this.from, this.to, {this.book, this.fromChain = false});

  final Journey journey;
  final PlaceRef from, to;

  /// Has the trips when the timetable of the phone does not.
  final TripBook? book;

  /// The parts that it was put together from lie under it.
  final bool fromChain;

  @override
  Widget panel() => JourneyPanel(journey, from, to, book: book, fromChain: fromChain);
}

/// The journey under way. There is one, and it stands in the section of the trips.
class FollowedView extends View {
  const FollowedView();

  @override
  Widget panel() => const JourneyPanel.followed();
}

/// The menu at the bottom. Another section is one more line here.
enum Section {
  map('Карта', Icons.map_outlined, Icons.map, MapView()),
  route('Маршрут', Icons.route_outlined, Icons.route, WaysView(null, null, isOpen: true)),
  trips('Поездки', Icons.star_border, Icons.star, HomeView());

  const Section(this.title, this.icon, this.iconOn, this.root);

  final String title;
  final IconData icon, iconOn;
  final View root;
}

class _Entry {
  _Entry(this.view, {this.picked = false});

  final View view;

  /// It was chosen on the map or searched for: a new choice, not a closer look at the view below.
  final bool picked;
  late final Widget panel = view.panel();
  final key = GlobalKey();
  final show = ValueNotifier<MapShow>(const MapShow());
  final footer = ValueNotifier<Widget?>(null);

  /// How things stood when another view came on top.
  double? height, scroll;

  /// How much of the panel is seen at least. Null: as much as of the one under the map.
  double? fold;
  MapCamera? camera;

  /// What the camera went to already.
  Object? aimed;
}

/// The panel of one section. Each has its own, at its own height: a change of section moves nothing.
class _Dock {
  _Dock(double start) : extent = ValueNotifier(start);

  final sheet = DraggableScrollableController();

  /// How high the panel stands, also before it has moved for the first time.
  final ValueNotifier<double> extent;
  ScrollController? scroll;

  /// The lowest height of the panel, as a share of the screen.
  double line = Shell.line;

  /// The view that it was found for.
  _Entry? lined;

  /// The panel is as low as it goes.
  bool get isLow => extent.value <= line + .01;
}

/// The whole app: one map, one panel over it, and the menu. Every section of the menu has its
/// own pile of views and keeps it while another one is on the screen.
class Shell extends StatefulWidget {
  const Shell({super.key});

  /// The three heights of the panel. The lowest one is as high as what has to be read there.
  static const line = .2, half = .6, full = .95;

  /// What the panel is pulled up by.
  static const handle = ValueKey('handle');

  /// Room for the button of a panel at the bottom, with up to two lines in it.
  static double footerOf(BuildContext context) => 24 + math.max(48, MediaQuery.textScalerOf(context).scale(41));

  static ShellState of(BuildContext context) => context.getInheritedWidgetOfExactType<_ShellScope>()!.shell;

  @override
  State<Shell> createState() => ShellState();
}

class _ShellScope extends InheritedWidget {
  const _ShellScope(this.shell, {required super.child});

  final ShellState shell;

  @override
  bool updateShouldNotify(_ShellScope old) => false;
}

class ShellState extends State<Shell> with SingleTickerProviderStateMixin {
  final _map = MapController();
  final _docks = {for (final s in Section.values) s: _Dock(s.root.height)};
  final _piles = {
    for (final s in Section.values) s: [_Entry(s.root)],
  };
  Section _section = Section.map;
  Timer? _timer;

  /// From one section to another. The edge of the panel goes from the height of the old one to that
  /// of the new one, and what stands in it changes meanwhile. The map does not move.
  late final _change = AnimationController(vsync: this, value: 1, duration: const Duration(milliseconds: 280))
    ..addStatusListener((s) {
      if (s == AnimationStatus.completed && _before != null) setState(_arrive);
    });
  late final Animation<double> _changed = CurvedAnimation(parent: _change, curve: Curves.easeOutCubic);
  late final _moves = Listenable.merge([_change, for (final d in _docks.values) d.extent]);

  /// How much of what stands in the panel of a section can be seen: first the old goes, then the new
  /// comes, so that no text stands on another.
  double _seen(Section s) => _before == null
      ? 1
      : s == _section
      ? ((_change.value - .25) / .6).clamp(0, 1)
      : (1 - _change.value / .35).clamp(0, 1);

  /// The section that goes out of sight at the moment, and where the edge was when that began.
  Section? _before;
  double _edgeBefore = 0;

  /// The upper edge of the panel as it is seen, as a share of the screen.
  double get _edge {
    final to = _dock.extent.value;
    return _before == null ? to : _edgeBefore + (to - _edgeBefore) * _changed.value;
  }

  /// Of two panels the lower one lies above and fades: the other one reaches the bottom at any time.
  Section get _above => _before != null && _docks[_before]!.extent.value < _dock.extent.value ? _before! : _section;

  /// The next departures of the saved trips, for the list and for the bar over the menu.
  final nextRides = ValueNotifier<Map<SavedTrip, List<Journey>>>(const {});
  bool _asking = false, _again = false;

  /// Since the app started the traveller has gone on from the map with the bar of the nearest trip, and
  /// has closed that bar while it was set to this.
  bool _tripSeen = false;
  TripBarMode? _tripClosed;

  /// The views of the present section, the visible one last.
  List<_Entry> get _views => _piles[_section]!;
  _Entry get _top => _views.last;
  _Dock get _dock => _docks[_section]!;

  bool get _following => ModelScope.read(context).follower?.journey != null;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) {
      // While a journey is followed the app lives on in the background: no frames, no work.
      if (!mounted || !SchedulerBinding.instance.framesEnabled) return;
      if (ModelScope.read(context).follower != null) setState(() {});
      unawaited(_refresh());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ModelScope.of(context).isIdle = () =>
        mounted &&
        SchedulerBinding.instance.framesEnabled &&
        _section == Section.map &&
        _views.length == 1 &&
        (ModalRoute.of(context)?.isCurrent ?? true);
    // The end of a journey takes its ribbon away, wherever that came from.
    final trips = _piles[Section.trips]!, at = trips.indexWhere((e) => e.view is FollowedView);
    if (at > 0 && !_following) {
      trips.removeRange(at, trips.length);
      _settle(trips.last.height, trips.last.scroll ?? 0, section: Section.trips);
    }
    unawaited(_refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _change.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_section == Section.route) return;
    // What changed meanwhile must not get lost.
    if (_asking) {
      _again = true;
      return;
    }
    _asking = true;
    try {
      do {
        _again = false;
        final m = ModelScope.read(context), trips = m.store.trips, next = await m.nextOfSaved();
        if (!mounted) return;
        nextRides.value = {for (final (i, t) in trips.indexed) t: next[i]};
      } while (_again);
    } finally {
      _asking = false;
    }
  }

  // Going from view to view ---------------------------------------------------------------

  void push(View view) {
    _keep();
    setState(() => _views.add(_Entry(view)));
    _settle(null, 0);
  }

  /// Shows what was chosen on the map. What was chosen before stays below, for the way back.
  void pick(View view) {
    _keep();
    setState(() {
      _views.add(_Entry(view, picked: true));
      // Nobody goes back that far, and every view costs a little.
      final picked = [
        for (final e in _views)
          if (e.picked) e,
      ];
      if (picked.length > _choices) _views.remove(picked.first);
    });
    _settle(null, 0);
  }

  static const _choices = 12;

  /// Puts [view] in place of the one on top.
  void replace(View view) {
    setState(() => _views.last = _Entry(view));
    _settle(null, 0);
  }

  /// The arrow in the app: to what was open before, and to its place on the map.
  void back() {
    if (_views.length == 1) return go(Section.values.first);
    setState(_views.removeLast);
    // The map may have been moved on in search of what was chosen next.
    _top.aimed = null;
    _restore();
  }

  /// The back button of the phone. It lets go of what was chosen on the map, all at once, and the map
  /// stays where it is. Other views it closes one by one. At the very start it takes two to leave.
  void _phoneBack() {
    if (_top.picked) {
      setState(() => _views.removeRange(_views.lastIndexWhere((e) => !e.picked) + 1, _views.length));
      return _restore(move: false);
    }
    if (_views.length > 1 || _section != Section.values.first) return back();
    final last = _leaving;
    _leaving = exactNow();
    if (last != null && _leaving! - last < _twice.inMilliseconds / 1000) return unawaited(SystemNavigator.pop());
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Нажмите «Назад» ещё раз, чтобы выйти'), duration: _twice));
  }

  static const _twice = Duration(milliseconds: 2500);
  double? _leaving;

  /// Shows another section as it was left, over the map where it is now. The present one again
  /// leads back to its start.
  void go(Section section) {
    if (section != _section) {
      // The trips start with their list: the journey under way is a card in it.
      final trips = _piles[Section.trips]!, at = trips.indexWhere((e) => e.view is FollowedView);
      if (section == Section.trips && at > 0) {
        trips.removeRange(at, trips.length);
        _settle(trips.last.height, trips.last.scroll ?? 0, section: Section.trips, jump: true);
      }
      return _switch(section, keep: true);
    }
    if (_views.length == 1) return _settle(null, 0);
    setState(() => _views.removeRange(1, _views.length));
    _restore(move: false);
  }

  /// The panel of a section is as it was left, and the map stays where it is.
  void _switch(Section section, {required bool keep}) {
    if (keep) _keep();
    setState(() => _enter(section));
    unawaited(_refresh());
  }

  /// Puts [section] on the screen.
  void _enter(Section section) {
    if (section == _section) return;
    final edge = _edge;
    _arrive();
    _edgeBefore = edge;
    _before = _section;
    _section = section;
    _change.value = 0;
    final above = _above;
    // The first picture takes the longest: nothing moves before it is there.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _before == null) return;
      unawaited(_change.forward());
      // The new panel may stand at another height only now.
      if (_above != above) setState(() {});
    });
  }

  /// The old section is out of sight.
  void _arrive() {
    if (_before case final s?) _stow(s);
    _before = null;
  }

  /// Looks for a way in the section that is made for it. Without a goal it asks for one.
  void plan(PlaceRef? from, PlaceRef? to) {
    _keep();
    final moved = _section != Section.route;
    _piles[Section.route]!
      ..removeRange(1, _piles[Section.route]!.length)
      ..add(_Entry(WaysView(from, to)));
    setState(() => _enter(Section.route));
    _settle(null, 0, jump: moved);
  }

  /// Follows a journey and shows it where it lives from now on.
  Future<void> follow(Journey journey, PlaceRef from, PlaceRef to, {TripBook? book, int? aboard}) async {
    final m = ModelScope.read(context);
    await m.follow(journey, from, to, book: book);
    if (aboard != null) await m.say(aboard: aboard);
    if (!mounted || !_following) return;
    // What led here is done: the ways stay, the map goes back to its start and shows the route.
    final ways = _piles[Section.route]!, at = ways.indexWhere((e) => e.view is JourneyView);
    if (at > 0) ways.removeRange(at, ways.length);
    for (final s in [Section.map, Section.trips]) {
      _piles[s]!.removeRange(1, _piles[s]!.length);
    }
    _piles[Section.trips]!.add(_Entry(const FollowedView()));
    final moved = _section != Section.trips;
    _switch(Section.trips, keep: false);
    _settle(null, 0, jump: moved);
  }

  /// Leads to the journey under way.
  void toFollowed() {
    if (!_following) return;
    if (_top.view is! FollowedView) _keep();
    final trips = _piles[Section.trips]!, at = trips.indexWhere((e) => e.view is FollowedView);
    final had = trips.length;
    trips.removeRange(at > 0 ? at + 1 : 1, trips.length);
    if (at < 1) trips.add(_Entry(const FollowedView()));
    final moved = _section != Section.trips, changed = at < 1 || trips.length != had;
    _switch(Section.trips, keep: false);
    if (changed) _settle(at < 1 ? null : trips.last.height, trips.last.scroll ?? 0, jump: moved);
  }

  void _keep() {
    if (_section == Section.map) _tripSeen = true;
    _top
      // The lowest height may be another one next time, and the map starts with its stations out of sight.
      ..height = _top.view is MapView || _dock.isLow && _top.fold == null ? null : _dock.extent.value
      ..scroll = _dock.scroll?.hasClients ?? false ? _dock.scroll!.offset : 0
      ..camera = _map.camera;
  }

  /// Sets the panel of the section that is left the way it is to be found again. The map starts
  /// with its stations out of sight.
  void _stow(Section section) {
    final d = _docks[section]!, top = _piles[section]!.last;
    if (!d.sheet.isAttached || !(top.view is MapView || d.isLow && top.fold == null)) return;
    d.sheet.jumpTo(_heightOf(top.view, d).clamp(d.line, Shell.full));
    if (d.scroll?.hasClients ?? false) d.scroll!.jumpTo(0);
  }

  void _restore({bool move = true}) {
    if (!mounted) return;
    final e = _top;
    _settle(e.height, e.scroll ?? 0);
    if (!move) return;
    if (e.camera case final c?) _map.move(c.center, c.zoom);
    _aim(e);
  }

  /// A touch of the handle does what pulling it does.
  void _toggle() => _settle(_dock.isLow ? math.max(Shell.half, _heightOf(_top.view)) : _dock.line, 0);

  /// The panel on the screen is as low as it goes.
  bool get isLow => _dock.isLow;

  /// Shows what is below the fold again.
  void unfold(BuildContext context) {
    if (_entryOf(context) == _top && _dock.isLow) _settle(null, 0);
  }

  /// A panel says how much of it stays when it is pulled down: everything below that is cut off.
  void foldAt(BuildContext context, double height) {
    final entry = _entryOf(context);
    if (entry == null || entry.fold == height) return;
    setState(() => entry.fold = height);
  }

  double _heightOf(View view, [_Dock? dock]) => view.height == Shell.line ? (dock ?? _dock).line : view.height;

  /// Null is the height at which the view on top opens. A panel that is not seen is there at once,
  /// and so is one with [jump].
  void _settle(double? height, double scroll, {Section? section, bool jump = false}) {
    final of = section ?? _section;
    // A touch alone draws no frame.
    SchedulerBinding.instance
      ..scheduleFrame()
      ..addPostFrameCallback((_) {
        final d = _docks[of]!;
        if (!mounted || !d.sheet.isAttached) return;
        // Another lowest height moves the panel without a word.
        d.extent.value = d.sheet.size;
        final to = (height ?? _heightOf(_piles[of]!.last.view, d)).clamp(d.line, Shell.full);
        if (jump || of != _section) {
          d.sheet.jumpTo(to);
        } else {
          unawaited(d.sheet.animateTo(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOut));
        }
        if (d.scroll?.hasClients ?? false) d.scroll!.jumpTo(scroll.clamp(0, d.scroll!.position.maxScrollExtent));
      });
  }

  /// Moves the map to what [e] shows, once: then it belongs to the traveller again.
  void _aim(_Entry e) {
    final show = e.show.value, target = show.target;
    if (e != _top || target == null || target == e.aimed) return;
    e.aimed = target;
    final size = _map.camera.nonRotatedSize;
    final above = MediaQuery.paddingOf(context).top, below = size.height * _heightOf(e.view);
    if (show.station case final p?) {
      final zoom = _map.camera.zoom < 15 ? 15.0 : _map.camera.zoom;
      // The middle of what the panel leaves free.
      _map.move(LatLng(p.lat, p.lon), zoom, offset: Offset(0, (above - below) / 2));
      return;
    }
    final points = show.points(ModelScope.read(context));
    if (points.isEmpty) return;
    final room = size.height - below - above, edge = room > 260 ? 66.0 : 34.0;
    _map.fitCamera(
      CameraFit.coordinates(
        coordinates: points,
        maxZoom: 15.5,
        padding: EdgeInsets.fromLTRB(56, above + edge, 56, below + 44),
      ),
    );
  }

  // What the panels say -------------------------------------------------------------------

  static _Entry? _entryOf(BuildContext context) => context.findAncestorWidgetOfExactType<_Slot>()?.entry;

  /// Whether the panel of [context] is the one that is seen now. Only then it has to work.
  bool isTop(BuildContext context) => _entryOf(context) == _top && SchedulerBinding.instance.framesEnabled;

  /// Whether the panel of [context] is the start of its section: there is no way back from it.
  bool isRoot(BuildContext context) {
    final entry = _entryOf(context);
    return _piles.values.any((pile) => pile.first == entry);
  }

  /// A panel says what the map should show and what stays at the bottom. It may be called
  /// while building: it takes effect after the frame.
  void present(BuildContext context, {MapShow? map, Widget? footer}) {
    final entry = _entryOf(context);
    if (entry == null) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      entry.footer.value = footer;
      if (map == null) return;
      entry.show.value = map;
      _aim(entry);
    });
  }

  /// Shows the panel of [context] from its beginning, when something new stands there.
  void toTop(BuildContext context) {
    if (isTop(context)) _settle(math.max(_dock.extent.value, Shell.half), 0);
  }

  void say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// The present place, or null after saying why there is none.
  Future<PlaceRef?> here() async {
    final p = await ModelScope.read(context).locateMe();
    if (p == null && mounted) say('Телефон не сообщил место. Проверьте разрешение и GPS.');
    return p;
  }

  Future<void> _whereAmI() async {
    final p = await here();
    if (p == null || !mounted) return;
    final zoom = _map.camera.zoom < 15 ? 15.0 : _map.camera.zoom, size = _map.camera.nonRotatedSize;
    _map.move(LatLng(p.lat, p.lon), zoom, offset: Offset(0, -size.height * _dock.extent.value / 2));
  }

  void _layers() => unawaited(openSheet(context, const LayersSheet()));

  void _express() {
    final m = ModelScope.read(context), on = !m.store.mapBoards;
    m.setMapBoards(on);
    // The boards need room.
    if (on && _top.view is MapView && _dock.extent.value > _dock.line + .02) _settle(_dock.line, 0);
  }

  // The bar over the menu -----------------------------------------------------------------

  /// The next step of the journey, wherever its ribbon is not seen. Without a journey the
  /// nearest trip of those that are made often, as long as the map is on the screen.
  Widget? _bar(BuildContext context, Section section) {
    final m = ModelScope.of(context), top = _piles[section]!.last;
    if (m.follower case final f?) {
      if (top.view is FollowedView || top.view is HomeView && m.status != null) return null;
      return JourneyBar(m.status, onTap: f.journey == null ? m.stopFollowing : toFollowed);
    }
    if (section != Section.map || top.view is RunView || top.view is FarRunView) return null;
    final mode = m.store.tripBar;
    if (mode == TripBarMode.never || mode == _tripClosed || mode == TripBarMode.once && _tripSeen) return null;
    if (!m.store.trips.any((t) => m.covers(t.from, t.to))) return null;
    return TripBar(onTap: (t) => plan(t.from, t.to), onClose: () => setState(() => _tripClosed = mode));
  }

  double _barHeight(BuildContext context, Widget? bar) => switch (bar) {
    null => 0,
    TripBar() => TripBar.height,
    _ => JourneyBar.heightOf(context),
  };

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context);
    return _ShellScope(
      this,
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (did, _) {
          if (!did) _phoneBack();
        },
        child: AnnotatedRegion(
          value: SystemUiOverlayStyle.dark.copyWith(statusBarColor: Colors.transparent),
          child: Scaffold(
            resizeToAvoidBottomInset: false,
            bottomNavigationBar: NavigationBar(
              height: 64,
              backgroundColor: Colors.white,
              indicatorColor: Hue.tint,
              selectedIndex: _section.index,
              onDestinationSelected: (i) => go(Section.values[i]),
              destinations: [
                for (final s in Section.values)
                  NavigationDestination(
                    icon: _icon(s, Icon(s.icon), m.follower != null),
                    selectedIcon: _icon(s, Icon(s.iconOn, color: Hue.accent), m.follower != null),
                    label: s.title,
                  ),
              ],
            ),
            body: LayoutBuilder(builder: (context, box) => _body(context, box.maxHeight)),
          ),
        ),
      ),
    );
  }

  /// A dot tells where the journey under way is.
  static Widget _icon(Section s, Widget icon, bool following) =>
      s == Section.trips && following ? Badge(backgroundColor: Hue.accent, smallSize: 9, child: icon) : icon;

  /// The lowest height depends on the bar, and on what the panel wants to keep in sight.
  void _findLine(BuildContext context, Section section, double height) {
    final d = _docks[section]!, top = _piles[section]!.last;
    final bar = _barHeight(context, _bar(context, section));
    final line = (((top.fold ?? MapPanel.height) + bar) / height).clamp(.1, .58);
    if ((line - d.line).abs() > .001) {
      final low = (top.view is MapView || top == d.lined) && d.isLow, starts = !d.sheet.isAttached;
      d.line = line;
      if (low) {
        _settle(line, 0, section: section);
        // The panel says nothing by itself when it only starts at another height.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && (starts || d.extent.value < line)) d.extent.value = line;
        });
      }
    }
    d.lined = top;
  }

  Widget _body(BuildContext context, double height) {
    final m = ModelScope.of(context), top = _top, safe = MediaQuery.paddingOf(context).top;
    final bar = _bar(context, _section), barHeight = _barHeight(context, bar);
    for (final s in Section.values) {
      _findLine(context, s, height);
    }
    return Stack(
      children: [
        Positioned.fill(
          child: ValueListenableBuilder(
            valueListenable: top.show,
            builder: (context, show, _) => TransitMap(
              controller: _map,
              show: show,
              covered: top.view.full ? Shell.half : _heightOf(top.view),
              boards: m.store.mapBoards && !show.alone && !top.view.full,
              idle: () => _dock.extent.value > .9,
              busy: () => _before != null,
              resting: () => _top.view is MapView,
              onStop: (p) {
                if (top.view case StationView(:final place) when place == p) return;
                // A point of the traveller's own is no stop: one can only go there.
                p.isPoint ? plan(null, p) : pick(StationView(p));
              },
              onVehicle: (r) {
                if (top.view case RunView(:final run) || FarRunView(run: final run?) when run == r) return;
                if (top.show.value.trip(r) case final t?) return push(FarRunView(t.id, t.line, run: r));
                final far = m.beyond?.find(r);
                if (far == null && Beyond.isFar(r)) return;
                pick(far == null ? RunView(r) : FarRunView(far.trip, far.line, run: r));
              },
            ),
          ),
        ),
        // Names on the map must not mix with the clock of the phone.
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height: safe,
          child: const ColoredBox(color: Color(0xE6FFFFFF)),
        ),
        _whileMapSeen(
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    // A panel with a way back of its own has nothing to say up there.
                    child: Stack(
                      children: [
                        Fade(
                          shown: !top.view.ownBack && _views.length > 1,
                          child: RoundButton(icon: Icons.arrow_back, label: 'Назад', onTap: back),
                        ),
                        Fade(
                          shown: !top.view.ownBack && _views.length == 1,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const AgePill(),
                              if (m.isEnding) ...[const SizedBox(height: 8), const EndingPill()],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    children: [
                      RoundButton(icon: Icons.layers_outlined, label: 'Слои карты', onTap: _layers),
                      const SizedBox(height: 8),
                      RoundButton(icon: Icons.my_location, label: 'Где я', onTap: _whereAmI),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
        ListenableBuilder(
          listenable: _moves,
          builder: (context, child) => Positioned(
            left: 14,
            bottom: _edge * height + 14,
            child: Fade(shown: (top.view is MapView || top.view is StationView) && _edge <= .72, child: child!),
          ),
          child: ExpressPill(on: m.store.mapBoards, onTap: _express),
        ),
        for (final s in [...Section.values.where((s) => s != _above), _above])
          Offstage(
            key: ValueKey(s),
            offstage: s != _section && s != _before,
            child: TickerMode(
              enabled: s == _section,
              child: ExcludeSemantics(
                excluding: s != _section,
                child: IgnorePointer(
                  ignoring: s != _section,
                  child: ListenableBuilder(
                    listenable: _moves,
                    builder: (context, child) => Transform.translate(
                      offset: Offset(0, _before == null ? 0 : (_docks[s]!.extent.value - _edge) * height),
                      child: Opacity(opacity: s == _above ? _seen(s) : 1, child: child),
                    ),
                    child: RepaintBoundary(
                      child: NotificationListener<DraggableScrollableNotification>(
                        onNotification: (n) {
                          _docks[s]!.extent.value = n.extent;
                          return false;
                        },
                        child: _panels(s, _barHeight(context, _bar(context, s))),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder(
                valueListenable: top.footer,
                builder: (_, footer, _) => footer == null
                    ? const SizedBox.shrink()
                    : FadeTransition(
                        opacity: _changed,
                        child: Container(
                          width: double.infinity,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            border: Border(top: BorderSide(color: Hue.line)),
                          ),
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                          child: footer,
                        ),
                      ),
              ),
              if (bar != null) SizedBox(height: barHeight, child: bar),
            ],
          ),
        ),
      ],
    );
  }

  /// The buttons on the map go when the panel is over it, as in a full one that is pulled up.
  Widget _whileMapSeen({required Widget child}) => ListenableBuilder(
    listenable: _moves,
    builder: (context, child) => Fade(shown: _edge <= .72 && !(_top.view.full && _top.fold == null), child: child!),
    child: child,
  );

  Widget _panels(Section section, double barHeight) => DraggableScrollableSheet(
    controller: _docks[section]!.sheet,
    // It stands at the height of its start before it is seen for the first time.
    initialChildSize: section.root.height == Shell.line ? _docks[section]!.line : section.root.height,
    minChildSize: _docks[section]!.line,
    maxChildSize: Shell.full,
    snap: true,
    snapSizes: const [Shell.half],
    builder: (context, scroll) {
      _docks[section]!.scroll = scroll;
      return Material(
        color: Colors.white,
        elevation: 10,
        shadowColor: const Color(0x66142628),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
        clipBehavior: Clip.antiAlias,
        // Not a list that builds only what is seen: the hidden panels have to stay alive.
        child: SingleChildScrollView(
          controller: scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          child: _sliding(
            section,
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(
                  button: true,
                  label: 'Развернуть или свернуть панель',
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _toggle,
                    child: Center(
                      child: Container(
                        key: Shell.handle,
                        width: 40,
                        height: 4,
                        margin: const EdgeInsets.only(top: 10, bottom: 12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFC3CFD1),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                  ),
                ),
                // The views below stay as they were, so that the way back changes nothing.
                for (final e in _piles[section]!)
                  _Slot(
                    e,
                    key: e.key,
                    child: Offstage(
                      offstage: e != _piles[section]!.last,
                      child: TickerMode(
                        enabled: e == _piles[section]!.last,
                        child: ValueListenableBuilder(
                          valueListenable: e.footer,
                          builder: (context, footer, child) => Padding(
                            padding: EdgeInsets.fromLTRB(
                              16,
                              0,
                              16,
                              e.view is MapView
                                  ? barHeight
                                  : barHeight + 24 + (footer == null ? 0 : Shell.footerOf(context)),
                            ),
                            child: child,
                          ),
                          child: e.panel,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    },
  );

  /// What stands in a panel comes a little from the side on which its section is in the menu.
  Widget _sliding(Section section, Widget child) => AnimatedBuilder(
    animation: _change,
    builder: (context, child) {
      final from = _before, t = _changed.value;
      final way = from == null ? 0 : (_section.index - from.index).sign * _slide;
      return Transform.translate(
        offset: Offset(section == _section ? way * (1 - t) : -way * t, 0),
        child: Opacity(opacity: section == _above ? 1 : _seen(section), child: child),
      );
    },
    child: RepaintBoundary(child: child),
  );

  static const _slide = 32.0;
}

/// Tells a panel which place in the pile it has.
class _Slot extends StatelessWidget {
  const _Slot(this.entry, {required this.child, super.key});

  final _Entry entry;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
