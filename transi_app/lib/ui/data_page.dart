import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/app_model.dart';
import '../logic/cells.dart';
import '../logic/packs.dart';
import '../logic/squares.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

/// The regions on the phone and those that can be downloaded.
class DataPage extends StatefulWidget {
  const DataPage({super.key});

  @override
  State<DataPage> createState() => _DataPageState();
}

class _DataPageState extends State<DataPage> {
  List<RegionInfo> _here = const [];
  bool _asking = true, _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
  }

  Future<void> _ask() async {
    final m = ModelScope.read(context);
    setState(() => _asking = true);
    final here = await m.packs.all();
    if (!mounted) return;
    setState(() => _here = here);
    final found = await m.askCatalog();
    if (!mounted) return;
    setState(() {
      _asking = false;
      _failed = found == null;
    });
  }

  Future<void> _download(RegionInfo r) async {
    final m = ModelScope.read(context), done = await m.install(r);
    if (!mounted) return;
    if (!done) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Не удалось загрузить. Попробуйте ещё.')));
      return;
    }
    final here = await m.packs.all();
    if (mounted) setState(() => _here = here);
  }

  Future<void> _open(String id) async {
    final m = ModelScope.read(context);
    if (m.follower != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Сначала закончите слежение за поездкой.')));
      return;
    }
    Navigator.of(context).popUntil((r) => r.isFirst);
    await m.openRegion(id);
  }

  Future<void> _remove(RegionInfo r) async {
    final m = ModelScope.read(context)..packs.remove(r.id);
    final here = await m.packs.all();
    if (mounted) setState(() => _here = here);
  }

  static String _day(String day) {
    final d = DateTime.parse('${day}T12:00:00Z');
    return dayText(d.millisecondsSinceEpoch ~/ 1000, 0);
  }

  static String _size(int bytes) => bytes < 1 << 20
      ? '${(bytes / 1024).round()} КБ'
      : '${(bytes / 1048576).toStringAsFixed(1).replaceAll('.', ',')} МБ';

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), text = Theme.of(context).textTheme, catalog = m.catalog ?? const [];
    final own = m.info, next = m.packs.waiting(own.id);
    final newer = next == null ? catalog.where((r) => r.id == own.id && r.isNewerThan(own)).firstOrNull : null;
    final here = {for (final r in _here) r.id: r};
    final others = [
      ...catalog,
      for (final r in _here)
        if (!catalog.any((c) => c.id == r.id)) r,
    ].where((r) => r.id != own.id);
    return Scaffold(
      appBar: AppBar(title: const Text('Регионы и расписание')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
        children: [
          Text(own.name, style: text.titleMedium),
          const SizedBox(height: 4),
          Text('Расписание до ${_day(own.until)}.'),
          const SizedBox(height: 8),
          if (next != null) ...[
            Text('Новое расписание до ${_day(next.until)} уже загружено и включится при следующем запуске.'),
            const SizedBox(height: 8),
            FilledButton(onPressed: () => _open(own.id), child: const Text('Включить сейчас')),
          ] else if (newer != null)
            _Download(newer, m, 'Обновить до ${_day(newer.until)}', _download)
          else
            Text(
              _asking
                  ? 'Проверяю, есть ли новое расписание'
                  : (_failed ? 'Источник данных не отвечает.' : 'Новее пока ничего нет.'),
              style: text.bodySmall,
            ),
          if (m.squares case final squares?) ...[
            const Divider(height: 32),
            Text('Места, которые вы смотрели', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Карта работает в любом городе. Пока вы её листаете, улицы и остановки докачиваются и остаются на '
              'телефоне. В Баден-Вюртемберге так же остаётся расписание, и всё работает без интернета. '
              'В других местах транспорт, табло и маршруты приходят из интернета, их расписание добавится без новой '
              'версии приложения. Когда вы следите за поездкой, она и запасные варианты заранее сохраняются на '
              'телефоне. Давно не открытые места удаляются, когда карта '
              'займёт ${MapSquares.limit >> 20} МБ, а расписание ${CellStore.limit >> 20} МБ.',
              style: text.bodySmall,
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Карта ${_size(squares.size + (m.beyond?.size ?? 0))}, расписание ${_size(m.cells?.size ?? 0)}',
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() {
                    squares.clear();
                    m.beyond?.clear();
                    m.cells?.clear();
                  }),
                  child: const Text('Очистить'),
                ),
              ],
            ),
          ],
          const Divider(height: 32),
          Text('Другие регионы', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Переключать их не нужно: соседние места подгружаются сами. Здесь регион можно загрузить целиком заранее '
            'и начинать с него.',
            style: text.bodySmall,
          ),
          const SizedBox(height: 6),
          if (others.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Text(_asking ? 'Загружаю список' : 'Список регионов недоступен.', style: text.bodySmall),
            ),
          for (final r in others)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w500)),
                        Text(
                          here[r.id] == null
                              ? 'до ${_day(r.until)}, ${_size(r.size)}'
                              : 'на телефоне, до ${_day(here[r.id]!.until)}',
                          style: text.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (here[r.id] == null || r.isNewerThan(here[r.id]!))
                    _Download(r, m, here[r.id] == null ? 'Загрузить' : 'Обновить', _download),
                  if (here[r.id] != null) ...[
                    if (r.id != Packs.builtIn)
                      IconButton(
                        tooltip: 'Удалить с телефона',
                        icon: const Icon(Icons.delete_outline, color: Hue.soft),
                        onPressed: () => _remove(r),
                      ),
                    FilledButton(onPressed: () => _open(r.id), child: const Text('Открыть')),
                  ],
                ],
              ),
            ),
          if (_failed)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(onPressed: _ask, child: const Text('Проверить снова')),
            ),
        ],
      ),
    );
  }
}

/// A button that turns into its own progress.
class _Download extends StatelessWidget {
  const _Download(this.region, this.model, this.title, this.onTap);

  final RegionInfo region;
  final AppModel model;
  final String title;
  final ValueChanged<RegionInfo> onTap;

  @override
  Widget build(BuildContext context) => switch (model.downloading) {
    (final id, final share) when id == region.id => SizedBox(
      width: 110,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LinearProgressIndicator(value: share == 0 ? null : share),
          const SizedBox(height: 4),
          Text('${(share * 100).round()} %', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    ),
    final other => OutlinedButton(onPressed: other == null ? () => onTap(region) : null, child: Text(title)),
  };
}
