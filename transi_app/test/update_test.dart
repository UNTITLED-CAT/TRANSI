import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transi/logic/system.dart';
import 'package:transi/logic/updates.dart';
import 'package:transit_core/transit_core.dart';

import 'phone.dart';

class _Installer extends System {
  final given = <String>[];
  bool accepts = true;

  @override
  Future<bool> install(File apk) async {
    given.add(apk.path);
    return accepts;
  }
}

void main() {
  setUpAll(loadFonts);
  final apk = Uint8List.fromList(List.generate(4000, (i) => i % 251));
  Uint8List latest(String version, {String? sum}) => utf8.encode(
    jsonEncode({
      'format': 1,
      'version': version,
      'file': {'name': 'transi-$version.apk', 'size': 28000000, 'sha256': sum ?? '${sha256.convert(apk)}'},
      'notes': ['Регулярные поездки проверяются заранее.', 'Следующий шаг виден на экране блокировки.'],
    }),
  );

  (Updates, _Installer) updates(Directory dir, Uint8List? note, {Uint8List? file}) {
    final phone = _Installer();
    return (
      Updates(
        File('${dir.path}/latest.json'),
        folder: Directory('${dir.path}/updates'),
        fetch: (name, {progress}) async => name == 'latest.json' ? note : (file ?? apk),
        system: phone,
        isOffered: true,
      ),
      phone,
    );
  }

  Directory folder() {
    final dir = Directory.systemTemp.createTempSync('updates');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }

  test('the app knows its own version', () {
    expect(File('pubspec.yaml').readAsStringSync(), contains('version: $appVersion+'));
  });

  test('only a later version is one, and it is remembered', () async {
    final dir = folder();
    for (final (version, isNew) in [(appVersion, false), ('0.9.9', false), ('0.100.0', true), ('1.0', true)]) {
      final (u, _) = updates(dir, latest(version));
      expect(await u.check(), isTrue);
      expect(u.next != null, isNew, reason: version);
      expect(updates(dir, null).$1.next?.version, isNew ? version : null);
    }
    final (u, _) = updates(folder(), utf8.encode('{"format":2}'));
    expect((await u.check(), u.next), (false, null));
  });

  test('a file goes to the installer only when it is the one that was named', () async {
    var (u, phone) = updates(folder(), latest('9.0.0'));
    await u.check();
    await u.install(onChange: () {});
    expect((u.state, phone.given.length), (UpdateState.handed, 1));
    // The second time it lies there already.
    await u.install(onChange: () {});
    expect(phone.given, hasLength(2));

    (u, phone) = updates(folder(), latest('9.0.0', sum: 'x'));
    await u.check();
    await u.install(onChange: () {});
    expect(u.state, UpdateState.refused);
    expect(phone.given, isEmpty);
  });

  testWidgets('the first screen tells of a new version until it is put off', (tester) async {
    final dir = folder();
    final s = await Phone.open(tester, localTime(2026, 12, 23, 18), updates: (_) => updates(dir, latest('9.0.0')).$1);
    await s.section('Поездки');
    await s.tap('Вышла версия 9.0.0');
    await s.shot('94-update');
    expect(find.text('Скачать и установить, 26,7 МБ'), findsOneWidget);
    await s.tap('Не сейчас');
    expect(find.text('Вышла версия 9.0.0'), findsNothing);
    expect(s.model.updates.next, isNotNull);
    await s.close();
  });
}
