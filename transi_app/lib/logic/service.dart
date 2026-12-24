import 'dart:async';
import 'dart:ui';

import 'package:awake/awake.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:transit_core/transit_core.dart';

import 'book_file.dart';
import 'cells.dart';
import 'clock.dart';
import 'data.dart';
import 'follower.dart';
import 'online.dart';
import 'packs.dart';
import 'settings.dart';
import 'usage.dart';
import 'words.dart';

/// Follows the journey while the app is closed. This base class does nothing: tests and
/// computers have no such service.
class FollowService {
  void Function(Map<dynamic, dynamic> update) onUpdate = (_) {};

  Future<bool> get running async => false;

  /// Starts following what the store holds. False when the phone does not allow it.
  Future<bool> start({bool ask = true}) async => false;
  Future<void> reload() async {}

  /// Has the service send what it knows, without asking the network again.
  Future<void> ask() async {}
  Future<void> stop() async {}
}

class AndroidFollowService extends FollowService {
  AndroidFollowService() {
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.addTaskDataCallback((data) => onUpdate(data as Map<dynamic, dynamic>));
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: 'follow',
        channelName: 'Слежение за поездкой',
        channelDescription: 'Строка с текущим состоянием, без звука',
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        // The handler itself decides whether it is time to look.
        eventAction: ForegroundTaskEventAction.repeat(15000),
        // Following goes on after a restart of the phone or an update of the app.
        autoRunOnBoot: true,
        autoRunOnMyPackageReplaced: true,
        // Those would last from beginning to end, also through the night before: see [Awake].
        allowWakeLock: false,
      ),
    );
  }

  @override
  Future<bool> get running => FlutterForegroundTask.isRunningService;

  @override
  Future<bool> start({bool ask = true}) async {
    if (ask && await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    if (await running) {
      await reload();
      return true;
    }
    final result = await FlutterForegroundTask.startService(
      serviceTypes: const [ForegroundServiceTypes.specialUse],
      serviceId: 7,
      notificationTitle: 'Слежу за поездкой',
      notificationText: 'Проверяю рейсы',
      notificationIcon: const NotificationIcon(metaDataName: 'app.transi.notification_icon'),
      notificationButtons: const [NotificationButton(id: 'stop', text: 'Закончить')],
      callback: followInBackground,
    );
    return result is ServiceRequestSuccess;
  }

  @override
  Future<void> reload() async => FlutterForegroundTask.sendDataToTask('reload');

  @override
  Future<void> ask() async => FlutterForegroundTask.sendDataToTask('ask');

  @override
  Future<void> stop() async {
    if (await running) await FlutterForegroundTask.stopService();
  }
}

@pragma('vm:entry-point')
void followInBackground() => FlutterForegroundTask.setTaskHandler(FollowTask());

/// The part that runs in the service. It has its own memory: the store is how it learns
/// what to follow.
class FollowTask extends TaskHandler {
  final _notes = FlutterLocalNotificationsPlugin();
  final _awake = const Awake();
  final _online = Online();
  RegionData? _region, _data;
  RegionInfo? _info;
  CellStore? _cells;
  Store? _store;
  BookFile? _books;
  Usage? _usage;
  Follower? _follower;
  int _nextLook = 0;
  bool _busy = false, _finished = false;

  /// When the last urgent notice has had its time.
  int? _urgentUntil;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    await _awake.hold(true);
    await _notes.initialize(
      settings: const InitializationSettings(android: AndroidInitializationSettings('ic_notification')),
    );
    _store = await Store.open();
    _books = BookFile.of(_store!);
    _usage = Usage.ofService(_store!.file.parent);
    final region = await (await Packs.open()).load(_store!.region);
    cityNames = region.info.prefixes;
    _info = region.info;
    _region = RegionData.parse(region.pack, region.shapes);
    _cells = await CellStore.open(_region!.table.source);
    await _load();
    await _look();
  }

  Future<void> _load() async {
    final followed = (_store!..load()).followed, isFar = followed?.isFar ?? false;
    final book = isFar ? _books!.read() : null;
    final more = await _cells!.following(followed, _info!, _region!.table);
    final table = (_data = _region!.join(more)).table;
    final old = _follower;
    _follower = followed == null
        ? null
        : book != null
        ? Follower.far(book, _online, followed)
        : Follower(table, PlaceIndex(table), _online, followed);
    if (old != null && _follower != null) {
      _follower!.takeOver(old);
      // The same plan: what was already told is not told again.
      if (_follower!.isSameWay(old)) {
        _follower!.policy = old.policy;
      } else {
        unawaited(_clear());
      }
    }
    final notices = _store!.notices;
    _follower?.policy
      ?..leaveAhead = notices.leaveAhead
      ..getOffAhead = notices.getOffAhead;
    _nextLook = 0;
  }

  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(_look());

  Future<void> _look() async {
    final f = _follower;
    if (_busy || f == null || now() < _nextLook) return;
    _busy = true;
    try {
      final wifi = Online.isWifi(await Connectivity().checkConnectivity());
      _online.allowed = _store!.live.mode(wifi: wifi) != LiveMode.timetable;
      await f.refresh(now());
      _usage!.note(wifi: wifi);
      if (f != _follower) return;
      if (f.book case final book?) _books!.write(book);
      final s = f.check(now());
      if (s == null || s.finished) {
        await _finish(s == null ? 'Рейсов этой поездки больше нет в расписании' : null);
        return;
      }
      // Long before the start the phone may sleep until it is woken.
      final rest = f.restUntil(s, now());
      final sleeps = await _awake.wakeAt(rest) && rest != null;
      await _awake.hold(!sleeps);
      _nextLook = sleeps ? rest : now() + f.pause(s, now()) - 5;
      final (title, text) = statusLine(f, s, now());
      await FlutterForegroundTask.updateService(notificationTitle: title, notificationText: text);
      if (_urgentUntil case final until? when now() > until) {
        await _notes.cancel(id: _urgent);
        _urgentUntil = null;
      }
      for (final n in f.policy.decide(s, now: now(), trips: f.trips)) {
        if (!_store!.notices.tells(n.kind)) continue;
        if (noticeText(n) case (final title, final body)?) {
          await _tell(title, body, urgent: n.urgent);
          if (n.urgent) _urgentUntil = usefulUntil(n.kind, s, now());
        }
      }
      FlutterForegroundTask.sendDataToMain(f.pack());
    } finally {
      _busy = false;
    }
  }

  static const _urgent = 1, _quiet = 2;

  /// Takes away what was told about a journey that nobody follows any more.
  Future<void> _clear() async {
    _urgentUntil = null;
    await _notes.cancel(id: _urgent);
    await _notes.cancel(id: _quiet);
  }

  Future<void> _tell(String title, String body, {required bool urgent}) => _notes.show(
    id: urgent ? _urgent : _quiet,
    title: title,
    body: body,
    notificationDetails: NotificationDetails(
      android: AndroidNotificationDetails(
        urgent ? 'urgent' : 'quiet',
        urgent ? 'Важное в поездке' : 'Изменения в поездке',
        importance: urgent ? Importance.max : Importance.low,
        priority: urgent ? Priority.high : Priority.low,
        styleInformation: BigTextStyleInformation(body),
      ),
    ),
  );

  Future<void> _finish([String? why]) async {
    _finished = true;
    await _clear();
    if (why != null) await _tell('Слежение остановлено', why, urgent: false);
    (_store!..load())
      ..followed = null
      ..save();
    _follower = null;
    _books!.drop();
    FlutterForegroundTask.sendDataToMain({'stopped': true});
    await FlutterForegroundTask.stopService();
  }

  @override
  void onReceiveData(Object data) {
    if (data == 'reload' && _data != null) unawaited(_load().then((_) => _look()));
    if (_follower case final f? when data == 'ask' && f.fetched > 0) FlutterForegroundTask.sendDataToMain(f.pack());
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == 'stop') unawaited(_finish());
  }

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _follower = null;
    await _awake.wakeAt(null);
    // Stopped by the traveller in the app, not by the system.
    if (!_finished && _store != null && (_store!..load()).followed == null) await _clear();
  }
}
