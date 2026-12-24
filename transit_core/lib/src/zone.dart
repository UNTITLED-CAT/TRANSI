/// Central European time without a time zone database.
///
/// All times in this package are whole seconds since 1970 (UTC). Only this file knows
/// about local time, so another region needs a change here and nowhere else.
library;

int _lastSunday(int year, int month) {
  final last = DateTime.utc(year, month + 1, 0);
  return last.subtract(Duration(days: last.weekday % 7)).millisecondsSinceEpoch ~/ 1000;
}

/// Offset of local time from UTC, in seconds. Summer time runs from the last Sunday in
/// March to the last Sunday in October and switches at 01:00 UTC.
int localOffset(int time) {
  final year = DateTime.fromMillisecondsSinceEpoch(time * 1000, isUtc: true).year;
  final summer = time >= _lastSunday(year, 3) + 3600 && time < _lastSunday(year, 10) + 3600;
  return summer ? 7200 : 3600;
}

/// A moment given as local wall-clock time.
int localTime(int year, int month, int day, [int hour = 0, int minute = 0]) {
  final wall = DateTime.utc(year, month, day, hour, minute).millisecondsSinceEpoch ~/ 1000;
  final guess = wall - 3600;
  return wall - localOffset(wall - localOffset(guess));
}

/// Start of the service day: noon minus twelve hours, as GTFS defines it. On the two days
/// a year when the clock changes this is not midnight.
int serviceDayStart(DateTime day) => localTime(day.year, day.month, day.day, 12) - 43200;

/// "14:05" in local time.
String clock(int time) {
  final t = DateTime.fromMillisecondsSinceEpoch((time + localOffset(time)) * 1000, isUtc: true);
  return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}
