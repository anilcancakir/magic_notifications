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

  /// Whether `optOut` reaches the device, also when it throws.
  bool optOutTakesEffect = true;

  /// When set, `optIn` throws it.
  Object? optInError;

  /// When set, reading `isOptedIn` throws it.
  Object? readError;

  /// Whether the SDK has read its first state. Until then it answers the way
  /// OneSignal's cache does: not opted in, and no permission.
  bool ready = true;

  /// When set, `login` waits on it.
  Completer<void>? loginGate;

  /// When set, `initialize` waits on it.
  Completer<void>? initializeGate;

  /// When set, `login` throws it.
  Object? loginError;

  /// When set, `permissionState` waits on it.
  Completer<void>? permissionGate;

  /// Whether a `login` leaves the identity to a later SDK event.
  bool loginLags = false;

  /// Reports the identity [externalId] the way the SDK's user observer does.
  void announceIdentity(String externalId) {
    device.externalId = externalId;
    _identities.add(PushIdentityChange(externalId: externalId));
  }

  /// Reads the first state, and announces it the way the drivers do.
  void becomeReady() {
    ready = true;
    _announce();
  }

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
  bool get isInitialized => true;

  @override
  bool get isOptedIn {
    if (readError case final Object error) throw error;

    return ready &&
        !device.disabled &&
        (device.permission == PushPermissionState.authorized ||
            device.permission == PushPermissionState.provisional);
  }

  @override
  Future<PushPermissionState> permissionState() async {
    await permissionGate?.future;

    return ready ? device.permission : PushPermissionState.notDetermined;
  }

  @override
  Future<void> initialize(Map<String, dynamic> config) async =>
      initializeGate?.future;

  @override
  Future<void> login(String externalId) async {
    await loginGate?.future;
    if (loginError case final Object error) throw error;
    if (!loginLags) device.externalId = externalId;
  }

  @override
  Future<void> logout() async => device.externalId = null;

  @override
  Future<String?> currentExternalId() async => device.externalId;

  @override
  Future<String?> currentSubscriptionId() async => ready ? 'sub-phone' : null;

  @override
  Future<bool> requestPermission() async {
    // A provisional device granted in full: OneSignal's observer carries a
    // bool that was already true, so nothing is announced.
    device.permission = PushPermissionState.authorized;

    return true;
  }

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
    if (optOutTakesEffect) device.disabled = true;
    if (optOutError case final Object error) throw error;
    if (optOutTakesEffect) _announce();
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

/// A vault that answers every call only after some turns of the event loop.
class _SlowVault extends MagicVaultService {
  _SlowVault() : super.forTesting();

  final Map<String, String> values = <String, String>{};

  int getTurns = 3;
  int putTurns = 3;
  int removeTurns = 3;

  @override
  Future<String?> get(String key) async {
    await _wait(getTurns);

    return values[key];
  }

  @override
  Future<void> put(String key, String value) async {
    await _wait(putTurns);
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    await _wait(removeTurns);
    values.remove(key);
  }
}

/// Lets [turns] turns of the event loop pass.
Future<void> _wait(int turns) async {
  for (int turn = 0; turn < turns; turn++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// A vault whose reads and writes fail while a test says so.
class _FailingVault extends MagicVaultService {
  _FailingVault() : super.forTesting();

  final Map<String, String> values = <String, String>{};

  bool failGet = false;
  bool failPut = false;
  bool failRemove = false;

  @override
  Future<String?> get(String key) async {
    if (failGet) throw MagicVaultException('locked');

    return values[key];
  }

  @override
  Future<void> put(String key, String value) async {
    if (failPut) throw MagicVaultException('locked');
    values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    if (failRemove) throw MagicVaultException('locked');
    values.remove(key);
  }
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

  _FailingVault useFailingVault() {
    final _FailingVault vault = _FailingVault();
    Magic.app.setInstance('vault', vault);

    return vault;
  }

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

    test('an SDK ready after the launch pass is opted out then', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.ready = false;
      await signOut();

      launch();
      driver.ready = false;
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(driver.switches, isEmpty);

      driver.becomeReady();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut']);
    });

    test('an SDK ready after a restored sign-in is opted in then', () async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      goOnline(online: true);
      launch();
      driver.ready = false;
      await signIn('u1');
      expect(driver.switches, isEmpty);

      driver.becomeReady();
      await pumpEventQueue();
      expect(driver.switches, <String>['optIn']);
      expect(device.disabled, isFalse);
    });

    test('a kill between the stored reason and the opt-out is made '
        'good', () async {
      await Vault.put(SignOutOptOut.vaultKey, 'applied');
      launch();
      driver.ready = false;
      await Notify.manager.reconcilePushIdentity();

      driver.becomeReady();
      await pumpEventQueue();

      expect(driver.switches, <String>['optOut']);
      expect(device.disabled, isTrue);
      await signIn('u1');
      expect(device.disabled, isFalse);
    });

    test('the reason is stored before the identity is dropped', () async {
      final FakeVaultService vault = Vault.fake();
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      final List<VaultOperation> operations = vault.recorded;
      expect(
        operations.indexWhere(
          (VaultOperation o) =>
              o.operation == 'put' && o.key == SignOutOptOut.vaultKey,
        ),
        lessThan(
          operations.indexWhere(
            (VaultOperation o) =>
                o.operation == 'remove' &&
                o.key == NotificationManager.pushIntentKey,
          ),
        ),
      );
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

  group("a person's switch on the signed-out device after a restart", () {
    /// Signs out offline and starts the app again, with the first state
    /// announced before anything read the stored reason.
    Future<void> relaunchSignedOut() async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      launch();
      driver.ready = false;
      driver.becomeReady();
      await pumpEventQueue();
    }

    test('on is left on', () async {
      await relaunchSignedOut();

      await driver.optIn();
      await pumpEventQueue();

      expect(driver.switches, <String>['optIn']);
      expect(device.disabled, isFalse);
    });

    test('on and off again is not undone by a sign-in', () async {
      await relaunchSignedOut();
      await driver.optIn();
      await driver.optOut();
      await pumpEventQueue();
      driver.switches.clear();

      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, isEmpty);
      expect(device.disabled, isTrue);
    });
  });

  test('an identity the SDK confirms after the pass brings the '
      'opt-in', () async {
    await signIn('u1');
    goOnline(online: false);
    await signOut();
    goOnline(online: true);

    driver.loginLags = true;
    await signIn('u1');
    expect(Notify.manager.isPushIdentityConverged, isFalse);
    expect(driver.switches, <String>['optOut']);

    driver.announceIdentity('user_u1');
    await pumpEventQueue();
    expect(driver.switches, <String>['optOut', 'optIn']);
  });

  group('an account switched while the opt-in is on its way', () {
    setUp(() async {
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);
      driver.switches.clear();
    });

    test('waits for the second login, not the first', () async {
      driver.loginGate = Completer<void>();
      final Future<void> first = Notify.initializePush('user_u1');
      await pumpEventQueue();
      await Notify.manager.want('user_u2');
      driver.loginGate!.complete();
      driver.loginGate = null;
      await first;
      await pumpEventQueue();

      expect(Notify.manager.isPushIdentityConverged, isFalse);
      expect(driver.switches, isEmpty);

      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(device.externalId, 'user_u2');
      expect(driver.switches, <String>['optIn']);
    });

    test('is not charged with the failure of the first login', () async {
      driver
        ..loginGate = Completer<void>()
        ..loginError = StateError('refused');
      final Future<void> first = Notify.initializePush('user_u1');
      await pumpEventQueue();
      await Notify.manager.want('user_u2');
      driver.loginGate!.complete();
      await first;

      expect(Notify.manager.pushIdentityError, isNull);
    });

    test('is seen after the permission was read too', () async {
      driver.permissionGate = Completer<void>();
      await Notify.initializePush('user_u1');
      await pumpEventQueue();
      await Notify.manager.want('user_u2');
      driver.permissionGate!.complete();
      driver.permissionGate = null;
      await pumpEventQueue();
      expect(driver.switches, isEmpty);

      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(driver.switches, <String>['optIn']);
    });
  });

  test('a sign-out before the SDK read its first state is owed one', () async {
    // An earlier launch reported this device; nothing here can name it yet.
    await signIn('u1');
    launch();
    driver.ready = false;
    await signIn('u1');

    await signOut();
    expect(driver.switches, isEmpty);

    driver.becomeReady();
    await pumpEventQueue();
    expect(driver.switches, <String>['optOut']);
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

    test('for a provisional permission, until it is granted in full', () async {
      // iOS asks for the full permission when it is requested over a
      // provisional one, and the SDK's `optIn()` requests it.
      device.permission = PushPermissionState.provisional;
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);

      await signIn('u1');
      expect(driver.switches, <String>['optOut']);

      // No permission event follows this grant.
      await Notify.requestPushPermission();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut', 'optIn']);
      expect(device.disabled, isFalse);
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

    test('that throws without effect, and is made again', () async {
      await signIn('u1');
      goOnline(online: false);
      driver
        ..optOutError = UnsupportedError('no opt-out here')
        ..optOutTakesEffect = false;

      await signOut();
      expect(driver.switches, <String>['optOut']);
      expect(Notify.manager.isPushIdentityConverged, isTrue);

      driver
        ..optOutError = null
        ..optOutTakesEffect = true;
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut', 'optOut']);
    });

    test('that took effect and then throws, and is given back', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.optOutError = StateError('lost the answer');

      await signOut();
      goOnline(online: true);
      await signIn('u1');

      expect(driver.switches, <String>['optOut', 'optIn']);
      expect(device.disabled, isFalse);
    });

    test('of a driver that cannot be read, and tries again later', () async {
      await signIn('u1');
      goOnline(online: false);
      driver.readError = StateError('no answer');
      await signOut();
      expect(driver.switches, isEmpty);

      driver.readError = null;
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut']);
    });

    test('of a build with no driver', () async {
      Notify.forgetDrivers();
      goOnline(online: false);
      await signIn('u1');

      await signOut();

      expect(Notify.manager.pushIntent, isNull);
    });
  });

  group('a vault that fails', () {
    test('to store the reason leaves the device opted in', () async {
      // Opted out with nothing to say why, no later launch would opt it in.
      final _FailingVault vault = useFailingVault();
      await signIn('u1');
      goOnline(online: false);
      vault.failPut = true;

      await signOut();
      expect(driver.switches, isEmpty);
      expect(Auth.check(), isFalse);

      vault.failPut = false;
      await Notify.manager.reconcilePushIdentity();
      await pumpEventQueue();
      expect(driver.switches, <String>['optOut']);
    });

    test('to read keeps the reason an earlier launch stored', () async {
      final _FailingVault vault = useFailingVault();
      await signIn('u1');
      goOnline(online: false);
      await signOut();

      launch();
      vault.failGet = true;
      await signIn('u2');
      await signOut();
      expect(driver.switches, isEmpty);
      expect(vault.values[SignOutOptOut.vaultKey], 'applied');

      vault.failGet = false;
      goOnline(online: true);
      await signIn('u2');
      expect(driver.switches, <String>['optIn']);
      expect(device.disabled, isFalse);
    });

    test('to drop the reason drops it at the next event', () async {
      final _FailingVault vault = useFailingVault();
      await signIn('u1');
      goOnline(online: false);
      await signOut();
      goOnline(online: true);
      vault.failRemove = true;
      await signIn('u1');
      expect(driver.switches, <String>['optOut', 'optIn']);

      // The person's own opt-out, which the next launch must not undo.
      vault.failRemove = false;
      await driver.optOut();
      await pumpEventQueue();
      launch();
      await signIn('u1');

      expect(driver.switches, isEmpty);
      expect(device.disabled, isTrue);
    });
  });

  group('the last call wins', () {
    late _SlowVault vault;

    setUp(() {
      vault = _SlowVault();
      Magic.app.setInstance('vault', vault);
    });

    /// Everything the slow vault, the passes and the queue still have to do.
    Future<void> settled() => pumpEventQueue(times: 100);

    void holdSession(String id) => Auth.fake(
      user: _User()
        ..fill(<String, dynamic>{'id': id})
        ..exists = true,
    );

    /// Signs `u1` in and leaves the device as an earlier session would, then
    /// loses the network, so every sign-out owes an opt-out when [owed].
    Future<void> signedIn({required bool owed}) async {
      vault.values.clear();
      device = _Device();
      goOnline(online: true);
      launch();
      await signIn('u1');
      await settled();
      if (!owed) await Notify.pushState.release();
      goOnline(online: false);
    }

    void expectHeldBy(String id, {required String reason}) {
      expect(Notify.manager.pushIntent, 'user_$id', reason: reason);
      expect(device.externalId, 'user_$id', reason: reason);
      expect(device.disabled, isFalse, reason: reason);
      expect(vault.values, <String, String>{
        NotificationManager.pushIntentKey: 'user_$id',
      }, reason: reason);
    }

    void expectNobody({required bool optedOut, required String reason}) {
      expect(Notify.manager.pushIntent, isNull, reason: reason);
      expect(device.externalId, isNull, reason: reason);
      expect(device.disabled, optedOut, reason: reason);
      expect(
        vault.values[NotificationManager.pushIntentKey],
        isNull,
        reason: reason,
      );
    }

    for (final bool owed in <bool>[true, false]) {
      final String label = owed ? 'with an opt-out owed' : 'with none owed';

      test('a sign-in overtakes a sign-out at once, $label', () async {
        await signedIn(owed: owed);

        final Future<void> leaving = Notify.logoutPush();
        holdSession('u2');
        await Notify.initializePush('user_u2');
        await leaving;
        await settled();

        expectHeldBy('u2', reason: label);
        expect(driver.switches, isEmpty);
      });

      test('a sign-in at any turn of a sign-out stands, $label', () async {
        for (int turns = 0; turns < 40; turns++) {
          for (final String next in <String>['u1', 'u2']) {
            await signedIn(owed: owed);

            final Future<void> leaving = Notify.logoutPush();
            await _wait(turns);
            holdSession(next);
            await Notify.initializePush('user_$next');
            await leaving;
            await settled();

            expectHeldBy(next, reason: '$next after $turns turns');
          }
        }
      });

      test('a sign-out at any turn of a sign-in stands, $label', () async {
        for (int turns = 0; turns < 40; turns++) {
          await signedIn(owed: owed);

          holdSession('u2');
          final Future<void> arriving = Notify.initializePush('user_u2');
          await _wait(turns);
          await Notify.logoutPush();
          await arriving;
          await settled();

          // A report of `u2` whose answer never came may have arrived.
          expectNobody(
            optedOut: owed || reports().isNotEmpty,
            reason: 'after $turns turns',
          );
        }
      });

      test('sign-out, sign-in, sign-out ends as nobody, $label', () async {
        for (int turns = 0; turns < 20; turns++) {
          await signedIn(owed: owed);

          final Future<void> first = Notify.logoutPush();
          await _wait(turns);
          holdSession('u2');
          final Future<void> arriving = Notify.initializePush('user_u2');
          await _wait(turns);
          final Future<void> second = Notify.logoutPush();
          await Future.wait(<Future<void>>[first, arriving, second]);
          await settled();

          expectNobody(
            optedOut: owed || reports().isNotEmpty,
            reason: '$turns turns between',
          );
        }
      });

      test('two sign-outs end as one, $label', () async {
        for (int turns = 0; turns < 40; turns++) {
          await signedIn(owed: owed);

          final Future<void> first = Notify.logoutPush();
          await _wait(turns);
          final Future<void> second = Notify.logoutPush();
          await Future.wait(<Future<void>>[first, second]);
          await settled();

          expectNobody(optedOut: owed, reason: 'after $turns turns');
          expect(driver.switches, owed ? <String>['optOut'] : isEmpty);
        }
      });
    }

    test('a login after the release of a guest is declared', () async {
      // Nobody was declared, and the vault has not been read in this launch.
      final Future<void> release = Notify.logoutPush();
      holdSession('u1');
      await Notify.initializePush('user_u1');
      await release;
      await settled();

      expectHeldBy('u1', reason: 'guest');
      expect(driver.switches, isEmpty);
    });

    test('writes reach the vault in the order of the calls', () async {
      // Without an opt-out to store, which would wait for the same vault.
      Config.set('notifications.push_state.release_path', null);
      vault.putTurns = 20;
      holdSession('u1');
      final Future<void> arriving = Notify.initializePush('user_u1');
      await _wait(6);
      expect(Notify.manager.pushIntent, 'user_u1');

      await Notify.logoutPush();
      await arriving;
      await settled();

      expect(vault.values[NotificationManager.pushIntentKey], isNull);
    });

    test('a sign-in overtaken by a sign-out asks for nothing', () async {
      Config.set(NotificationManager.autoRequestOnLoginKey, true);
      addTearDown(
        () => Config.set(NotificationManager.autoRequestOnLoginKey, null),
      );
      device.permission = PushPermissionState.notDetermined;

      final Future<void> arriving = Notify.initializePush('user_u1');
      await Notify.logoutPush();
      await arriving;
      await settled();

      expect(device.permission, PushPermissionState.notDetermined);
    });

    test('an initialisation is ordered by its call, not by its end', () async {
      await signedIn(owed: true);
      driver.initializeGate = Completer<void>();

      final Future<void> arriving = Notify.manager.initializePush(
        <String, dynamic>{},
        externalId: 'user_u2',
      );
      await Notify.logoutPush();
      driver.initializeGate!.complete();
      await arriving;
      await settled();

      expectNobody(optedOut: true, reason: 'signed out last');
    });

    test('an initialisation that fails does not keep the person who '
        'left', () async {
      await signedIn(owed: false);
      driver.initializeGate = Completer<void>();

      final Future<void> leaving = Notify.logoutPush();
      final Future<void> arriving = Notify.manager.initializePush(
        <String, dynamic>{},
        externalId: 'user_u2',
      );
      final Future<void> refused = expectLater(arriving, throwsStateError);
      await _wait(10);
      driver.initializeGate!.completeError(StateError('no SDK'));
      await refused;
      await leaving;
      await settled();

      expect(Notify.manager.pushIntent, 'user_u2');
    });
  });

  test('nothing of it is stored on a device that signed out online', () async {
    final FakeVaultService vault = Vault.fake();
    await signIn('u1');
    await signOut();

    vault.assertMissing(SignOutOptOut.vaultKey);
  });
}
