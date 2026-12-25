import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'logic/app_model.dart';
import 'logic/beyond.dart';
import 'logic/cells.dart';
import 'logic/data.dart';
import 'logic/engine.dart';
import 'logic/online.dart';
import 'logic/packs.dart';
import 'logic/service.dart';
import 'logic/squares.dart';
import 'ui/parts.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';
import 'ui/welcome_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final service = Platform.isAndroid ? AndroidFollowService() : FollowService();
  final (packs, store) = await (Packs.open(), Store.open()).wait;
  runApp(TransiApp((reopen) => _open(packs, store, service, reopen)));
}

/// Reads the region that the store names.
Future<AppModel> _open(Packs packs, Store store, FollowService service, Future<void> Function() reopen) async {
  final region = await packs.load(store.region, update: store.followed == null);
  // All of it beside the screen, and at the same time: a phone has several cores.
  final streetsSoon = RegionData.streets(region.streets);
  // Only a journey under way can need more than the region.
  final alone = store.followed == null ? IsolateEngine.start(region.pack, region.shapes) : null;
  var (data, index) = await RegionData.open(region.pack, region.shapes);
  final cells = await CellStore.open(data.table.source);
  final joined = await cells.following(store.followed, region.info, data.table);
  if (joined.isNotEmpty) (data, index) = await RegionData.open(region.pack, region.shapes, joined);
  final (engine, streets) = await (alone ?? IsolateEngine.start(region.pack, region.shapes, joined), streetsSoon).wait;
  final online = Online();
  return AppModel(
    data,
    engine,
    store,
    online,
    service,
    info: region.info,
    packs: packs,
    streets: streets,
    squares: await MapSquares.open(streets),
    cells: cells,
    beyond: await Beyond.open(online),
    base: (pack: region.pack, shapes: region.shapes),
    joined: joined,
    index: index,
    reopen: reopen,
  );
}

class TransiApp extends StatefulWidget {
  const TransiApp(this.open, {super.key});

  /// Makes what the screens show. It is asked again when the traveller goes to another region.
  final FutureOr<AppModel> Function(Future<void> Function() reopen) open;

  @override
  State<TransiApp> createState() => _TransiAppState();
}

class _TransiAppState extends State<TransiApp> {
  late final AppLifecycleListener _life;
  AppModel? _model;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onShow: () => unawaited(_model?.resume()), onHide: () => _model?.pause());
    final first = widget.open(_reopen);
    first is AppModel ? _show(first) : unawaited(first.then((m) => setState(() => _show(m))));
  }

  void _show(AppModel m) {
    _model = m;
    unawaited(m.resume());
  }

  Future<void> _reopen() async {
    final old = _model;
    // Two regions at once would be a lot of memory: first the old one goes.
    setState(() => _model = null);
    await WidgetsBinding.instance.endOfFrame;
    old?.dispose();
    final next = await widget.open(_reopen);
    if (mounted) setState(() => _show(next));
  }

  @override
  void dispose() {
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = _model;
    if (m == null) return const ColoredBox(color: Hue.land);
    return ModelScope(
      key: ObjectKey(m),
      model: m,
      child: MaterialApp(
        title: 'Transi',
        debugShowCheckedModeBanner: false,
        theme: transiTheme(),
        locale: const Locale('ru'),
        supportedLocales: const [Locale('ru')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: ListenableBuilder(listenable: m, builder: (_, _) => m.store.isNew ? const WelcomePage() : const Shell()),
      ),
    );
  }
}
