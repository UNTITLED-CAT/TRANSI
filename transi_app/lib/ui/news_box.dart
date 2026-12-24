import 'package:material_ui/material_ui.dart';

import '../logic/clock.dart';
import '../logic/news.dart';
import '../logic/words.dart';
import 'theme.dart';

/// Works and closures in one line that opens. Nothing when there are none.
class NewsBox extends StatelessWidget {
  const NewsBox(this.news, {super.key});

  final List<WorkNotice> news;

  @override
  Widget build(BuildContext context) {
    if (news.isEmpty) return const SizedBox.shrink();
    return Material(
      color: Hue.warnBack,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        key: ValueKey(news.first.title),
        dense: true,
        shape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.only(bottom: 6),
        iconColor: Hue.warnText,
        collapsedIconColor: Hue.warnText,
        leading: const Icon(Icons.construction, color: Hue.warnText, size: 21),
        title: Text(
          news.length == 1 ? 'Ремонт или изменение' : 'Ремонты и изменения: ${news.length}',
          style: const TextStyle(color: Hue.warnText, fontWeight: FontWeight.w700, fontSize: 15),
        ),
        children: [
          for (final n in news)
            ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              title: Text(n.title, style: const TextStyle(fontSize: 14.5, color: Hue.text)),
              subtitle: switch (noticeDays(n, now())) {
                '' => null,
                final s => Text(s),
              },
              onTap: () => _open(context, n),
            ),
        ],
      ),
    );
  }

  static Future<void> _open(BuildContext context, WorkNotice n) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: .6,
      maxChildSize: .92,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          Text(n.title, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            [noticeDays(n, now()), 'текст перевозчика'].where((s) => s.isNotEmpty).join(', '),
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          SelectableText(n.text.isEmpty ? 'Подробностей перевозчик не написал.' : n.text),
        ],
      ),
    ),
  );
}
