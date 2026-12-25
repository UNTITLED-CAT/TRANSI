import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../logic/updates.dart';
import '../logic/words.dart';
import 'parts.dart';
import 'theme.dart';

/// Tells of a new version on the first screen, until it is put off.
class UpdateLine extends StatelessWidget {
  const UpdateLine({super.key});

  @override
  Widget build(BuildContext context) {
    final release = ModelScope.of(context).newVersion;
    if (release == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Panel(
        color: Hue.warnBack,
        border: null,
        onTap: () => unawaited(UpdateSheet.open(context)),
        child: Row(
          children: [
            const Icon(Icons.system_update_outlined, color: Hue.warnText),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Вышла версия ${release.version}',
                style: const TextStyle(color: Hue.warnText, fontWeight: FontWeight.w700),
              ),
            ),
            const Text('Что нового', style: TextStyle(color: Hue.warnText)),
          ],
        ),
      ),
    );
  }
}

/// What is new, and the way to install it. Android asks the traveller once more.
class UpdateSheet extends StatelessWidget {
  const UpdateSheet({super.key});

  static Future<void> open(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const UpdateSheet(),
  );

  @override
  Widget build(BuildContext context) {
    final m = ModelScope.of(context), release = m.updates.next, text = Theme.of(context).textTheme;
    if (release == null) return const SizedBox.shrink();
    final state = m.updates.state, loading = state == UpdateState.loading;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Версия ${release.version}', style: text.titleLarge),
            Text('Сейчас у вас $appVersion', style: text.bodySmall),
            const SizedBox(height: 12),
            for (final n in release.notes)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.fromLTRB(2, 8, 10, 0),
                      child: Icon(Icons.circle, size: 6, color: Hue.accent),
                    ),
                    Expanded(child: Text(n)),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: loading ? null : () => unawaited(m.installUpdate()),
              child: ListenableBuilder(
                listenable: m.arrived,
                builder: (_, _) => Text(
                  loading
                      ? 'Загружаю: ${(m.updates.progress * 100).floor()}%'
                      : 'Скачать и установить, ${sizeText(release.file.size)}',
                ),
              ),
            ),
            TextButton(
              onPressed: () {
                m.putOffUpdate();
                Navigator.pop(context);
              },
              child: const Text('Не сейчас'),
            ),
            Text(switch (state) {
              UpdateState.noAnswer => 'Файл не загрузился. Попробуйте ещё раз, когда связь будет лучше.',
              UpdateState.refused => 'Файл не прошёл проверку подписи, поэтому приложение его не установит.',
              _ =>
                'Перед установкой Android спросит вас сам. В первый раз он попросит разрешить установку из этого '
                    'приложения.${m.follower == null ? '' : ' Чтобы слежение продолжилось, после установки откройте приложение.'}',
            }, style: text.bodySmall!.copyWith(color: state == UpdateState.refused ? Hue.badText : null)),
          ],
        ),
      ),
    );
  }
}
