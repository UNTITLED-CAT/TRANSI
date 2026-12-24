import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transi/logic/packs.dart';

import 'phone.dart';

/// The real region under another name or with other days, as a source would have it.
class Source {
  final files = <String, Uint8List>{};
  final asked = <String>[];

  RegionInfo add(String id, String name, String until, {bool broken = false}) {
    final names = <String, Object>{};
    for (final k in PackKind.values) {
      // Another day of making gives other bytes with the same content.
      final body = File('../transit_core/assets/karlsruhe.${k.name}').readAsBytesSync();
      // The time in the head of a gzip file.
      body.setAll(4, id.codeUnits.take(4));
      final sum = sha256.convert(body).toString(), file = '$id-${sum.substring(0, 12)}.${k.name}';
      files[file] = broken && k == PackKind.shapes ? (Uint8List.fromList(body)..[2000] ^= 1) : body;
      names[k.name] = {'name': file, 'size': body.length, 'sha256': sum};
    }
    final info = RegionInfo.fromJson({...Phone.info.toJson(), 'id': id, 'name': name, 'until': until, 'files': names});
    regions.add(info);
    files['catalog.json'] = utf8.encode(
      jsonEncode({
        'format': 1,
        'regions': [for (final r in regions) r.toJson()],
      }),
    );
    return info;
  }

  final regions = <RegionInfo>[];

  Uint8List? call(String name) {
    asked.add(name);
    return files[name];
  }
}

void main() {
  late Directory dir;
  late Source source;
  late Packs packs;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('packs');
    source = Source();
    packs = Phone.packs(dir, fetch: source.call);
  });
  tearDown(() => dir.deleteSync(recursive: true));
  List<String> onDisk() => [for (final f in dir.listSync()) f.uri.pathSegments.last]..sort();

  test('the app brings one region, whose files are what its description says', () async {
    expect([for (final r in await packs.all()) r.id], ['karlsruhe']);
    final got = await packs.load('karlsruhe');
    for (final (kind, bytes) in [
      (PackKind.pack, got.pack),
      (PackKind.shapes, got.shapes),
      (PackKind.streets, got.streets),
    ]) {
      final f = got.info.files[kind]!;
      expect((bytes.length, sha256.convert(bytes).toString()), (f.size, f.sha256));
    }
    expect((await packs.load('atlantis')).info.id, 'karlsruhe');
  });

  test('another region is downloaded, opened, and removed without a trace', () async {
    final r = source.add('stuttgart', 'Stuttgart', '2027-01-18');
    final found = await packs.catalog();
    expect(found!.single.name, 'Stuttgart');
    final shares = <double>[];
    expect(await packs.install(found.single, progress: shares.add), isTrue);
    expect((await packs.load('stuttgart')).info.files[PackKind.pack]!.sha256, r.files[PackKind.pack]!.sha256);
    expect({for (final r in await packs.all()) r.id}, {'karlsruhe', 'stuttgart'});
    packs.remove('stuttgart');
    expect(onDisk(), isEmpty);
  });

  test('a file that is not what the catalog says is thrown away', () async {
    final r = source.add('stuttgart', 'Stuttgart', '2027-01-18', broken: true);
    expect(await packs.install(r), isFalse);
    expect(await packs.installed('stuttgart'), isNull);
    expect(await packs.install(RegionInfo.fromJson({...r.toJson(), 'id': 'nowhere'})), isFalse);
  });

  test('a new timetable waits until it is asked for', () async {
    final next = source.add('karlsruhe', 'Karlsruhe', '2027-02-14');
    expect(next.isNewerThan(Phone.info), isTrue);
    expect(await packs.install(next, later: true), isTrue);
    // While a journey is followed the old one stays.
    expect((await packs.load('karlsruhe')).info.until, Phone.info.until);
    expect(packs.waiting('karlsruhe')!.until, '2027-02-14');
    expect((await packs.load('karlsruhe', update: true)).info.until, '2027-02-14');
    expect(packs.waiting('karlsruhe'), isNull);
    expect((await packs.load('karlsruhe')).info.until, '2027-02-14');
    // The next one takes its files away.
    final third = source.add('karlsruhe', 'Karlsruhe', '2027-03-14');
    source.asked.clear();
    await packs.install(third, later: true);
    expect(source.asked, isEmpty, reason: 'the same content is not fetched twice');
  });

  test('damaged files lead back to the region of the app', () async {
    final r = source.add('stuttgart', 'Stuttgart', '2027-01-18');
    await packs.install(r);
    File('${dir.path}/${r.files[PackKind.pack]!.name}').writeAsBytesSync([1, 2, 3]);
    expect((await packs.load('stuttgart')).info.id, 'karlsruhe');
    File('${dir.path}/stuttgart.json').writeAsStringSync('{"id":');
    expect((await packs.load('stuttgart')).info.id, 'karlsruhe');
  });

  test('a description cannot name a file outside of its folder', () {
    for (final name in ['../state.json', '/etc/x', 'a/b', '']) {
      expect(() => PackFile.fromJson({'name': name, 'size': 1, 'sha256': ''}), throwsFormatException);
    }
    expect(() => readCatalog('{"format":2,"regions":[]}'), throwsFormatException);
  });
}
