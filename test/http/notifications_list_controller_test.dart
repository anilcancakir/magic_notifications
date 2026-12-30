import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic/magic.dart';
import 'package:magic_notifications/magic_notifications.dart';

import '../test_helper.dart';

/// The controller of a host's own screen.
class _HostController extends MagicController {}

/// A host's screen over the list controller, which magic never initialises
/// because the screen is backed by [_HostController].
class _HostListView extends MagicView<_HostController> {
  const _HostListView();

  @override
  Widget build(BuildContext context) {
    final NotificationsListController list =
        NotificationsListController.instance;

    return Directionality(
      textDirection: ui.TextDirection.ltr,
      child: ListenableBuilder(
        listenable: list.pageNotifier,
        builder: (BuildContext context, _) =>
            Text(list.pageNotifier.value?.data.single.title ?? 'Nothing here'),
      ),
    );
  }
}

void main() {
  setUpAll(() async {
    await initMagicForTests();
  });

  late NotificationsListController controller;

  setUp(() {
    // The controller is a Magic singleton, so the page a previous case paged to
    // would otherwise survive into the next one and certify a state nothing in
    // this test set up.
    Magic.delete<NotificationsListController>();
    controller = NotificationsListController.instance;
  });

  tearDown(() {
    Http.unfake();
  });

  /// Fakes the notification endpoint, answering the page the request asked for
  /// so a read can be told apart from the read before it.
  void fakePages({required int lastPage}) {
    Http.fake((request) {
      final int page =
          int.tryParse('${request.queryParameters?['page'] ?? '1'}') ?? 1;

      return MagicResponse(
        data: <String, dynamic>{
          'data': <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'page-$page',
              'type': 'monitor_down',
              'data': {'title': 'Item on page $page', 'body': 'Body'},
              'read_at': null,
              'created_at': DateTime.now().toIso8601String(),
            },
          ],
          'meta': <String, dynamic>{
            'current_page': page,
            'last_page': lastPage,
            'per_page': 15,
            'total': lastPage,
          },
        },
        statusCode: 200,
      );
    });
  }

  group('NotificationsListController', () {
    test('loadPage() publishes the page it read and reports success', () async {
      fakePages(lastPage: 3);

      await controller.loadPage(2);

      expect(controller.currentPage, 2);
      expect(controller.isSuccess, isTrue);
      expect(controller.pageNotifier.value?.lastPage, 3);
      expect(
        controller.pageNotifier.value?.data.single.title,
        'Item on page 2',
      );
    });

    test(
      'loadPage() asks the backend for the page size it was given',
      () async {
        controller.perPage = 30;
        final fake = Http.fake((request) {
          return MagicResponse(
            data: <String, dynamic>{
              'data': <Map<String, dynamic>>[],
              'meta': <String, dynamic>{'current_page': 1, 'last_page': 1},
            },
            statusCode: 200,
          );
        });

        await controller.loadPage(1);

        fake.assertSent(
          (request) =>
              request.url == '/notifications' &&
              request.queryParameters?['per_page'] == '30' &&
              request.queryParameters?['perPage'] == '30',
        );
      },
    );

    test('refresh() re-reads the page the controller is on', () async {
      fakePages(lastPage: 3);
      await controller.loadPage(2);

      final fake = Http.fake((request) {
        return MagicResponse(
          data: <String, dynamic>{
            'data': <Map<String, dynamic>>[],
            'meta': <String, dynamic>{'current_page': 2, 'last_page': 3},
          },
          statusCode: 200,
        );
      });

      await controller.refresh();

      // A refresh after a mark-as-read or a delete has to land on the page the
      // user is looking at; re-reading page 1 would throw them back to the top
      // of the list every time they act on a row.
      fake.assertSent((request) => request.queryParameters?['page'] == '2');
      expect(controller.currentPage, 2);
    });

    test('refresh() leaves a page that no longer exists', () async {
      // Deleting the last row of the last page. The reader is on page 3, the
      // list now ends at page 2, and the paginator says so by answering
      // `current_page: 3, last_page: 2`. Re-reading page 3 and stopping there
      // would leave them on "nothing here yet" with their notifications one
      // page back and no control on screen saying so.
      fakePages(lastPage: 3);
      await controller.loadPage(3);

      Http.fake((request) {
        final int page =
            int.tryParse('${request.queryParameters?['page'] ?? '1'}') ?? 1;

        return MagicResponse(
          data: <String, dynamic>{
            'data': page > 2
                ? <Map<String, dynamic>>[]
                : <Map<String, dynamic>>[
                    <String, dynamic>{
                      'id': 'page-$page',
                      'type': 'monitor_down',
                      'data': {'title': 'Item on page $page', 'body': 'Body'},
                      'read_at': null,
                      'created_at': DateTime.now().toIso8601String(),
                    },
                  ],
            'meta': <String, dynamic>{
              'current_page': page,
              'last_page': 2,
              'per_page': 15,
              'total': 2,
            },
          },
          statusCode: 200,
        );
      });

      await controller.refresh();

      expect(controller.currentPage, 2);
      expect(
        controller.pageNotifier.value?.data.first.title,
        'Item on page 2',
        reason: 'it read the real last page, not just moved a counter',
      );
    });

    test('loadPage() reports an error instead of publishing an empty page', () async {
      Http.fake((request) {
        return MagicResponse(data: <String, dynamic>{}, statusCode: 500);
      });

      await controller.loadPage(1);

      // A failed read published as an empty page reaches the screen as "no
      // notifications", which is the one thing an on-call engineer must not be
      // told while the backend is down.
      expect(controller.isError, isTrue);
      expect(controller.isSuccess, isFalse);
      expect(controller.pageNotifier.value, isNull);
    });

    test('a failed reload keeps the rows the screen already had', () async {
      fakePages(lastPage: 3);
      await controller.loadPage(2);

      Http.fake((request) {
        throw StateError('connection closed');
      });

      await controller.refresh();

      // The rows are stale, not gone, and the page the user was on is still
      // the page a retry has to re-read.
      expect(controller.isError, isTrue);
      expect(controller.currentPage, 2);
      expect(controller.pageNotifier.value?.data, hasLength(1));
    });

    test('a reload keeps the rows it already has while it is in flight', () async {
      fakePages(lastPage: 2);
      await controller.loadPage(1);

      controller.setLoading();

      // The screen shows its spinner only when it has nothing else to show, so
      // the rows have to outlive the loading status: `setLoading()` clears the
      // mixin's own state, which is exactly why the page does not live there.
      expect(controller.isLoading, isTrue);
      expect(controller.pageNotifier.value?.data, hasLength(1));
    });

    test('a read in flight at sign-out cannot publish the previous rows', () async {
      // The window `_clearSession` alone does not close: `logoutPush` clears
      // before its first await, so a read issued for A is still on its way back
      // and lands into the emptied notifier, and B's first frame paints it.
      // This is the refresh that runs whenever the list is opened, so "sign out
      // with the spinner up" reaches it.
      //
      // A real gated driver rather than `Http.fake`: `FakeRequestHandler`
      // returns a `MagicResponse` synchronously, so a handler answering a
      // Future does not match the type, never registers as a stub, and the read
      // fails for a reason that has nothing to do with the race. That version
      // of this test passed against a build with the guard removed.
      final _GatedNetworkDriver network = _GatedNetworkDriver();
      Magic.app.setInstance('network', network);

      controller.onInit();
      final Future<void> reading = controller.loadPage(2);
      await Future<void>.delayed(Duration.zero);

      await Notify.logoutPush();

      network.answer(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'theirs',
          'type': 'monitor_down',
          'data': {'title': 'A private incident', 'body': 'Body'},
          'read_at': null,
          'created_at': DateTime.now().toIso8601String(),
        },
      ]);
      await reading;

      expect(controller.pageNotifier.value, isNull);
      expect(controller.currentPage, 1);
    });

    test('switching straight from one account to another clears too', () async {
      fakePages(lastPage: 3);

      controller.onInit();
      await Notify.initializePush('user_A');
      await controller.loadPage(2);

      expect(controller.pageNotifier.value, isNotNull);

      // No sign-out between them. An account switcher, or a token refresh that
      // resolves to a different subject, moves the device straight from one
      // person to the next, and `logoutPush` never runs.
      await Notify.initializePush('user_B');

      expect(controller.pageNotifier.value, isNull);
      expect(controller.currentPage, 1);
    });

    test('signing out drops the page the previous person was reading', () async {
      fakePages(lastPage: 3);

      // The controller has to exist before the sign-out, the way it does on a
      // device where somebody opened the list and then signed out.
      controller.onInit();
      await controller.loadPage(2);

      expect(controller.pageNotifier.value, isNotNull);
      expect(controller.currentPage, 2);

      await Notify.logoutPush();

      // Read synchronously, because this is exactly what `build` does on the
      // next person's first frame, before any refresh has had a chance to land.
      // This controller is a process-lifetime singleton, so nothing else drops
      // A's incident titles before B's screen paints them.
      expect(controller.pageNotifier.value, isNull);
      expect(controller.currentPage, 1);

      // And the STATUS is empty rather than success. `setSuccess` takes the
      // DATA, so `setSuccess(false)` left a cleared screen claiming a load that
      // answered nothing, which the empty-state branch reads differently from
      // "holding nothing yet".
      expect(controller.isSuccess, isFalse);
      expect(controller.isEmpty, isTrue);
    });
  });

  group('NotificationsListController nothing initialised', () {
    testWidgets('a screen backed by another controller is cleared at '
        'sign-out', (WidgetTester tester) async {
      Magic.put(_HostController());
      addTearDown(Magic.delete<_HostController>);
      fakePages(lastPage: 3);
      await controller.loadPage(2);
      await tester.pumpWidget(const _HostListView());
      expect(find.text('Item on page 2'), findsOneWidget);
      expect(controller.initialized, isFalse);

      await Notify.logoutPush();
      await tester.pump();

      expect(find.text('Nothing here'), findsOneWidget);
      expect(controller.currentPage, 1);
    });

    test('a read in flight across a switch cannot publish', () async {
      final _GatedNetworkDriver network = _GatedNetworkDriver();
      Magic.app.setInstance('network', network);
      await Notify.initializePush('user_A');
      final Future<void> reading = controller.loadPage(2);
      await Future<void>.delayed(Duration.zero);

      await Notify.initializePush('user_B');
      network.answer(<Map<String, dynamic>>[
        <String, dynamic>{
          'id': 'theirs',
          'type': 'monitor_down',
          'data': {'title': 'A private incident', 'body': 'Body'},
          'read_at': null,
          'created_at': DateTime.now().toIso8601String(),
        },
      ]);
      await reading;

      expect(controller.pageNotifier.value, isNull);
      expect(controller.currentPage, 1);
    });

    for (final bool isAnswered in <bool>[true, false]) {
      test('a read the next person started before the clear is made again, '
          '${isAnswered ? 'answered' : 'in flight'}', () async {
        Auth.fake();
        addTearDown(Auth.unfake);
        await Notify.initializePush('user_A');
        fakePages(lastPage: 3);
        await controller.loadPage(3);

        // The auth change of a direct switch: the screen reads at once, and
        // the clear follows the declaration.
        Auth.stateNotifier.value++;
        final Future<void> reading = controller.loadPage(1);
        if (isAnswered) await reading;
        await Notify.initializePush('user_B');
        await reading;
        await pumpEventQueue();

        expect(
          controller.pageNotifier.value?.data.single.title,
          'Item on page 1',
        );
        expect(controller.isSuccess, isTrue);
      });
    }

    test('a sign-out does not read again for the person leaving', () async {
      Auth.fake();
      addTearDown(Auth.unfake);
      await Notify.initializePush('user_A');
      fakePages(lastPage: 3);
      await controller.loadPage(2);

      await Notify.logoutPush();
      await pumpEventQueue();

      expect(controller.pageNotifier.value, isNull);
    });

    test('onInit does not subscribe a second time', () async {
      await Notify.logoutPush();
      controller.onInit();
      int clears = 0;
      controller.addListener(() => clears++);

      await Notify.logoutPush();
      await pumpEventQueue();

      expect(clears, 1);
    });

    test('a disposed controller no longer hears a sign-out', () async {
      Magic.delete<NotificationsListController>();

      // A clear would write to the disposed notifier, which throws.
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(controller.isDisposed, isTrue);
    });
  });

  group('NotificationsListController on a host with no log binding', () {
    tearDown(() {
      // The case below flushed the container to drop the `log` binding, and it
      // dropped every other binding with it. Put a log back so the rest of the
      // run resolves one again.
      Log.fake();
    });

    test('loadPage() reaches its error state instead of throwing', () async {
      // A host that registers no logging provider is a legitimate build, not
      // only a test condition, and `Log.error` resolves `log` out of the
      // container and THROWS when nothing bound it. Called unguarded from the
      // catch, it turns a handled read failure into an unhandled one: the
      // screen never reaches its error state and the exception escapes into
      // whatever awaited the load.
      Magic.flush();

      Http.fake((request) {
        throw StateError('connection closed');
      });

      await controller.loadPage(1);

      expect(controller.isError, isTrue);
      expect(controller.isSuccess, isFalse);
    });
  });
  group('the last failure', () {
    test('is null before any read', () {
      expect(controller.lastFailure, isNull);
    });

    for (final int status in <int>[0, 500, 503]) {
      test('keeps the answer of a $status', () async {
        _fakeAnswer(status, <String, dynamic>{'message': 'answer of $status'});

        await controller.loadPage(1);

        final MagicResponse? response = controller.lastFailure?.response;
        expect(controller.isError, isTrue);
        expect(controller.lastFailure?.code, 'NOTIFICATIONS_FETCH_FAILED');
        expect(response?.statusCode, status);
        expect(response?.data, <String, dynamic>{
          'message': 'answer of $status',
        });
      });
    }

    test('keeps the answer of a body that cannot be decoded', () async {
      _fakeAnswer(200, <String, dynamic>{'data': 'not a list'});

      await controller.loadPage(1);

      expect(controller.lastFailure?.code, 'NOTIFICATIONS_DECODE_FAILED');
      expect(controller.lastFailure?.response?.statusCode, 200);
    });

    test('has no answer when the read threw', () async {
      Http.fake((_) => throw StateError('connection closed'));

      await controller.loadPage(1);

      expect(controller.lastFailure, isNotNull);
      expect(controller.lastFailure?.response, isNull);
    });

    test('is gone after a read that succeeds', () async {
      _fakeAnswer(503);
      await controller.loadPage(1);
      expect(controller.lastFailure, isNotNull);

      _fakeAnswer(200, <String, dynamic>{
        'data': <Map<String, dynamic>>[],
        'meta': <String, dynamic>{'current_page': 1, 'last_page': 1},
      });
      await controller.loadPage(1);

      expect(controller.isSuccess, isTrue);
      expect(controller.lastFailure, isNull);
    });

    test('is gone when the session ends', () async {
      _fakeAnswer(500);
      await controller.loadPage(1);
      expect(controller.lastFailure, isNotNull);

      await Notify.logoutPush();
      await pumpEventQueue();

      expect(controller.lastFailure, isNull);
    });

    test('of a read the previous person started is not kept', () async {
      final _GatedNetworkDriver network = _GatedNetworkDriver();
      Magic.app.setInstance('network', network);
      final Future<void> reading = controller.loadPage(1);
      await Future<void>.delayed(Duration.zero);

      await Notify.logoutPush();
      network.fail(500);
      await reading;

      expect(controller.lastFailure, isNull);
      expect(controller.isError, isFalse);
    });

    test('never prints the body of the answer', () async {
      _fakeAnswer(500, <String, dynamic>{'message': 'private words'});

      await controller.loadPage(1);

      expect('${controller.lastFailure}', isNot(contains('private words')));
    });
  });
}

/// Fakes a notification endpoint that answers [statusCode] with [data].
void _fakeAnswer(int statusCode, [Map<String, dynamic>? data]) {
  Http.fake(
    (_) => MagicResponse(
      data: data ?? <String, dynamic>{},
      statusCode: statusCode,
    ),
  );
}

/// A network driver whose reads hang until the test answers them.
///
/// The window under test only exists while a read is in the air, so the test
/// has to hold one there across a sign-out.
class _GatedNetworkDriver extends FakeNetworkDriver {
  final List<Completer<MagicResponse>> _pending = <Completer<MagicResponse>>[];

  @override
  Future<MagicResponse> get(
    String url, {
    Map<String, dynamic>? query,
    Map<String, String>? headers,
  }) {
    final Completer<MagicResponse> completer = Completer<MagicResponse>();
    _pending.add(completer);

    return completer.future;
  }

  /// Answers the oldest read still waiting with [statusCode] and no rows.
  void fail(int statusCode) {
    expect(_pending, isNotEmpty, reason: 'No read was waiting for an answer.');
    _pending
        .removeAt(0)
        .complete(
          MagicResponse(data: <String, dynamic>{}, statusCode: statusCode),
        );
  }

  /// Answers the oldest read still waiting with [rows].
  void answer(List<Map<String, dynamic>> rows) {
    expect(_pending, isNotEmpty, reason: 'No read was waiting for an answer.');
    _pending
        .removeAt(0)
        .complete(
          MagicResponse(
            data: <String, dynamic>{
              'data': rows,
              'meta': <String, dynamic>{'current_page': 2, 'last_page': 3},
            },
            statusCode: 200,
          ),
        );
  }
}
