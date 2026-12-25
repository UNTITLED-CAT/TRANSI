import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:transit_core/transit_core.dart';

import '../logic/app_model.dart';
import '../logic/data.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

/// Chooses a stop. Misspelt, shortened and Cyrillic names are found too, without internet.
class PickerPage extends StatefulWidget {
  const PickerPage({required this.hint, this.here = true, super.key});

  /// What is looked for, as "Куда: остановка".
  final String hint;

  /// Offer the present place too.
  final bool here;

  @override
  State<PickerPage> createState() => _PickerPageState();
}

class _PickerPageState extends State<PickerPage> {
  final _text = TextEditingController();
  List<Place> _found = const [];
  int _asked = 0;
  bool _locating = false;

  /// Stops beyond the region, once the internet was asked for them. Empty after an answer
  /// without any, or null.
  List<PlaceRef>? _far;
  bool _asking = false, _silent = false;
  Timer? _wait;

  @override
  void dispose() {
    _wait?.cancel();
    _text.dispose();
    super.dispose();
  }

  Future<void> _search(String text) async {
    final mine = ++_asked;
    final found = text.trim().isEmpty ? const <Place>[] : await ModelScope.of(context).places(text);
    if (!mounted || mine != _asked) return;
    setState(() {
      _found = found;
      _far = null;
      _asking = _silent = false;
    });
    // What the phone does not know is looked for online, when the typing pauses.
    _wait?.cancel();
    if (found.isEmpty && text.trim().length > 2) _wait = Timer(const Duration(milliseconds: 600), _searchFar);
  }

  Future<void> _searchFar() async {
    final mine = _asked, m = ModelScope.read(context);
    setState(() => _asking = true);
    final far = await m.farPlaces(_text.text.trim());
    if (!mounted || mine != _asked) return;
    setState(() {
      _far = far == null
          ? null
          : [
              for (final p in far)
                if (!_found.any((f) => distance(f.lat, f.lon, p.lat, p.lon) < 300)) p,
            ];
      _asking = false;
      _silent = far == null;
    });
  }

  void _choose(PlaceRef p) {
    ModelScope.of(context).visited(p);
    Navigator.pop(context, p);
  }

  Future<void> _here() async {
    setState(() => _locating = true);
    final p = await ModelScope.of(context).locateMe();
    if (!mounted) return;
    if (p != null) return Navigator.pop(context, p);
    setState(() => _locating = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Телефон не сообщил место. Проверьте разрешение и GPS.')));
  }

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), typed = _text.text.trim().isNotEmpty;
    final known = {
      ...m.store.recent,
      for (final t in m.store.trips) ...[t.from, t.to],
    }.where((p) => !m.isStarred(p));
    // The traveller's own names count while typing too: any word of them, spelt roughly.
    final asked = fold(_text.text);
    bool meant(PlaceRef p) => asked.isNotEmpty && ' ${fold(m.labelOf(p) ?? p.name)}'.contains(' $asked');
    final own = typed ? m.namedPlaces.where(meant).toList() : const <PlaceRef>[];
    bool isOwn(Place p) => own.any((o) => m.named(o) == m.named(PlaceRef.of(p)));
    final found = [..._found.where((p) => !isOwn(p))];
    return Scaffold(
      appBar: AppBar(
        title: Padding(
          padding: const EdgeInsets.only(right: 12),
          child: TextField(
            controller: _text,
            autofocus: true,
            autocorrect: false,
            textInputAction: TextInputAction.search,
            onChanged: (t) {
              setState(() {});
              unawaited(_search(t));
            },
            onSubmitted: (_) {
              final m = ModelScope.read(context), asked = fold(_text.text);
              // A name of the traveller's own comes first, as on the screen.
              final own = asked.isEmpty
                  ? null
                  : m.namedPlaces.where((p) => ' ${fold(m.labelOf(p) ?? p.name)}'.contains(' $asked')).firstOrNull;
              if (own != null) {
                _choose(own);
              } else if (_found.isNotEmpty) {
                _choose(PlaceRef.of(_found.first));
              } else if (_far case [final first, ...]) {
                _choose(first);
              }
            },
            decoration: InputDecoration(
              hintText: widget.hint,
              border: InputBorder.none,
              suffixIcon: typed
                  ? IconButton(
                      tooltip: 'Стереть',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _text.clear();
                        unawaited(_search(''));
                        setState(() {});
                      },
                    )
                  : null,
            ),
          ),
        ),
      ),
      body: ListView(
        children: [
          for (final p in own) _star(m, p),
          if (!typed) ...[
            if (widget.here)
              ListTile(
                leading: _locating
                    ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : const Icon(Icons.my_location, color: Hue.accent),
                title: const Text('Моё место'),
                onTap: _locating ? null : _here,
              ),
            for (final p in m.store.stations) _star(m, p),
            for (final p in known)
              ListTile(
                leading: const Icon(Icons.history, color: Hue.soft),
                title: Text(m.labelOf(p) ?? p.name),
                onTap: () => _choose(p),
              ),
          ] else if (_found.isEmpty && own.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text('В регионе «${m.info.name}» такой остановки нет.'),
            ),
          for (final (i, p) in found.indexed) ...[
            // What is below that is seldom meant.
            if (i == 5) ..._beyond(m),
            ListTile(
              title: Text(m.labelOf(PlaceRef.of(p)) ?? p.name),
              subtitle: Text(
                [if (m.labelOf(PlaceRef.of(p)) != null) p.name, _about(m, p)].join(', '),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              onTap: () => _choose(PlaceRef.of(p)),
            ),
          ],
          if (typed && found.length <= 5) ..._beyond(m),
        ],
      ),
    );
  }

  /// A place with a star or with a name of the traveller's own.
  Widget _star(AppModel m, PlaceRef p) => ListTile(
    leading: Icon(m.isStarred(p) ? Icons.star : Icons.edit_outlined, color: Hue.accent),
    title: Text(m.labelOf(p) ?? p.name),
    subtitle: m.labelOf(p) == null || p.isPoint ? null : Text(p.name, style: Theme.of(context).textTheme.bodySmall),
    onTap: () => _choose(p),
  );

  /// Stops of the whole country, below those of the region.
  List<Widget> _beyond(AppModel m) {
    final small = Theme.of(context).textTheme.bodySmall;
    if (_far case final far?) {
      return [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Text(
            far.isEmpty ? 'В других местах тоже ничего не нашлось' : 'Другие места, через интернет',
            style: small,
          ),
        ),
        for (final p in far)
          ListTile(
            leading: const Icon(Icons.public, color: Hue.soft),
            title: Text(p.name),
            onTap: () => _choose(p),
          ),
      ];
    }
    return [
      ListTile(
        leading: _asking
            ? const SizedBox.square(dimension: 24, child: CircularProgressIndicator(strokeWidth: 2.5))
            : const Icon(Icons.public, color: Hue.accent),
        title: const Text('Искать по всей Германии'),
        subtitle: Text(
          !m.online.allowed
              ? 'Нужен интернет, а у вас включён режим «Только расписание»'
              : (_silent ? 'Интернет не ответил, попробуйте ещё' : 'Через интернет, 1–2 КБ'),
          style: small,
        ),
        onTap: _asking || !m.online.allowed ? null : _searchFar,
      ),
    ];
  }

  /// What leaves there. Beyond the region also where it is: many towns have a "Rathaus".
  static String _about(AppModel m, Place p) {
    final main = m.info.hasAll(p.lat, p.lon) ? null : m.index.mainStation(p);
    return [
      _kinds(m.table, p),
      if (main case (final station, final far)) '${kilometres(far)} от ${station.name}',
    ].join(', ');
  }

  static String _kinds(Timetable table, Place p) {
    final modes = {
      for (final s in p.stops)
        for (final (pattern, _) in table.calls[s]) table.patterns[pattern].line.mode,
    }.toList()..sort((a, b) => a.index - b.index);
    return modes.map(modeName).join(', ');
  }
}
