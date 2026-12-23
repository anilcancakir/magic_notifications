import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:magic/magic.dart';
import 'package:magic_notifications/magic_notifications.dart';

import '../test_helper.dart';

/// A push driver whose permission, subscription and identity a test moves by
/// hand, announcing each move the way the platform SDK does.
class _ReportingPushDriver extends PushDriver {
  /// The two change streams the reporter watches. Broadcast because the
  /// manager attaches to them at registration and the reporter attaches
  /// beside it.
  final StreamController<PushPermissionState> _permissionChanges =
      StreamController<PushPermissionState>.broadcast();
  final StreamController<PushIdentityChange> _identityChanges =
      StreamController<PushIdentityChange>.broadcast();

  /// When true, every `login` throws the way a failed SDK call does, so the
  /// device keeps carrying nobody.
  bool failLogin = false;

  /// The platform permission this device currently holds.
  PushPermissionState permission = PushPermissionState.authorized;

  /// The subscription id the platform holds, or null for a device with no
  /// address at all.
  String? subscriptionId = 'sub-phone';

  /// The external id this fake device carries, read back the way a real SDK
  /// does so the manager's reconcile is not fooled.
  String? _externalId;

  /// Reports a permission change the way the OS does with the app open.
  void changePermission(PushPermissionState next) {
    permission = next;
    _permissionChanges.add(next);
  }

  /// Reports the SDK swapping this device's push subscription.
  void changeSubscription(String? next) {
    subscriptionId = next;
    _identityChanges.add(PushIdentityChange(subscriptionId: next));
  }

  /// Announces the first state the SDK read.
  void announceState() =>
      _identityChanges.add(const PushIdentityChange(optedIn: true));

  /// Closes both controllers, so a stream does not outlive its test.
  Future<void> dispose() async {
    await _permissionChanges.close();
    await _identityChanges.close();
  }

  @override
  String get name => 'onesignal';

  @override
  bool get isSupported => true;

  @override
  bool get isOptedIn => true;

  @override
  Future<PushPermissionState> permissionState() async => permission;

  @override
  Future<void> initialize(Map<String, dynamic> config) async {}

  @override
  Future<void> login(String externalId) async {
    if (failLogin) throw StateError('the SDK refused the login');

    _externalId = externalId;
  }

  @override
  Future<void> logout() async {
    _externalId = null;
  }

  @override
  Future<String?> currentExternalId() async => _externalId;

  @override
  Future<String?> currentSubscriptionId() async => subscriptionId;

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> optIn() async {}

  @override
  Future<void> optOut() async {}

  @override
  Future<void> setTags(Map<String, String> tags) async {}

  @override
  Future<void> removeTag(String key) async {}

  @override
  Stream<PushNotificationEvent> get onNotificationReceived =>
      const Stream<PushNotificationEvent>.empty();

  @override
  Stream<PushNotificationEvent> get onNotificationClicked =>
      const Stream<PushNotificationEvent>.empty();

  @override
  Stream<PushPermissionState> get onPermissionChanged =>
      _permissionChanges.stream;

  @override
  Stream<PushIdentityChange> get onIdentityChanged => _identityChanges.stream;
}

/// A user model the fake auth guard can hold.
class _User extends Model with Authenticatable {
  @override
  String get table => 'users';

  @override
  String get resource => 'users';

  @override
  List<String> get fillable => <String>['id'];
}

/// A network that holds every report until the test answers it.
class _HeldReports extends FakeNetworkDriver {
  final List<Completer<void>> held = <Completer<void>>[];

  /// Whether a held report loses its answer.
  bool failReports = false;

  void answer() {
    for (final Completer<void> report in held) {
      report.complete();
    }
    held.clear();
  }

  @override
  Future<MagicResponse> post(
    String url, {
    dynamic data,
    Map<String, String>? headers,
  }) async {
    if (url.endsWith('/push-state')) {
      final Completer<void> report = Completer<void>();
      held.add(report);
      await report.future;
      if (failReports) return Http.response(null, 0);
    }

    return super.post(url, data: data, headers: headers);
  }
}

/// A server that keeps one registration, and takes a release only when the
/// test lets it through.
class _LateReleases extends FakeNetworkDriver {
  final List<Completer<void>> held = <Completer<void>>[];

  /// Whether the server takes a release and its answer is lost.
  bool loseAnswers = false;

  /// The external id the server would send to on this device.
  String? registered;

  /// What was sent, in order.
  final List<String> sent = <String>[];

  /// What the server took, in order.
  final List<String> taken = <String>[];

  /// Whether a report reaches the server only once the test lets it through
  /// [heldReports].
  bool holdReports = false;

  final List<Completer<void>> heldReports = <Completer<void>>[];

  /// Whether a request sent now never reaches the server.
  bool isOffline = false;

  /// Whether the server takes a report and its answer is lost.
  bool loseReportAnswers = false;

  /// Whether a report is taken at once and its answer waits in [heldAnswers].
  bool holdAnswers = false;

  final List<Completer<void>> heldAnswers = <Completer<void>>[];

  @override
  Future<MagicResponse> post(
    String url, {
    dynamic data,
    Map<String, String>? headers,
  }) async {
    sent.add(url.endsWith('/release') ? 'release' : 'report');
    if (isOffline) return Http.response(null, 0);
    if (url.endsWith('/release')) {
      final Completer<void> release = Completer<void>();
      held.add(release);
      await release.future;
      registered = null;
      taken.add('release');
      if (loseAnswers) return Http.response(null, 0);
    } else if (url.endsWith('/push-state')) {
      if (holdReports) {
        final Completer<void> report = Completer<void>();
        heldReports.add(report);
        await report.future;
      }
      registered = (data as Map<String, dynamic>)['external_id'] as String?;
      taken.add('report');
      if (loseReportAnswers) return Http.response(null, 0);
      if (holdAnswers) {
        final Completer<void> answer = Completer<void>();
        heldAnswers.add(answer);
        await answer.future;
      }
    }

    return super.post(url, data: data, headers: headers);
  }
}

/// A guard whose token store does not answer.
class _LockedAuth extends FakeAuthManager {
  _LockedAuth(Authenticatable user) : super(user: user);

  @override
  Guard guard([String? name]) => _LockedGuard(super.guard(name));
}

class _LockedGuard implements Guard {
  _LockedGuard(this._inner);

  final Guard _inner;

  @override
  Future<String?> getToken() async => throw MagicVaultException('locked');

  @override
  bool check() => _inner.check();

  @override
  dynamic id() => _inner.id();

  @override
  ValueNotifier<int> get stateNotifier => _inner.stateNotifier;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  /// The endpoint a report is posted to, as the app configures it.
  const String reportPath = '/devices/push-state';

  /// The endpoint a sign-out releases this device through.
  const String releasePath = '/devices/push-state/release';

  setUpAll(() async {
    await initMagicForTests();
  });

  setUp(() {
    Notify.forgetDrivers();
    Config.set('notifications.push_state.report_path', reportPath);
    Config.set('notifications.push_state.release_path', releasePath);
    Config.set('notifications.push_state.external_id_prefix', null);
  });

  tearDown(() {
    Notify.forgetDrivers();
    Auth.unfake();
  });

  /// Installs [driver] as the push rail.
  _ReportingPushDriver useDriver([_ReportingPushDriver? driver]) {
    final _ReportingPushDriver installed = driver ?? _ReportingPushDriver();
    Notify.manager.setPushDriver(installed);
    addTearDown(installed.dispose);

    return installed;
  }

  /// A persisted user carrying [id].
  _User makeUser(String id) {
    return _User()
      ..fill(<String, dynamic>{'id': id})
      ..exists = true;
  }

  /// Signs [id] in on a fresh fake guard.
  void signIn(String id) {
    Auth.fake(user: makeUser(id));
  }

  /// Every report this device has posted, in order. Matched on the END of the
  /// url because the release path extends this one.
  List<Map<String, dynamic>> reports(FakeNetworkDriver network) {
    return network.recorded
        .where((entry) => entry.$1.url.endsWith(reportPath))
        .map((entry) => entry.$1.data as Map<String, dynamic>)
        .toList();
  }

  /// Every release this device has posted, in order.
  List<Map<String, dynamic>> releases(FakeNetworkDriver network) {
    return network.recorded
        .where((entry) => entry.$1.url.endsWith(releasePath))
        .map((entry) => entry.$1.data as Map<String, dynamic>)
        .toList();
  }

  /// Declares [externalId] again, which is what a starter kit does on every
  /// auth bump, and lets the reconcile pass behind it settle.
  Future<void> redeclare(String externalId) async {
    await Notify.initializePush(externalId);
    await pumpEventQueue();
  }

  /// Signs `u1` in, arms the watch and lets the declaration settle.
  Future<void> declareIdentity() async {
    signIn('u1');
    Notify.pushState.watch();
    await redeclare('user_u1');
  }

  group('configuration', () {
    test('both paths set reads as configured', () {
      expect(Notify.pushState.isConfigured, isTrue);
    });

    test('an absent report path reads as not configured', () {
      Config.set('notifications.push_state.report_path', null);

      expect(Notify.pushState.isConfigured, isFalse);
    });

    test('a blank report path reads as not configured', () {
      Config.set('notifications.push_state.report_path', '  ');

      expect(Notify.pushState.isConfigured, isFalse);
    });

    test('an absent report path sends nothing at all', () async {
      // No default path: an app whose backend has no such endpoint must not
      // be posting a 404 on every sign-in.
      Config.set('notifications.push_state.report_path', null);
      Config.set('notifications.push_state.release_path', null);
      final FakeNetworkDriver network = Http.fake();
      useDriver();

      await declareIdentity();
      await Notify.pushState.release();

      expect(
        network.recorded.where((entry) => entry.$1.url.contains('push-state')),
        isEmpty,
      );
    });

    test('an absent release path reads as not configured', () {
      Config.set('notifications.push_state.release_path', null);

      expect(Notify.pushState.isConfigured, isFalse);
    });

    test(
      'a report path without a release path reports nothing, and says so',
      () async {
        // Reporting a device that no sign-out can withdraw would leave it
        // vouching for whoever signed out last, which is worse than silence.
        Config.set('notifications.push_state.release_path', null);
        final FakeLogManager log = Log.fake();
        addTearDown(Log.unfake);
        final FakeNetworkDriver network = Http.fake();
        useDriver();
        await declareIdentity();

        await Notify.pushState.release();

        expect(
          network.recorded.where(
            (entry) => entry.$1.url.contains('push-state'),
          ),
          isEmpty,
        );
        expect(
          log.entries.where(
            (FakeLogEntry entry) => entry.message.contains('release_path'),
          ),
          hasLength(1),
        );
      },
    );

    test('the report is posted to the configured path, verbatim', () async {
      Config.set('notifications.push_state.report_path', '/me/device');
      final FakeNetworkDriver network = Http.fake();
      useDriver();

      await declareIdentity();

      expect(network.recorded.single.$1.url, '/me/device');
    });

    test(
      'a configured prefix decides which pass is the signed-in person',
      () async {
        Config.set('notifications.push_state.external_id_prefix', 'member_');
        final FakeNetworkDriver network = Http.fake();
        useDriver();
        signIn('u1');
        Notify.pushState.watch();

        await redeclare('user_u1');
        expect(reports(network), isEmpty);

        await redeclare('member_u1');
        expect(reports(network).single['external_id'], 'member_u1');
      },
    );
  });

  group('a prefix that is not the declared one', () {
    /// The lines naming the prefix key.
    Iterable<FakeLogEntry> complaints(FakeLogManager log) => log.entries.where(
      (FakeLogEntry entry) => entry.message.contains('external_id_prefix'),
    );

    for (final (String configured, String declared) in <(String, String)>[
      ('member_', 'user_u1'),
      ('user', 'user_u1'),
      ('user_', 'u1'),
    ]) {
      test('"$configured" for "$declared" is logged once', () async {
        Config.set('notifications.push_state.external_id_prefix', configured);
        final FakeLogManager log = Log.fake();
        addTearDown(Log.unfake);
        Http.fake();
        useDriver();
        signIn('u1');
        Notify.pushState.watch();

        await redeclare(declared);
        await redeclare(declared);

        expect(complaints(log), hasLength(1));
      });
    }

    test('is not read into the matching one or another person', () async {
      final FakeLogManager log = Log.fake();
      addTearDown(Log.unfake);
      Http.fake();
      useDriver();
      signIn('1');
      Notify.pushState.watch();

      await redeclare('user_1');
      await redeclare('user_11');
      await redeclare('user_2');
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(complaints(log), isEmpty);
    });
  });

  group('the report follows a reconcile pass for the signed-in person', () {
    test(
      'a pass reconciled towards user_<current id> posts one report',
      () async {
        final FakeNetworkDriver network = Http.fake();
        useDriver();
        signIn('u1');
        Notify.pushState.watch();

        await redeclare('user_u1');

        expect(reports(network), hasLength(1));
        expect(reports(network).single['external_id'], 'user_u1');
      },
    );

    test('a pass reconciled towards somebody else posts nothing', () async {
      // The server refuses a report under an alias that is not the session's,
      // so posting would buy a 422 and nothing else.
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      signIn('u1');
      Notify.pushState.watch();

      await redeclare('user_u2');

      expect(reports(network), isEmpty);
    });

    test('a pass that declares nobody posts nothing', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      signIn('u1');
      Notify.pushState.watch();

      await Notify.logoutPush();
      await pumpEventQueue();

      expect(reports(network), isEmpty);
    });

    test('a failed pass still reports', () async {
      // A converged-only trigger would leave the server vouching for
      // whatever it held before.
      final FakeNetworkDriver network = Http.fake();
      useDriver(_ReportingPushDriver()..failLogin = true);
      signIn('u1');
      Notify.pushState.watch();

      await redeclare('user_u1');

      expect(reports(network), hasLength(1));
      expect(reports(network).single['external_id'], isNull);
    });
  });

  group('the wire shape', () {
    test(
      'a signed-in device posts the package shape, not a second one',
      () async {
        final FakeNetworkDriver network = Http.fake();
        useDriver();

        await declareIdentity();

        expect(reports(network), hasLength(1));
        final Map<String, dynamic> body = reports(network).single;
        expect(body.keys.toSet(), <String>{
          'external_id',
          'subscription_id',
          'reachability',
          'captured_at',
        });
        expect(body['reachability'], 'on');
        expect(body['external_id'], 'user_u1');
        expect(body['subscription_id'], 'sub-phone');
        expect(DateTime.tryParse(body['captured_at'] as String), isNotNull);
      },
    );

    test('a sign-out names this device, and nothing else about it', () async {
      // The person comes from the SESSION on the server side, so a body naming
      // one would be a second, weaker answer to a question the token settles.
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      await Notify.pushState.release();

      expect(releases(network), hasLength(1));
      expect(releases(network).single, <String, dynamic>{
        'subscription_id': 'sub-phone',
      });
    });
  });

  group('the memo goes with the session', () {
    test('a device whose state has not moved does not post again', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();

      await declareIdentity();
      await redeclare('user_u1');

      expect(reports(network), hasLength(1));
    });

    test('a report the server refused is made again, not remembered', () async {
      final FakeNetworkDriver network = Http.fake(<String, MagicResponse>{
        reportPath: Http.response(<String, dynamic>{'message': 'nope'}, 500),
      });
      useDriver();

      await declareIdentity();
      await redeclare('user_u1');

      expect(reports(network), hasLength(2));
    });

    test(
      'a sign-out lets the next person report an identical device state',
      () async {
        // Two people share one handset, and a failing SDK leaves the device
        // carrying nobody for both, so their states are byte-identical. The
        // reset hangs off `AuthLogout`, which every sign-out path dispatches.
        final FakeNetworkDriver network = Http.fake();
        useDriver(_ReportingPushDriver()..failLogin = true);
        Auth.fake();
        Notify.pushState.watch();

        signIn('u1');
        await redeclare('user_u1');

        await Auth.logout();
        await pumpEventQueue();

        signIn('u2');
        await redeclare('user_u2');

        expect(reports(network), hasLength(2));
      },
    );

    test('the next person on a shared device reports for themselves', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      await Auth.logout();
      await Notify.logoutPush();
      await pumpEventQueue();

      signIn('u2');
      await redeclare('user_u2');

      expect(reports(network), hasLength(2));
      expect(reports(network).last['external_id'], 'user_u2');
    });

    test('a changed access token reports the same state again, once', () async {
      // A server that ties the registration to the token lost it with the old
      // one, on the same session and with no `AuthLogout` in between.
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      final _User user = makeUser('u1');
      Auth.fake();
      Notify.pushState.watch();
      await Auth.login(<String, dynamic>{'token': 'token-1'}, user);
      await redeclare('user_u1');
      expect(reports(network), hasLength(1));

      await Auth.login(<String, dynamic>{'token': 'token-2'}, user);
      await redeclare('user_u1');
      await redeclare('user_u1');

      expect(reports(network), hasLength(2));
      expect(
        reports(network).last['subscription_id'],
        reports(network).first['subscription_id'],
      );
    });

    test('a token that cannot be read does not hold up a report', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      Magic.app.setInstance('auth', _LockedAuth(makeUser('u1')));
      Notify.pushState.watch();

      await redeclare('user_u1');
      await redeclare('user_u1');

      expect(reports(network), hasLength(1));
    });

    test('a device detached at sign-out does not report itself', () async {
      // The SDK announces the logout while the session still stands, and a
      // report there would register the device that was just released.
      final FakeNetworkDriver network = Http.fake();
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();

      await Notify.pushState.release();
      await Notify.logoutPush();
      driver
        ..changeSubscription('sub-next')
        ..changePermission(PushPermissionState.denied);
      await pumpEventQueue();

      expect(Auth.check(), isTrue);
      expect(reports(network), hasLength(1));
    });

    test('forget() lets an identical state be reported again', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      Notify.pushState.forget();
      await redeclare('user_u1');

      expect(reports(network), hasLength(2));
    });

    test('a signed-out device reports nothing', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      await Auth.logout();
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(reports(network), hasLength(1));
    });
  });

  group('a device with no push driver at all', () {
    test(
      'a signed-in session posts exactly one report, marked unavailable',
      () async {
        // The package emits no reconcile pass for a driver-less build, so
        // without this the device reports nothing for the whole session.
        final FakeNetworkDriver network = Http.fake();
        signIn('u1');
        Notify.pushState.watch();
        await pumpEventQueue();

        expect(reports(network), hasLength(1));
        expect(reports(network).single['reachability'], 'unavailable');
      },
    );

    test('a second notifier bump posts nothing, the memo holds', () async {
      final FakeNetworkDriver network = Http.fake();
      signIn('u1');
      Notify.pushState.watch();
      await pumpEventQueue();

      Auth.stateNotifier.value++;
      await pumpEventQueue();

      expect(reports(network), hasLength(1));
    });

    test('a signed-out session posts nothing', () async {
      final FakeNetworkDriver network = Http.fake();
      Auth.fake();
      Notify.pushState.watch();
      await pumpEventQueue();

      expect(reports(network), isEmpty);
    });

    test('a sign-in after the watch was armed signed-out reports', () async {
      final FakeNetworkDriver network = Http.fake();
      Auth.fake();
      Notify.pushState.watch();
      await pumpEventQueue();

      // Through the same guard, so the bump lands on the notifier the watch
      // is listening to, which is what a real sign-in does.
      await Auth.login(<String, dynamic>{'token': 'token-u1'}, makeUser('u1'));
      await pumpEventQueue();

      expect(reports(network), hasLength(1));
      expect(reports(network).single['reachability'], 'unavailable');
    });
  });

  group('the device change streams are watched on their own', () {
    test('a driver attached after the watch is armed reports a revoked '
        'permission', () async {
      final FakeNetworkDriver network = Http.fake();
      await declareIdentity();

      final _ReportingPushDriver driver = useDriver();
      await pumpEventQueue();

      driver.changePermission(PushPermissionState.denied);
      await pumpEventQueue();

      expect(reports(network), hasLength(2));
      expect(reports(network).first['reachability'], 'unavailable');
      expect(reports(network).last['reachability'], 'blocked');
    });

    test('once a driver attaches, the next reconcile pass reports the real '
        'state', () async {
      final FakeNetworkDriver network = Http.fake();
      await declareIdentity();

      expect(reports(network), hasLength(1));
      expect(reports(network).single['reachability'], 'unavailable');

      useDriver();
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();

      expect(reports(network), hasLength(2));
      expect(reports(network).last['reachability'], 'on');
      expect(reports(network).last['external_id'], 'user_u1');
      expect(reports(network).last['subscription_id'], 'sub-phone');
    });

    test(
      'a driver that was already there is watched from the arming read',
      () async {
        final FakeNetworkDriver network = Http.fake();
        signIn('u1');
        final _ReportingPushDriver driver = useDriver();
        await redeclare('user_u1');

        Notify.pushState.watch();
        driver.changePermission(PushPermissionState.denied);
        await pumpEventQueue();

        expect(reports(network), hasLength(1));
        expect(reports(network).single['reachability'], 'blocked');
      },
    );

    test('a revoked permission reports itself with nobody asking', () async {
      final FakeNetworkDriver network = Http.fake();
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();

      driver.changePermission(PushPermissionState.denied);
      await pumpEventQueue();

      expect(reports(network), hasLength(2));
      expect(reports(network).last['reachability'], 'blocked');
    });

    test('a swapped subscription reports itself', () async {
      final FakeNetworkDriver network = Http.fake();
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();

      driver.changeSubscription('sub-reinstalled');
      await pumpEventQueue();

      expect(reports(network), hasLength(2));
      expect(reports(network).last['subscription_id'], 'sub-reinstalled');
    });

    test('arming twice reports a pass once', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      signIn('u1');
      Notify.pushState.watch();
      Notify.pushState.watch();

      await redeclare('user_u1');

      expect(reports(network), hasLength(1));
    });

    test('the reporter creates no periodic timer', () {
      // A poll would put one write per device per interval on the backend for
      // a fact that changes when the OS says so. Structural, because proving
      // an absence by advancing a fake clock hangs on the real event queue
      // every helper here waits on.
      final String source = File('lib/src/support/push_state_reporter.dart')
          .readAsStringSync();

      expect(source, isNot(contains('Timer.periodic')));
    });
  });

  group('release', () {
    test('a sign-in followed by a release posts once', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      await Notify.pushState.release();
      await Notify.pushState.release();

      expect(releases(network), hasLength(1));
    });

    test('two releases in the same breath post once', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();

      await Future.wait(<Future<void>>[
        Notify.pushState.release(),
        Notify.pushState.release(),
      ]);

      expect(releases(network), hasLength(1));
    });

    test('a sign-out with no device to name posts nothing', () async {
      // A build with no push at all reports `unavailable` with no subscription
      // id and has therefore never vouched for anybody.
      final FakeNetworkDriver network = Http.fake();
      await declareIdentity();

      await Notify.pushState.release();

      expect(releases(network), isEmpty);
    });

    test(
      'a driver that has stopped answering still releases its row',
      () async {
        final FakeNetworkDriver network = Http.fake();
        final _ReportingPushDriver driver = useDriver();
        await declareIdentity();

        // Assigned rather than announced, which would fire a report of its own.
        driver.subscriptionId = null;

        await Notify.pushState.release();

        expect(releases(network).single['subscription_id'], 'sub-phone');
      },
    );

    test('a signed-out session releases nothing', () async {
      final FakeNetworkDriver network = Http.fake();
      useDriver();
      await declareIdentity();
      await Auth.logout();

      await Notify.pushState.release();

      expect(releases(network), isEmpty);
    });

    test(
      'a released device is reported from scratch, not remembered',
      () async {
        final FakeNetworkDriver network = Http.fake();
        useDriver();
        await declareIdentity();

        await Notify.pushState.release();
        await redeclare('user_u1');

        expect(reports(network), hasLength(2));
        expect(reports(network).last['subscription_id'], 'sub-phone');
      },
    );

    test(
      'a device reported again after a release can be released again',
      () async {
        final FakeNetworkDriver network = Http.fake();
        useDriver();
        await declareIdentity();

        await Notify.pushState.release();
        await redeclare('user_u1');
        await Notify.pushState.release();

        expect(releases(network), hasLength(2));
      },
    );

    test(
      'a refused release leaves the memo describing what the server has',
      () async {
        final FakeNetworkDriver network = Http.fake(<String, MagicResponse>{
          releasePath: Http.response(<String, dynamic>{'message': 'nope'}, 500),
        });
        useDriver();
        await declareIdentity();

        await Notify.pushState.release();
        await redeclare('user_u1');

        expect(releases(network), hasLength(1));
        expect(reports(network), hasLength(1));
      },
    );

    test('only an accepted release takes the registration back', () async {
      Http.fake();
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();
      expect(Notify.pushState.mayBeRegistered, isTrue);

      Http.fake(<String, MagicResponse>{releasePath: Http.response(null, 0)});
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isTrue);

      Http.fake();
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isFalse);

      // The answer never came, so the server may have taken the report.
      Http.fake(<String, MagicResponse>{reportPath: Http.response(null, 0)});
      driver.changePermission(PushPermissionState.denied);
      await pumpEventQueue();
      expect(Notify.pushState.mayBeRegistered, isTrue);

      final FakeNetworkDriver network = Http.fake();
      await Notify.pushState.release();
      expect(releases(network), hasLength(1));
      expect(Notify.pushState.mayBeRegistered, isFalse);
    });

    test('a device with no subscription has no registration left', () async {
      Http.fake();
      final _ReportingPushDriver driver = useDriver()..subscriptionId = null;
      await declareIdentity();

      // Until the SDK has said what it holds, an empty id is not an answer.
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isTrue);

      driver.announceState();
      await pumpEventQueue();
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isFalse);
    });

    test('a report that overlaps a release leaves it open', () async {
      final _HeldReports network = _HeldReports();
      Magic.app.setInstance('network', network);
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();
      expect(network.held, hasLength(1));

      // Sent before the release: the server may take it after.
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isTrue);
      network.answer();
      await pumpEventQueue();
      expect(Notify.pushState.mayBeRegistered, isTrue);

      // Nothing in the air: this one settles it.
      await Notify.pushState.release();
      expect(Notify.pushState.mayBeRegistered, isFalse);

      // Begun after it: open again before the answer.
      driver.changePermission(PushPermissionState.denied);
      await Future<void>.delayed(Duration.zero);
      expect(Notify.pushState.mayBeRegistered, isTrue);
      network.answer();
    });

    test('a report that overlaps a release of no subscription does '
        'too', () async {
      final _HeldReports network = _HeldReports();
      Magic.app.setInstance('network', network);
      final _ReportingPushDriver driver = useDriver();
      await declareIdentity();
      driver.announceState();
      await pumpEventQueue();
      driver.subscriptionId = null;

      // The report in the air names the id the device had a moment ago.
      await Notify.pushState.release();
      network.failReports = true;
      network.answer();
      await pumpEventQueue();

      expect(Notify.pushState.mayBeRegistered, isTrue);
    });

    for (final bool loseAnswers in <bool>[false, true]) {
      for (final String next in <String>['u1', 'u2']) {
        test('one the server takes after the report of $next leaves $next '
            'registered${loseAnswers ? ', its answer lost' : ''}', () async {
          final _LateReleases network = _LateReleases()
            ..loseAnswers = loseAnswers;
          Magic.app.setInstance('network', network);
          useDriver();
          await declareIdentity();
          expect(network.registered, 'user_u1');

          final Future<void> release = Notify.pushState.release();
          await pumpEventQueue();
          await Notify.logoutPush();
          await Auth.logout();
          signIn(next);
          await redeclare('user_$next');
          expect(network.registered, 'user_$next');

          network.held.single.complete();
          await release;
          await pumpEventQueue();

          expect(network.registered, 'user_$next');
        });
      }
    }

    test('one that ends in the sign-out of the next person brings nobody '
        'back', () async {
      final _LateReleases network = _LateReleases();
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();

      final Future<void> first = Notify.pushState.release();
      await pumpEventQueue();
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u2');
      await redeclare('user_u2');

      // `u2` signs out too, with a request of their own.
      final Future<void> second = Notify.pushState.release();
      await pumpEventQueue();
      expect(network.held, hasLength(2));
      network.held.first.complete();
      await first;
      await pumpEventQueue();
      expect(network.taken, <String>['report', 'report', 'release']);

      network.held.last.complete();
      await second;
      await Notify.logoutPush();
      await Auth.logout();
      await pumpEventQueue();
      expect(network.registered, isNull);
    });

    test('one that ends two sessions later still reports the person of '
        'now', () async {
      final _LateReleases network = _LateReleases();
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();

      final Future<void> first = Notify.pushState.release();
      await pumpEventQueue();
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u2');
      await redeclare('user_u2');
      final Future<void> second = Notify.pushState.release();
      await pumpEventQueue();
      network.held.last.complete();
      await second;
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u3');
      await redeclare('user_u3');

      network.held.first.complete();
      await first;
      await pumpEventQueue();
      expect(network.registered, 'user_u3');
    });

    test('a report answered around the end of a late release does not hide '
        'the repair', () async {
      for (int offset = 0; offset < 24; offset++) {
        for (final bool answerFirst in <bool>[true, false]) {
          Notify.forgetDrivers();
          final _LateReleases network = _LateReleases();
          Magic.app.setInstance('network', network);
          useDriver();
          await declareIdentity();
          final Future<void> release = Notify.pushState.release();
          await pumpEventQueue();
          await Notify.logoutPush();
          await Auth.logout();

          network.holdAnswers = true;
          signIn('u1');
          await redeclare('user_u1');
          expect(network.heldAnswers, hasLength(1));
          network.holdAnswers = false;

          final Completer<void> answer = network.heldAnswers.single;
          final Completer<void> released = network.held.single;
          (answerFirst ? answer : released).complete();
          for (int turn = 0; turn < offset; turn++) {
            await Future<void>.value();
          }
          (answerFirst ? released : answer).complete();
          await release;
          await pumpEventQueue();

          expect(
            network.registered,
            'user_u1',
            reason: '$offset turns, the answer first: $answerFirst',
          );
        }
      }
    });

    test('a report of the last session does not answer for the next '
        'one', () async {
      for (int offset = 0; offset < 24; offset++) {
        Notify.forgetDrivers();
        final _LateReleases network = _LateReleases()..holdAnswers = true;
        Magic.app.setInstance('network', network);
        useDriver();
        await declareIdentity();
        final Completer<void> answer = network.heldAnswers.single;
        network.holdAnswers = false;

        final Future<void> release = Notify.pushState.release();
        await pumpEventQueue();
        network.held.single.complete();
        await release;
        await Notify.logoutPush();
        await Auth.logout();
        expect(network.registered, isNull);

        signIn('u1');
        final Future<void> arriving = Notify.initializePush('user_u1');
        for (int turn = 0; turn < offset; turn++) {
          await Future<void>.value();
        }
        answer.complete();
        await arriving;
        await pumpEventQueue();

        expect(network.registered, 'user_u1', reason: '$offset turns');
      }
    });

    for (final bool loseAnswer in <bool>[false, true]) {
      test('a report the server takes after the next person leaves them '
          'registered${loseAnswer ? ', its answer lost' : ''}', () async {
        final _LateReleases network = _LateReleases()..holdReports = true;
        Magic.app.setInstance('network', network);
        useDriver();
        await declareIdentity();
        final Completer<void> late = network.heldReports.single;
        network.holdReports = false;

        await Notify.logoutPush();
        await Auth.logout();
        signIn('u2');
        await redeclare('user_u2');
        expect(network.registered, 'user_u2');

        network.loseReportAnswers = loseAnswer;
        late.complete();
        // The lost answer is the late one's alone.
        await Future<void>.value();
        network.loseReportAnswers = false;
        await pumpEventQueue();

        expect(network.registered, 'user_u2');
        expect(network.taken, <String>['report', 'report', 'report']);
      });
    }

    test('a repair that fails offline is owed to the next pass', () async {
      final _LateReleases network = _LateReleases()..holdReports = true;
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();
      final Completer<void> late = network.heldReports.single;
      network.holdReports = false;
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u2');
      await redeclare('user_u2');

      network
        ..isOffline = true
        ..loseReportAnswers = true;
      late.complete();
      await pumpEventQueue();
      expect(network.sent, hasLength(3));
      expect(network.registered, 'user_u1');

      network
        ..isOffline = false
        ..loseReportAnswers = false;
      await redeclare('user_u2');
      expect(network.registered, 'user_u2');

      await redeclare('user_u2');
      expect(network.sent, hasLength(4));
    });

    test('a repair a refused release held back is owed to the next '
        'pass', () async {
      final _LateReleases network = _LateReleases()..holdReports = true;
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();
      final Completer<void> late = network.heldReports.single;
      network.holdReports = false;
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u2');
      await redeclare('user_u2');

      network.isOffline = true;
      await Notify.pushState.release();
      late.complete();
      await pumpEventQueue();
      expect(network.registered, 'user_u1');

      network.isOffline = false;
      await redeclare('user_u2');
      expect(network.registered, 'user_u2');
    });

    // One begun after the release was asked for is sent, and leaves the
    // registration open: see the overlap tests above.
    test('a report begun before a release is asked for and not sent yet is '
        'dropped', () async {
      int dropped = 0;
      // The driver's stream delivers its change in the first turn.
      for (int offset = 1; offset < 16; offset++) {
        Notify.forgetDrivers();
        final _LateReleases network = _LateReleases();
        Magic.app.setInstance('network', network);
        final _ReportingPushDriver driver = useDriver();
        await declareIdentity();

        driver.changePermission(PushPermissionState.denied);
        for (int turn = 0; turn < offset; turn++) {
          await Future<void>.value();
        }
        final int sentBefore = network.sent.length;
        final Future<void> release = Notify.pushState.release();
        await pumpEventQueue();
        network.held.single.complete();
        await release;

        expect(network.sent.skip(sentBefore), <String>[
          'release',
        ], reason: 'after $offset turns');
        if (sentBefore == 1) dropped++;
      }
      expect(dropped, greaterThan(1));
    });

    test('a late report repairs nothing in a sign-out', () async {
      final _LateReleases network = _LateReleases()..holdReports = true;
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();
      final Completer<void> late = network.heldReports.single;
      network.holdReports = false;
      await Notify.logoutPush();
      await Auth.logout();
      signIn('u2');
      await redeclare('user_u2');

      final Future<void> release = Notify.pushState.release();
      await pumpEventQueue();
      late.complete();
      await pumpEventQueue();
      network.held.single.complete();
      await release;
      await pumpEventQueue();

      expect(network.taken, <String>['report', 'report', 'release']);
      expect(Notify.pushState.mayBeRegistered, isTrue);
    });

    test('one cut off by a reset repairs nothing after it', () async {
      final _LateReleases network = _LateReleases();
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();
      final Future<void> release = Notify.pushState.release();
      await pumpEventQueue();

      Notify.forgetDrivers();
      useDriver();
      signIn('u2');
      Notify.pushState.watch();
      await redeclare('user_u2');
      network.held.single.complete();
      await release;
      await pumpEventQueue();

      expect(network.taken, <String>['report', 'report', 'release']);
    });

    test('one that ends after its own session registers nobody', () async {
      final _LateReleases network = _LateReleases();
      Magic.app.setInstance('network', network);
      useDriver();
      await declareIdentity();

      final Future<void> release = Notify.pushState.release();
      await pumpEventQueue();
      await Notify.logoutPush();
      await Auth.logout();
      network.held.single.complete();
      await release;
      await pumpEventQueue();

      expect(network.registered, isNull);
    });

    test('a refused release can be tried again', () async {
      final FakeNetworkDriver network = Http.fake(<String, MagicResponse>{
        releasePath: Http.response(<String, dynamic>{'message': 'nope'}, 500),
      });
      useDriver();
      await declareIdentity();

      await Notify.pushState.release();
      await Notify.pushState.release();

      expect(releases(network), hasLength(2));
    });
  });
}
