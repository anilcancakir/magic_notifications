import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:magic/magic.dart';
import 'package:magic_notifications/magic_notifications.dart';
import 'package:magic_notifications/src/support/sign_out_opt_out.dart';

import '../test_helper.dart';

/// What the platform SDK keeps on the handset, so a test can restart the app
/// (a new driver) on the same device.
class _Device {
  /// Whether `optOut()` was called last, whatever the permission says.
  bool disabled = false;

  /// The OS permission.
  PushPermissionState permission = PushPermissionState.authorized;

  /// The identity the SDK's local user carries.
  String? externalId;
}

/// A push driver that opts in and out the way OneSignal does: `isOptedIn` is
/// the permission AND the switch, and each change is announced.
class _SwitchingPushDriver extends PushDriver {
  _SwitchingPushDriver(this.device);

  final _Device device;

  /// Every `optIn` and `optOut`, in order.
  final List<String> switches = <String>[];

  /// When set, `optOut` waits on it.
  Completer<void>? optOutGate;

  /// When set, `optOut` throws it.
  Object? optOutError;

  /// When set, `optIn` throws it.
  Object? optInError;

  /// Whether the SDK came up.
  bool ready = true;

  final StreamController<PushPermissionState> _permissions =
      StreamController<PushPermissionState>.broadcast();
  final StreamController<PushIdentityChange> _identities =
      StreamController<PushIdentityChange>.broadcast();

  /// Answers the OS permission, the way a dialog or the settings page does.
  void changePermission(PushPermissionState next) {
    device.permission = next;
    _permissions.add(next);
    _announce();
  }

  void _announce() => _identities.add(PushIdentityChange(optedIn: isOptedIn));

  @override
  String get name => 'switching';

  @override
  bool get isSupported => true;

  @override
  bool get isInitialized => ready;

  @override
  bool get isOptedIn =>
      ready &&
      !device.disabled &&
      (device.permission == PushPermissionState.authorized ||
          device.permission == PushPermissionState.provisional);

  @override
  Future<PushPermissionState> permissionState() async => device.permission;

  @override
  Future<void> initialize(Map<String, dynamic> config) async {}

  @override
  Future<void> login(String externalId) async => device.externalId = externalId;

  @override
  Future<void> logout() async => device.externalId = null;

  @override
  Future<String?> currentExternalId() async => device.externalId;

  @override
  Future<String?> currentSubscriptionId() async => 'sub-phone';

  @override
  Future<bool> requestPermission() async => true;

  @override
  Future<void> optIn() async {
    switches.add('optIn');
    if (optInError case final Object error) throw error;
    device.disabled = false;
    _announce();
  }

  @override
  Future<void> optOut() async {
    switches.add('optOut');
    await optOutGate?.future;
    if (optOutError case final Object error) throw error;
    device.disabled = true;
    _announce();
  }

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
  Stream<PushPermissionState> get onPermissionChanged => _permissions.stream;

  @override
  Stream<PushIdentityChange> get onIdentityChanged => _identities.stream;
}

class _User extends Model with Authenticatable {
  @override
  String get table => 'users';

  @override
  String get resource => 'users';

  @override
  List<String> get fillable => <String>['id'];
}

void main() {
  const String reportPath = '/devices/push-state';
  const String releasePath = '/devices/push-state/release';

  late _Device device;
  late _SwitchingPushDriver driver;
  late FakeNetworkDriver network;

  setUpAll(() async {
    await initMagicForTests();
  });

  /// Puts the app on a network that answers, or on none.
  void goOnline({required bool online}) {
    network = Http.fake(
      online
          ? null
          : <String, MagicResponse>{
              reportPath: Http.response(null, 0),
              releasePath: Http.response(null, 0),
            },
    );
  }

  /// Starts the app on [device]: a fresh manager over the same vault.
  void launch() {
    Notify.forgetDrivers();
    driver = _SwitchingPushDriver(device);
    Notify.manager.setPushDriver(driver);
  }

  setUp(() {
    Config.set('notifications.push_state.report_path', reportPath);
    Config.set('notifications.push_state.release_path', releasePath);
    Vault.fake();
    device = _Device();
    goOnline(online: true);
    launch();
  });

  tearDown(() {
    Notify.forgetDrivers();
    Auth.unfake();
    Vault.unfake();
    Config.set('notifications.push_state.report_path', null);
    Config.set('notifications.push_state.release_path', null);
  });

  Future<void> signIn(String id) async {
    Auth.fake(
      user: _User()
        ..fill(<String, dynamic>{'id': id})
        ..exists = true,
    );
    Notify.pushState.watch();
    await Notify.initializePush('user_$id');
    await pumpEventQueue();
  }

  /// The order a sign-out runs in: release, detach, then drop the token.
  Future<void> signOut() async {
    await Notify.pushState.release();
    await Notify.logoutPush();
    await Auth.logout();
    await pumpEventQueue();
  }

  Iterable<dynamic> reports() => network.recorded
      .where((entry) => entry.$1.url.endsWith(reportPath))
      .map((entry) => entry.$1.data);

  group('a sign-out whose release did not reach the server', () {
    test('opts the device out, and the next sign-in opts in and '
        'reports', () async {
      await signIn('u1');
      goOnline(online: false);

      await signOut();

      expect(driver.switches, <String>['optOut']);
      expect(device.disabled, isTrue);

      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, <String>['optOut', 'optIn']);
      expect((reports().last as Map<String, dynamic>)['reachability'], 'on');
    });

    test('covers a session that ended without a release at all', () async {
      // A dead token ends the session with nobody able to release the device.
      await signIn('u1');

      await Auth.logout();
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(driver.switches, <String>['optOut']);
    });

    test('a sign-in of another account opts in too', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      goOnline(online: true);
      await signIn('u2');

      expect(driver.switches, <String>['optOut', 'optIn']);
      expect(device.externalId, 'user_u2');
    });

    test('the reason survives a restart', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      goOnline(online: true);
      launch();
      await signIn('u1');

      expect(driver.switches, <String>['optIn']);
      expect(device.disabled, isFalse);

      // And is spent by that sign-in: nothing is left to undo a later choice.
      await driver.optOut();
      launch();
      await signIn('u1');

      expect(driver.switches, isEmpty);
    });

    test('two offline sign-outs in a row opt in at the next sign-in', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      await signOut();
      expect(driver.switches, <String>['optOut']);

      await signIn('u2');
      await signOut();
      expect(driver.switches, <String>['optOut', 'optIn', 'optOut']);

      goOnline(online: true);
      await signIn('u1');
      expect(driver.switches.last, 'optIn');
      expect(device.disabled, isFalse);
    });

    test('a guest, who is declared as nobody, stays opted out', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      goOnline(online: true);
      Auth.fake();
      await Notify.logoutPush();
      await Notify.logoutPush();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut']);

      await signIn('u1');
      expect(driver.switches, <String>['optOut', 'optIn']);
    });

    test('an SDK that is not up yet is opted out by the next launch', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.ready = false;
      await signOut();
      expect(driver.switches, isEmpty);

      launch();
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();

      expect(driver.switches, <String>['optOut']);
    });

    test('a permission granted while signed out does not wake it', () async {
      device.permission = PushPermissionState.denied;
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      expect(driver.switches, isEmpty);

      driver.changePermission(PushPermissionState.authorized);
      await pumpEventQueue();

      expect(driver.switches, <String>['optOut']);
    });
  });

  group('no opt-out', () {
    test('when the release reached the server', () async {
      await signIn('u1');
      await signOut();
      await signIn('u1');

      expect(driver.switches, isEmpty);
    });

    test('when the token goes before the device is detached', () async {
      await signIn('u1');

      await Notify.pushState.release();
      await Auth.logout();
      await pumpEventQueue();
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(driver.switches, isEmpty);
    });

    test('when the app configures no release', () async {
      Config.set('notifications.push_state.report_path', null);
      Config.set('notifications.push_state.release_path', null);
      await signIn('u1');
      goOnline(online: false);

      await signOut();

      expect(driver.switches, isEmpty);
    });

    test('for a guest nobody signed in before', () async {
      Auth.fake();
      await Notify.logoutPush();
      await pumpEventQueue();

      expect(driver.switches, isEmpty);
    });
  });

  group("a person's own opt-out", () {
    test('made before an offline sign-out is not undone', () async {
      await signIn('u1');
      await driver.optOut();
      driver.switches.clear();
      goOnline(online: false);

      await signOut();
      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, isEmpty);
      expect(device.disabled, isTrue);
    });

    test('made before an online sign-out is not undone', () async {
      await signIn('u1');
      await driver.optOut();
      driver.switches.clear();

      await signOut();
      await signIn('u1');

      expect(driver.switches, isEmpty);
    });

    test('made after the sign-in that opted in is not undone', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);
      await signIn('u1');

      await driver.optOut();
      driver.switches.clear();
      await Notify.initializePush('user_u1');
      await pumpEventQueue();

      expect(driver.switches, isEmpty);
    });

    test('made on the signed-out device is not undone', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      // Off already, so choosing "off" takes switching it on first.
      await driver.optIn();
      await pumpEventQueue();
      await driver.optOut();
      await pumpEventQueue();
      driver.switches.clear();

      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, isEmpty);
    });
  });

  group('the opt-in raises no prompt', () {
    test('and waits for the permission instead', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);
      device.permission = PushPermissionState.denied;

      await signIn('u1');
      expect(driver.switches, <String>['optOut']);

      driver.changePermission(PushPermissionState.authorized);
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut', 'optIn']);
    });

    test('for a provisional permission either', () async {
      // iOS asks for the full permission when it is requested over a
      // provisional one, and the SDK's `optIn()` requests it.
      device.permission = PushPermissionState.provisional;
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);

      await signIn('u1');

      expect(driver.switches, <String>['optOut']);
    });

    test('and a failed one is made again at the next pass', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);
      driver.optInError = StateError('not now');
      await signIn('u1');

      driver.optInError = null;
      await Notify.initializePush('user_u1');
      await pumpEventQueue();

      expect(driver.switches, <String>['optOut', 'optIn', 'optIn']);
      expect(device.disabled, isFalse);
    });
  });

  group('a sign-out never waits on the opt-out', () {
    test('that hangs', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.optOutGate = Completer<void>();

      await signOut().timeout(const Duration(seconds: 2));

      expect(driver.switches, <String>['optOut']);
      expect(Auth.check(), isFalse);
      expect(device.externalId, isNull);
    });

    test('that throws, and the next sign-in has nothing to undo', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.optOutError = UnsupportedError('no opt-out here');

      await signOut();
      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, <String>['optOut']);
      expect(Notify.manager.isPushIdentityConverged, isTrue);
    });

    test('of a build with no driver', () async {
      Notify.forgetDrivers();
      goOnline(online: false);
      await signIn('u1');

      await signOut();

      expect(Notify.manager.pushIntent, isNull);
    });

    test('nor on a vault that fails', () async {
      final FakeVaultService vault = Vault.fake();
      await signIn('u1');
      goOnline(online: false);
      vault
        ..throwOnPut()
        ..throwOnRemove();

      await signOut();

      expect(driver.switches, <String>['optOut']);
    });
  });

  test('nothing of it is stored on a device that signed out online', () async {
    final FakeVaultService vault = Vault.fake();
    await signIn('u1');
    await signOut();

    vault.assertMissing(SignOutOptOut.vaultKey);
  });
}
