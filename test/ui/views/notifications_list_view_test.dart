import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:magic/magic.dart';
import 'package:magic_notifications/src/facades/notify.dart';
import 'package:magic_notifications/src/http/notifications_list_controller.dart';
import 'package:magic_notifications/src/ui/notifications_page_header.dart';
import 'package:magic_notifications/src/ui/views/notifications_list_view.dart';

import '../../test_helper.dart';

/// Feeds the translator a literal map so the view lays out real labels.
///
/// A widget test that renders a label needs its language keys loaded, or the
/// raw key is what gets measured and a failure says nothing about the widget.
class _MapTranslationLoader implements TranslationLoader {
  const _MapTranslationLoader(this.sentences);

  final Map<String, dynamic> sentences;

  @override
  Future<Map<String, dynamic>> load(Locale locale) async => sentences;
}

void main() {
  setUpAll(() async {
    await initMagicForTests();

    Translator.instance.setLoader(
      const _MapTranslationLoader(<String, dynamic>{
        'notifications.title': 'Notifications',
        'notifications.list_subtitle': 'Everything we sent you',
        'notifications.mark_all_read': 'Mark all as read',
        'notifications.load_failed': 'Could not load notifications',
        'notifications.empty': 'Nothing here yet',
        'notifications.delete': 'Delete notification',
        'notifications.delete_failed': 'Could not delete it',
        'common.page_of': 'Page :current of :total',
      }),
    );

    await Translator.instance.load(const Locale('en'));
  });

  setUp(() {
    // The controller behind this screen is a Magic singleton, so the page a
    // previous case paged to would otherwise survive into the next one.
    Magic.delete<NotificationsListController>();
    // The manager is a process static, so its in-flight reads and registrations
    // would otherwise leak into the next case.
    Notify.manager.forgetDrivers();
  });

  tearDown(() {
    Http.unfake();
  });

  Widget wrap(Widget child) {
    return MaterialApp(
      home: WindTheme(
        data: WindThemeData(),
        child: Scaffold(body: SizedBox(width: 1024, height: 900, child: child)),
      ),
    );
  }

  /// Fakes the paginated notifications endpoint with [data] and one page of
  /// results, so the widget's `initState` fetch resolves deterministically.
  void fakeNotifications(List<Map<String, dynamic>> data) {
    Http.fake((request) {
      return MagicResponse(
        data: <String, dynamic>{
          'data': data,
          'meta': <String, dynamic>{
            'current_page': 1,
            'last_page': 1,
            'per_page': 15,
            'total': data.length,
          },
        },
        statusCode: 200,
      );
    });
  }

  /// Fakes the endpoint with [lastPage] pages, answering the page the request
  /// actually asked for, so paging forward changes what the screen reads back.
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

  Map<String, dynamic> makeNotificationMap({
    required String id,
    required String title,
    required String body,
    bool isRead = false,
    String? actionUrl,
  }) {
    return <String, dynamic>{
      'id': id,
      'type': 'monitor_down',
      'data': {'title': title, 'body': body, 'action_url': ?actionUrl},
      'read_at': isRead ? DateTime.now().toIso8601String() : null,
      'created_at': DateTime.now().toIso8601String(),
    };
  }

  testWidgets('renders loading state before the first fetch resolves', (
    tester,
  ) async {
    fakeNotifications(const []);

    await tester.pumpWidget(wrap(const NotificationsListView()));

    expect(find.byType(CircularProgressIndicator), findsNothing);

    final WIcon spinner = tester.widget<WIcon>(
      find.byWidgetPredicate(
        (Widget widget) =>
            widget is WIcon &&
            (widget.className ?? '').contains('animate-spin'),
      ),
    );

    expect(spinner.className, contains('text-fg-muted'));
  });

  testWidgets('the loading state announces itself as a loading spinner', (
    tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();

    try {
      fakeNotifications(const []);

      await tester.pumpWidget(wrap(const NotificationsListView()));

      expect(
        publishedSemanticsNodes(tester).where(
          (SemanticsData node) => node.role == SemanticsRole.loadingSpinner,
        ),
        hasLength(1),
      );
    } finally {
      handle.dispose();
    }
  });

  testWidgets('renders empty state with icon and message', (tester) async {
    fakeNotifications(const []);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byIcon(Icons.notifications_off_outlined), findsOneWidget);
    expect(find.text('Nothing here yet'), findsOneWidget);
  });

  testWidgets('centres the empty state in the width of its card', (
    tester,
  ) async {
    fakeNotifications(const []);

    await tester.pumpWidget(
      wrap(const NotificationsListView(contentClassName: '')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // With no padding the card spans the view, so the two share a centre. The
    // icon used to sit near the card's left edge: the inner column shrank to
    // its content and `items-center` centred within that alone.
    final double cardCentre = tester
        .getCenter(find.byType(NotificationsListView))
        .dx;
    final double iconCentre = tester
        .getCenter(find.byIcon(Icons.notifications_off_outlined))
        .dx;
    final double messageCentre = tester
        .getCenter(find.text('Nothing here yet'))
        .dx;

    expect(iconCentre, closeTo(cardCentre, 1));
    expect(messageCentre, closeTo(cardCentre, 1));
  });

  testWidgets('renders the error state, not the empty state, on a failure', (
    tester,
  ) async {
    Http.fake((request) {
      return MagicResponse(data: <String, dynamic>{}, statusCode: 500);
    });

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // "Nothing here yet" on a backend that never answered is the worst
    // possible wording for the failure it hides: it is what sends an on-call
    // engineer back to sleep past an alert nobody could fetch.
    expect(find.text('Could not load notifications'), findsOneWidget);
    expect(find.text('Nothing here yet'), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
  });

  testWidgets('renders the error state when the transport fails', (
    tester,
  ) async {
    Http.fake((request) {
      throw StateError('connection closed');
    });

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Could not load notifications'), findsOneWidget);
    expect(find.text('Nothing here yet'), findsNothing);
  });

  testWidgets('renders notification items with title and body', (tester) async {
    fakeNotifications([
      makeNotificationMap(
        id: '1',
        title: 'Monitor Down',
        body: 'Your monitor is down',
      ),
    ]);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Monitor Down'), findsOneWidget);
    expect(find.text('Your monitor is down'), findsOneWidget);
  });

  testWidgets('a delete that throws is handled, not left to the gesture', (
    tester,
  ) async {
    // `deleteNotification` rethrows a failed request now, so the row's `onTap`
    // is the boundary: unhandled, the throw escapes into the gesture callback
    // and Flutter reports it as a framework error while the person still sees
    // nothing about the delete that did not happen.
    fakeNotifications([
      makeNotificationMap(id: '1', title: 'Monitor Down', body: 'Body'),
    ]);

    int attempts = 0;

    await tester.pumpWidget(
      wrap(
        NotificationsListView(
          onDelete: (String id) async {
            attempts++;

            throw StateError('delete refused');
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(attempts, 1);
    expect(
      tester.takeException(),
      isNull,
      reason: 'the view caught it rather than letting the gesture report it',
    );
    expect(find.text('Monitor Down'), findsOneWidget);
  });

  testWidgets('a declined delete costs no reload', (tester) async {
    // The list is a separately paginated fetch, so a real delete has to be
    // followed by a reload. The row used to reload after EVERY tap, because
    // `onDelete` returned nothing and there was no way to tell a delete from a
    // host that had asked and been told no. A `magic_starter` app asks for
    // confirmation, so declining one cost a full GET for a list that had not
    // changed.
    int fetches = 0;

    Http.fake((request) {
      fetches++;

      return MagicResponse(
        data: <String, dynamic>{
          'data': <Map<String, dynamic>>[
            makeNotificationMap(id: '1', title: 'Monitor Down', body: 'Body'),
          ],
          'meta': <String, dynamic>{
            'current_page': 1,
            'last_page': 1,
            'per_page': 15,
            'total': 1,
          },
        },
        statusCode: 200,
      );
    });

    await tester.pumpWidget(
      wrap(
        NotificationsListView(
          // What a declined confirmation dialog looks like from here.
          onDelete: (String id) async => false,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final int afterMount = fetches;
    expect(afterMount, greaterThan(0), reason: 'the mount fetch must have run');

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(
      fetches,
      afterMount,
      reason: 'declining cost a request for a list that did not change',
    );
    expect(find.text('Monitor Down'), findsOneWidget);
  });

  testWidgets('a completed delete does reload', (tester) async {
    // The other half, and the reason the reload cannot simply be dropped: a
    // row leaving page one pulls one up from page two, which only the server
    // can answer.
    int fetches = 0;

    Http.fake((request) {
      fetches++;

      return MagicResponse(
        data: <String, dynamic>{
          'data': <Map<String, dynamic>>[
            makeNotificationMap(id: '1', title: 'Monitor Down', body: 'Body'),
          ],
          'meta': <String, dynamic>{
            'current_page': 1,
            'last_page': 1,
            'per_page': 15,
            'total': 1,
          },
        },
        statusCode: 200,
      );
    });

    await tester.pumpWidget(
      wrap(NotificationsListView(onDelete: (String id) async => true)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final int afterMount = fetches;

    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(fetches, greaterThan(afterMount));
  });

  group('tap-through', () {
    /// Mounts the view over one notification carrying [actionUrl], taps its row
    /// and answers what the tap handed to `onNavigate` and how many index
    /// requests the screen made after the mount.
    Future<({List<String> navigated, int refetches})> tapRow(
      WidgetTester tester, {
      String? actionUrl,
    }) async {
      int fetches = 0;

      Http.fake((request) {
        fetches++;

        return MagicResponse(
          data: <String, dynamic>{
            'data': <Map<String, dynamic>>[
              makeNotificationMap(
                id: '1',
                title: 'Monitor Down',
                body: 'Body',
                actionUrl: actionUrl,
              ),
            ],
            'meta': <String, dynamic>{
              'current_page': 1,
              'last_page': 1,
              'per_page': 15,
              'total': 1,
            },
          },
          statusCode: 200,
        );
      });

      final List<String> navigated = <String>[];

      await tester.pumpWidget(
        wrap(
          NotificationsListView(
            onMarkAsRead: (String id) async {},
            onNavigate: navigated.add,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final int afterMount = fetches;
      expect(
        afterMount,
        greaterThan(0),
        reason: 'the mount fetch must have run',
      );

      await tester.tap(find.text('Monitor Down'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      return (navigated: navigated, refetches: fetches - afterMount);
    }

    testWidgets('navigates to an in-app path', (tester) async {
      final result = await tapRow(tester, actionUrl: '/x');

      expect(result.navigated, <String>['/x']);
      expect(result.refetches, 0);
    });

    testWidgets('does not navigate with a URL, and reloads instead', (
      tester,
    ) async {
      final result = await tapRow(tester, actionUrl: 'https://evil.example/x');

      expect(result.navigated, isEmpty);
      expect(result.refetches, greaterThan(0));
    });

    testWidgets('does not navigate with a protocol-relative host', (
      tester,
    ) async {
      final result = await tapRow(tester, actionUrl: '//evil.example/x');

      expect(result.navigated, isEmpty);
      expect(result.refetches, greaterThan(0));
    });

    testWidgets('reloads when the notification has no action URL', (
      tester,
    ) async {
      final result = await tapRow(tester);

      expect(result.navigated, isEmpty);
      expect(result.refetches, greaterThan(0));
    });
  });

  testWidgets('the delete control answers a tap anywhere in 44 by 44', (
    tester,
  ) async {
    fakeNotifications([
      makeNotificationMap(id: '1', title: 'Monitor Down', body: 'Body'),
    ]);

    int asked = 0;
    await tester.pumpWidget(
      wrap(
        NotificationsListView(
          onDelete: (String id) async {
            asked++;

            return false;
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final Offset centre = tester.getCenter(find.byIcon(Icons.delete_outline));
    for (final Offset edge in const <Offset>[
      Offset(-21.5, 0),
      Offset(21.5, 0),
      Offset(0, -21.5),
      Offset(0, 21.5),
    ]) {
      asked = 0;
      await tester.tapAt(centre + edge);
      await tester.pump();

      expect(asked, 1, reason: 'a tap $edge from the glyph');
    }
  });

  testWidgets('the delete control has an accessible name', (tester) async {
    // The control is a bare glyph, so without a semantic label a screen reader
    // announced "button" on every row with nothing saying what it does, and an
    // E2E driver had no handle to resolve it by.
    fakeNotifications([
      makeNotificationMap(id: '1', title: 'Monitor Down', body: 'Body'),
    ]);

    await tester.pumpWidget(
      wrap(NotificationsListView(onDelete: (String id) async => true)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Read the annotation off the widget tree rather than through
    // `find.bySemanticsLabel`: that finder resolves against
    // `renderObject.debugSemantics`, which is only populated once the
    // semantics pipeline has run, and it answers "none found" rather than
    // complaining when it has not. So it reports zero whether or not the
    // label is there, which is a green test in reverse.
    final Iterable<Semantics> annotations = tester
        .widgetList<Semantics>(
          find.ancestor(
            of: find.byIcon(Icons.delete_outline),
            matching: find.byType(Semantics),
          ),
        )
        .where((Semantics node) => node.properties.label != null);

    expect(
      annotations.map((Semantics node) => node.properties.label),
      contains('Delete notification'),
    );
  });

  testWidgets('renders the mark-all-as-read button when unread items exist', (
    tester,
  ) async {
    fakeNotifications([
      makeNotificationMap(id: '1', title: 'Unread', body: 'Body'),
    ]);

    await tester.pumpWidget(
      wrap(NotificationsListView(onMarkAllAsRead: () async {})),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Mark all as read'), findsOneWidget);
  });

  group('the mark-all label colour', () {
    /// Mounts the list with one unread row under [theme] and returns the
    /// colour the mark-all label paints.
    Future<Color?> markAllLabelColour(
      WidgetTester tester,
      WindThemeData theme,
    ) async {
      fakeNotifications([
        makeNotificationMap(id: '1', title: 'Unread', body: 'Body'),
      ]);

      await tester.pumpWidget(
        MaterialApp(
          home: WindTheme(
            data: theme,
            child: Scaffold(
              body: SizedBox(
                width: 1024,
                height: 900,
                child: NotificationsListView(onMarkAllAsRead: () async {}),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      final RichText label = tester.widget<RichText>(
        find.descendant(
          of: find.byType(WButton),
          matching: find.byType(RichText),
        ),
      );

      return label.text.style?.color;
    }

    testWidgets('follows the host on-primary role over a light brand', (
      tester,
    ) async {
      // A dark on-primary is what a light brand needs: a fixed white would
      // vanish on this fill.
      final Color? colour = await markAllLabelColour(
        tester,
        WindThemeData(
          aliases: <String, String>{
            'bg-primary': 'bg-[#FDE68A]',
            'text-on-primary': 'text-[#101010]',
          },
        ),
      );

      expect(colour, const Color(0xFF101010));
    });

    testWidgets('stays white when the host defines no on-primary role', (
      tester,
    ) async {
      final Color? colour = await markAllLabelColour(tester, WindThemeData());

      expect(colour, const Color(0xFFFFFFFF));
    });
  });

  testWidgets('publishes its state through the container', (tester) async {
    fakePages(lastPage: 1);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // The seam the screen was missing: a host wrapping this view, or a test
    // asserting what it fetched, reaches the state through the container
    // instead of through a private widget state nothing can address.
    final NotificationsListController controller =
        Magic.find<NotificationsListController>();

    expect(controller.isSuccess, isTrue);
    expect(controller.currentPage, 1);
    expect(controller.pageNotifier.value?.data, hasLength(1));
  });

  testWidgets('keeps the page the user paged to across a remount', (
    tester,
  ) async {
    fakePages(lastPage: 2);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Page 1 of 2'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Item on page 2'), findsOneWidget);

    // A host shell rebuilds this screen on every navigation back to it, and a
    // screen holding its page in widget state forgets it: the user lands back
    // on page 1 with no way to tell why. The page belongs to the controller.
    await tester.pumpWidget(wrap(const SizedBox.shrink()));
    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Item on page 2'), findsOneWidget);
    expect(find.text('Page 2 of 2'), findsOneWidget);
  });

  testWidgets('renders the header slot when registered', (tester) async {
    Notify.view.slot(
      'notifications.list',
      'header',
      (context) => const Text('Custom Header'),
    );
    addTearDown(() {
      Notify.view.slot(
        'notifications.list',
        'header',
        (context) => const SizedBox.shrink(),
      );
    });

    fakeNotifications(const []);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Custom Header'), findsOneWidget);
  });

  testWidgets('renders the footer slot when registered', (tester) async {
    Notify.view.slot(
      'notifications.list',
      'footer',
      (context) => const Text('Custom Footer'),
    );
    addTearDown(() {
      Notify.view.slot(
        'notifications.list',
        'footer',
        (context) => const SizedBox.shrink(),
      );
    });

    fakeNotifications(const []);

    await tester.pumpWidget(wrap(const NotificationsListView()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('Custom Footer'), findsOneWidget);
  });

  group('content padding', () {
    /// The left edge of the page title, which is what an eye compares against
    /// the neighbouring page.
    double titleLeft(WidgetTester tester) {
      return tester.getRect(find.text('Notifications')).left;
    }

    testWidgets('a standalone mount pads its own content', (tester) async {
      fakeNotifications(const []);

      await tester.pumpWidget(wrap(const NotificationsListView()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // `p-4` on a 1024-wide box, so the content starts one 16px step in.
      expect(titleLeft(tester), 16.0);
    });

    testWidgets('an empty contentClassName pads nothing', (tester) async {
      // What `magic_starter` passes, because its `MSPageContainer` already
      // carries the host's edge margins. Left at the default the two pad the
      // same edge and this page sits twice as far from the display as every
      // one of its neighbours. This is the screen that host mounts by default,
      // so it is the one a reader meets first.
      fakeNotifications(const []);

      await tester.pumpWidget(
        wrap(const NotificationsListView(contentClassName: '')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(titleLeft(tester), 0.0);
    });
  });

  group('headerBuilder', () {
    const Key hostHeaderKey = Key('host-header');

    /// A host header that draws the actions it is handed and nothing else, so
    /// any title text on screen can only have come from the view itself.
    Widget hostHeader(
      NotificationsPageHeader header,
      void Function(NotificationsPageHeader header) onBuild,
    ) {
      onBuild(header);

      return Column(key: hostHeaderKey, children: header.actions);
    }

    testWidgets('hands its title and subtitle over and draws neither', (
      tester,
    ) async {
      fakeNotifications([
        makeNotificationMap(id: '1', title: 'Unread', body: 'Body'),
      ]);
      NotificationsPageHeader? received;

      await tester.pumpWidget(
        wrap(
          NotificationsListView(
            onMarkAllAsRead: () async {},
            headerBuilder: (context, header) =>
                hostHeader(header, (h) => received = h),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(received, isNotNull);
      expect(received!.title, 'Notifications');
      expect(received!.subtitle, 'Everything we sent you');
      expect(received!.backLabel, isNull);
      expect(received!.backRoute, isNull);
      expect(find.text('Notifications'), findsNothing);
      expect(find.text('Everything we sent you'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(hostHeaderKey),
          matching: find.text('Mark all as read'),
        ),
        findsOneWidget,
      );
      // The rows still render below the host's header.
      expect(find.text('Unread'), findsOneWidget);
    });

    testWidgets('hands over no action when nothing is unread', (tester) async {
      fakeNotifications([
        makeNotificationMap(id: '1', title: 'Read', body: 'Body', isRead: true),
      ]);
      NotificationsPageHeader? received;

      await tester.pumpWidget(
        wrap(
          NotificationsListView(
            onMarkAllAsRead: () async {},
            headerBuilder: (context, header) =>
                hostHeader(header, (h) => received = h),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(received, isNotNull);
      expect(received!.actions, isEmpty);
      expect(find.text('Mark all as read'), findsNothing);
    });

    testWidgets('the action it hands over still marks everything read', (
      tester,
    ) async {
      fakeNotifications([
        makeNotificationMap(id: '1', title: 'Unread', body: 'Body'),
      ]);
      var markAllCalls = 0;

      await tester.pumpWidget(
        wrap(
          NotificationsListView(
            onMarkAllAsRead: () async => markAllCalls++,
            headerBuilder: (context, header) => hostHeader(header, (_) {}),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Mark all as read'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(markAllCalls, 1);
    });
  });
}
