import 'dart:async';

import 'package:magic/magic.dart';

import '../drivers/push/push_driver.dart';
import '../models/push_subscription.dart';
import '../notification_manager.dart';
import 'notification_log.dart';

/// How far the opt-out of a sign-out has come. Persisted by name.
enum _SignOutOptOutState {
  /// The sign-out needs one, and the device still takes a push once opted in.
  owed,

  /// This package opted the device out, so the next sign-in opts it in.
  applied,
}

/// Keeps a device quiet after a sign-out the server did not hear about, and
/// gives it back to the next person who signs in.
///
/// A server that still holds the registration goes on sending to the
/// subscription id. Detaching the external id does not stop that; opting the
/// subscription out does. What this class adds to the two driver calls is the
/// REASON: only an opt-out it made itself is ever reversed, so a person who
/// switched push off stays off whoever signs in next. The reason is in the
/// vault, beside the push intent, because the next sign-in is usually a later
/// launch.
///
/// Nothing here is awaited by a sign-out or a sign-in except the one vault
/// write in [owe]; the driver calls run behind them, one at a time.
class SignOutOptOut {
  /// Creates one reading the driver and the intent through [_manager].
  SignOutOptOut(this._manager);

  /// The vault key the reason is persisted under.
  static const String vaultKey = 'magic_notifications.sign_out_opt_out';

  final NotificationManager _manager;

  _SignOutOptOutState? _state;

  /// The one vault read, shared by whoever needs [_state] first.
  late final Future<void> _loaded = _load();

  /// The driver calls so far, so an opt-in never overtakes the opt-out before
  /// it.
  Future<void> _queue = Future<void>.value();

  /// Whether the SDK has reported the opt-out this package made.
  ///
  /// Until it has, a report of an opted-in device can be one that was already
  /// on its way, and says nothing about what the person wants.
  bool _confirmed = false;

  /// Records that the session which just ended left the server's registration
  /// behind. [settle] acts on it.
  Future<void> owe() async {
    await _loaded;
    if (_state != null) return;

    _state = _SignOutOptOutState.owed;
    await _persist();
  }

  /// Brings the subscription in line with the manager's current intent.
  ///
  /// Never throws. A pass that finds the device not ready (no driver, an SDK
  /// still starting, a permission not granted) leaves the state for the next
  /// one, which the next identity pass or device event brings.
  Future<void> settle() => _queue = _queue.then((_) => _settle());

  /// Hears the opt-in state the SDK reports.
  void onOptedInReported(bool optedIn) {
    switch (_state) {
      case null:
        return;
      case _SignOutOptOutState.owed:
        if (optedIn) unawaited(settle());
      case _SignOutOptOutState.applied:
        if (!optedIn) {
          _confirmed = true;
        } else if (_confirmed) {
          // Switched back on by somebody else, so the opt-out is over and a
          // later one is the person's own.
          _state = null;
          unawaited(_persist());
        }
    }
  }

  Future<void> _settle() async {
    await _loaded;
    if (_state == null) return;

    // Read here and not by the caller: a sign-in can follow a sign-out while
    // this waits in the queue, and only the latest intent counts.
    if (_manager.pushIntent == null) {
      await _optOut();
    } else {
      await _optIn();
    }
  }

  Future<void> _optOut() async {
    if (_state != _SignOutOptOutState.owed) return;

    // Not opted in takes no push, and stays owed rather than settled: it is a
    // person's own opt-out, but also an SDK still starting or a permission the
    // OS can be given later.
    final PushDriver? driver = _manager.pushDriverOrNull;
    if (driver == null || !driver.isOptedIn) return;

    // Recorded first. A kill in between costs one redundant opt-in; the other
    // order would leave a device opted out with nothing to say why.
    _state = _SignOutOptOutState.applied;
    _confirmed = false;
    await _persist();

    try {
      await driver.optOut();
    } catch (e) {
      NotificationLog.error('Failed to opt the signed-out device out: $e');
      _state = _SignOutOptOutState.owed;
      await _persist();
    }
  }

  Future<void> _optIn() async {
    // The opt-out never happened, so there is nothing to give back.
    if (_state == _SignOutOptOutState.owed) {
      _state = null;
      await _persist();

      return;
    }

    // A device not carrying the new person yet is still the old one's.
    final PushDriver? driver = _manager.pushDriverOrNull;
    if (driver == null || !_manager.isPushIdentityConverged) return;

    try {
      // OneSignal's `optIn()` also requests the permission: a dialog when it
      // was never asked, the open-settings one when it is denied, and on iOS
      // the full request over a provisional one. Only a full permission
      // leaves it nothing to ask.
      if (await driver.permissionState() != PushPermissionState.authorized) {
        return;
      }
      if (_manager.pushIntent == null) return;

      // Dropped before the call, so a sign-out arriving during it owes its
      // own opt-out instead of finding this one.
      _state = null;
      await driver.optIn();
    } catch (e) {
      NotificationLog.error('Failed to opt the device in again: $e');
      _state = _SignOutOptOutState.applied;
    }

    await _persist();
  }

  Future<void> _load() async {
    if (!Magic.bound('vault')) return;

    try {
      final String? stored = await Vault.get(vaultKey);
      _state = _SignOutOptOutState.values.asNameMap()[stored];
      _confirmed = _state == _SignOutOptOutState.applied;
    } catch (e) {
      NotificationLog.error('Failed to read the sign-out opt-out: $e');
    }
  }

  Future<void> _persist() async {
    if (!Magic.bound('vault')) return;

    final _SignOutOptOutState? state = _state;
    try {
      if (state == null) {
        await Vault.delete(vaultKey);
      } else {
        await Vault.put(vaultKey, state.name);
      }
    } catch (e) {
      NotificationLog.error('Failed to persist the sign-out opt-out: $e');
    }
  }
}
