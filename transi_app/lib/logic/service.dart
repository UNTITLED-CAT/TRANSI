import 'dart:async';
import 'dart:ui';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:watch/watch.dart';

import '../ui/theme.dart' show rideColor;
import 'cells.dart';
import 'data.dart';
import 'keeper.dart';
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

  /// Has the phone start the service at [time], also when the app is closed. Null: not any more.
  Future<void> schedule(int? time) async {}

  /// Asks for the permission to tell something.
  Future<void> allowNotices() async {}
}

class AndroidFollowService extends FollowService {
  AndroidFollowService() {
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.addTaskDataCallback((data) => onUpdate(data as Map<dynamic, dynamic>));
    FlutterForegroundTask.init(
      androidNotificationOptions: _notification,
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: _options,
    );
    // The alarm starts it without the app, in the same way.
    unawaited(
      _watch.startLike({
        ..._options.toJson(),
        ..._notification.toJson(),
        'serviceId': Keeper.line,
        'serviceTypes': [for (final t in _types) t.rawValue],
        'notificationContentTitle': _title,
        'notificationContentText': _text,
        'icon': _icon.toJson(),
        'callbackHandle': PluginUtilities.getCallbackHandle(followInBackground)?.toRawHandle(),
      }),
    );
  }

  static const _watch = Watch();
  static const _title = 'Слежу за поездкой', _text = 'Проверяю рейсы';
  static const _icon = NotificationIcon(metaDataName: 'app.transi.notification_icon');
  static const _types = [ForegroundServiceTypes.specialUse];
  static final _notification = AndroidNotificationOptions(
    channelId: 'follow',
    channelName: 'Слежение за поездкой',
    channelDescription: 'Строка с текущим состоянием, без звука',
    onlyAlertOnce: true,
  );
  static final _options = ForegroundTaskOptions(
    // The handler itself decides whether it is time to look.
    eventAction: ForegroundTaskEventAction.repeat(15000),
    // Following goes on after a restart of the phone or an update of the app.
    autoRunOnBoot: true,
    autoRunOnMyPackageReplaced: true,
    // Those would last from beginning to end, also through the night before: see [Watch].
    allowWakeLock: false,
  );

  @override
  Future<bool> get running => FlutterForegroundTask.isRunningService;

  @override
  Future<void> allowNotices() async {
    if (await FlutterForegroundTask.checkNotificationPermission() != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
  }

  @override
  Future<bool> start({bool ask = true}) async {
    if (ask) await allowNotices();
    if (await running) {
      await reload();
      return true;
    }
    final result = await FlutterForegroundTask.startService(
      serviceTypes: _types,
      serviceId: Keeper.line,
      notificationTitle: _title,
      notificationText: _text,
      notificationIcon: _icon,
      callback: followInBackground,
    );
    return result is ServiceRequestSuccess;
  }

  @override
  Future<void> schedule(int? time) => _watch.wakeAt(time);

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

/// The part that runs in the service. It has its own memory: the store is how it learns what to follow.
class FollowTask extends TaskHandler {
  static const _watch = Watch();
  Keeper? _keeper;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    DartPluginRegistrant.ensureInitialized();
    await _watch.hold(true);
    final store = await Store.open(), usage = Usage.ofService(store.file.parent);
    final region = await (await Packs.open()).load(store.region);
    cityNames = region.info.prefixes;
    final data = RegionData.parse(region.pack, region.shapes);
    final keeper = Keeper(
      store,
      region.info,
      data,
      await CellStore.open(data.table.source),
      Online(),
      allowed: () async {
        final wifi = Online.isWifi(await Connectivity().checkConnectivity());
        usage.note(wifi: wifi);
        return store.live.mode(wifi: wifi) != LiveMode.timetable;
      },
      tell: FlutterForegroundTask.sendDataToMain,
      stop: FlutterForegroundTask.stopService,
      colour: (shapes, ride) => rideColor(shapes, ride).toARGB32(),
    );
    await keeper.load(read: false);
    _keeper = keeper;
    await keeper.look();
  }

  @override
  void onRepeatEvent(DateTime timestamp) => unawaited(_keeper?.look());

  @override
  void onReceiveData(Object data) {
    if (data == 'reload') unawaited(_keeper?.reload());
    if (data == 'ask') _keeper?.answer();
  }

  @override
  void onNotificationButtonPressed(String id) => unawaited(_keeper?.press(id));

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async => _keeper?.close();
}
