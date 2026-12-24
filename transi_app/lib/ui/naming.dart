import 'package:material_ui/material_ui.dart';

import '../logic/data.dart';
import '../logic/words.dart';
import 'parts.dart';

/// Asks what a place with a star is to be called.
Future<void> nameIt(BuildContext context, PlaceRef p) async {
  final m = ModelScope.read(context);
  final name = await askName(
    context,
    p.isPoint ? 'Как назвать это место?' : 'Как подписать «${shortName(p.name)}»?',
    p.isPoint ? p.name : m.labelOf(p) ?? '',
  );
  if (name != null) m.callPlace(p, name);
}

/// The name that was typed, or null when nothing is to change.
Future<String?> askName(BuildContext context, String title, String now) {
  final text = TextEditingController(text: now);
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title, style: Theme.of(context).textTheme.titleLarge),
      content: TextField(
        controller: text,
        autofocus: true,
        maxLength: 30,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(hintText: 'Например, Дом'),
        onSubmitted: (t) => Navigator.pop(context, t.trim()),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(context, text.text.trim()), child: const Text('Готово')),
      ],
    ),
  );
}
