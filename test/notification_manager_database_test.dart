import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic/magic.dart';
import 'package:magic_notifications/src/models/database_notification.dart';
import 'package:magic_notifications/src/notification_manager.dart';

import 'test_helper.dart';

void main() {
  late NotificationManager manager;

  setUpAll(() async {
    await initMagicForTests();
  });

  setUp(() {
    manager = NotificationManager();
  });

  group('NotificationManager - Database', () {
    test('notifications() returns stream of notification lists', () {
      final stream = manager.notifications();
      expect(stream, isA<Stream<List<DatabaseNotification>>>());
    });

    test('stream emits data when listener attached', () async {
      final completer = Completer<List<DatabaseNotification>>();
      final subscription = manager.notifications().listen((data) {
        if (!completer.isCompleted) {
          completer.complete(data);
        }
      });

      final notifications = await completer.future;
      expect(notifications, isEmpty);

      await subscription.cancel();
    });

    test('fetchNotifications() updates stream with data', () async {
      final completer = Completer<List<DatabaseNotification>>();
      var emitCount = 0;

      final subscription = manager.notifications().listen((data) {
        emitCount++;
        if (emitCount == 1 && !completer.isCompleted) {
          completer.complete(data);
        }
      });

      // Wait for initial emit
      await completer.future;

      // Call fetch (should emit again)
      await manager.fetchNotifications();

      // Give time for emission
      await Future.delayed(Duration(milliseconds: 50));

      expect(emitCount, greaterThanOrEqualTo(1));

      await subscription.cancel();
    });

    test('unreadCount() returns integer', () async {
      final count = await manager.unreadCount();
      expect(count, isA<int>());
    });

    test('markAsRead() completes without error', () async {
      await expectLater(manager.markAsRead('test-id'), completes);
    });

    test('markAllAsRead() completes without error', () async {
      await expectLater(manager.markAllAsRead(), completes);
    });

    test('deleteNotification() reports a failed request instead of hiding it', () async {
      // This case used to assert `completes`, which was the defect written down
      // as the requirement: no network is bound here, so the `DELETE` throws and
      // the manager swallowed it, and a caller holding a normally-completed
      // future had no way to tell a delete that worked from one that did not.
      // The row went away, came back, and nothing was said.
      await expectLater(
        manager.deleteNotification('test-id'),
        throwsA(anything),
      );
    });

    test('unreadCount() reads count, and data.count without it', () async {
      addTearDown(Http.unfake);

      for (final (Object? body, int expected) in <(Object?, int)>[
        (<String, dynamic>{'count': 5}, 5),
        (
          <String, dynamic>{
            'data': <String, dynamic>{'count': 5},
          },
          5,
        ),
        // Both keys: the documented one decides, a zero included.
        (
          <String, dynamic>{
            'count': 0,
            'data': <String, dynamic>{'count': 5},
          },
          0,
        ),
        (<String, dynamic>{'data': <dynamic>[]}, 0),
        (<String, dynamic>{}, 0),
      ]) {
        Http.fake(
          (MagicRequest _) => MagicResponse(data: body, statusCode: 200),
        );

        expect(await manager.unreadCount(), expected, reason: '$body');
      }
    });

    test('an id goes into the path encoded', () async {
      final FakeNetworkDriver network = Http.fake();
      addTearDown(Http.unfake);

      await manager.markAsRead('a/b?c#d');
      await manager.deleteNotification('a/b?c#d');

      expect(network.recorded.map((entry) => entry.$1.url), <String>[
        '/notifications/a%2Fb%3Fc%23d/read',
        '/notifications/a%2Fb%3Fc%23d',
      ]);
    });

    test('refreshNotifications() is alias for fetchNotifications', () async {
      await expectLater(manager.refreshNotifications(), completes);
    });
  });
}
