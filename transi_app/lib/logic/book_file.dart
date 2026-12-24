import 'dart:convert';
import 'dart:io';

import 'package:transit_core/transit_core.dart';

import 'data.dart';

/// Where the trips of a followed journey lie that no timetable on the phone has. Either the app or
/// the service fetches them, whichever does the following, and the other one reads them here.
class BookFile {
  BookFile(this.file);

  /// Beside the store.
  factory BookFile.of(Store store) => BookFile(File('${store.file.parent.path}/journey.json'));

  final File file;

  /// The book of a journey that is followed later.
  BookFile later(Followed f) => BookFile(File('${file.parent.path}/journey-${f.journey.departure}.json'));

  /// Takes the place of this one.
  void moveTo(BookFile other) {
    if (file.existsSync()) file.renameSync(other.file.path);
    _version = other._version = 0;
  }

  /// The version that lies there, as far as this side knows.
  int _version = 0;

  /// Null when there is none.
  TripBook? read() {
    try {
      final book = TripBook.fromJson(jsonDecode(file.readAsStringSync()) as Map<String, dynamic>);
      _version = book.version;
      return book;
    } on Object {
      return null;
    }
  }

  /// Keeps what has come into the book since the last time.
  void write(TripBook book, {bool anew = false}) {
    if (!anew && book.version == _version) return;
    File('${file.path}.part')
      ..writeAsStringSync(book.encode(), flush: true)
      ..renameSync(file.path);
    _version = book.version;
  }

  void drop() {
    _version = 0;
    if (file.existsSync()) file.deleteSync();
  }
}
