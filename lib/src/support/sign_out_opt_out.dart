import 'dart:async';

import 'package:magic/magic.dart';
import 'package:meta/meta.dart';

import '../drivers/push/push_driver.dart';
import '../models/push_subscription.dart';
import '../notification_manager.dart';
import 'notification_log.dart';

/// How long one vault write may hold up the ones after it.
@internal
const Duration vaultWriteLimit = Duration(seconds: 5);

/// Waits for [write], and throws a [TimeoutException] past [vaultWriteLimit]:
/// a write the platform never answers must not hold up the next person.
/// [onLate] runs when it ends after that, over whatever was written since.
@internal
Future<void> boundedVaultWrite(
  Future<void> write, {
  required void Function() onLate,
}) async {
  try {
    await write.timeout(vaultWriteLimit);
  } on TimeoutException {
    unawaited(
      write.then(
        (_) => onLate(),
        onError: (Object e) =>
            NotificationLog.error('A late vault write failed: $e'),
      ),
    );
    rethrow;
  }
}

/// How far the opt-out of a sign-out has come. Persisted by name.
enum _SignOutOptOutState {
  /// The sign-out needs one, and `optOut()` has not been called.
  owed,

  /// This package opted the device out, or was about to, so the next sign-in
  /// opts it in.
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
/// launch. Without a stored reason there is no opt-out: nothing would ever
/// reverse it, and a device silent for good is worse than one push too many.
///
/// One choice cannot be seen: a person switching push off while it is already
/// off, on a device whose opt-in still waits for the permission. The SDK
/// reports no change there, and the opt-in follows once permission is given.
///
/// Nothing here is awaited by a sign-out or a sign-in except the vault in
/// [owe]; the driver calls run behind them, one at a time.
class SignOutOptOut {
  /// Creates one reading the driver and the intent through [_manager].
  SignOutOptOut(this._manager);

  /// The vault key the reason is persisted under.
  static const String vaultKey = 'magic_notifications.sign_out_opt_out';

  final NotificationManager _manager;

  _SignOutOptOutState? _state;

  /// Whether [_state] accounts for what the vault holds. A read that failed is
  /// made again, and until one answers nothing overwrites a stored `applied`
  /// but another `applied`.
  bool _known = false;

  /// The vault read in the air, shared by whoever needs [_state].
  Future<void>? _loading;

  /// Whether the vault still holds an older state than [_state], because a
  /// write failed. Written again at the next [settle].
  bool _unsaved = false;

  /// The driver calls so far, so an opt-in never overtakes the opt-out before
  /// it.
  Future<void> _queue = Future<void>.value();

  /// The vault writes so far, so that the last state is the one that stays:
  /// [owe] writes beside the queue.
  Future<void> _writes = Future<void>.value();

  /// Whether the manager has replaced this one.
  bool _isRetired = false;

  /// Whether the SDK has reported the opt-out this package made.
  ///
  /// Until it has, an opted-in device is one the opt-out has not reached: the
  /// app was killed before the call, the call failed, or the report was
  /// already on its way. After it, somebody switched the device back on.
  bool _confirmed = false;

  /// Records that the session now ending leaves the server's registration
  /// behind. [settle] acts on it once nobody is signed in.
  Future<void> owe() => owing = owing.then((_) => _owe());

  /// The [owe] calls so far. The intent is removed from the vault only after
  /// them, so a kill in between never leaves neither.
  Future<void> owing = Future<void>.value();

  Future<void> _owe() async {
    await _load();
    if (_state != null || _isRetired) return;

    _state = _SignOutOptOutState.owed;
    await _persist();
  }

  /// Stops this one for good: what it still has in the air neither writes to
  /// the vault nor calls a driver.
  void retire() => _isRetired = true;

  /// Brings the subscription in line with the manager's current intent.
  ///
  /// Never throws. A pass that finds the device not ready (no driver, an SDK
  /// still reading its first state, a permission not granted) leaves the state
  /// for the next one, which the next identity pass or device event brings.
  Future<void> settle() => _queue = _queue.then((_) => _settle());

  /// Hears the opt-in state the SDK reports, the first one it reads included,
  /// and settles.
  ///
  /// Through the queue, so a report that came before the vault answered is
  /// judged against the stored state. That is how a new launch learns that the
  /// opt-out of an earlier one landed.
  void onOptedInReported(bool optedIn) {
    _queue = _queue.then((_) => _settle(reported: optedIn));
  }

  /// Caught here, whatever threw: an error left in [_queue] would skip every
  /// later pass of this process.
  Future<void> _settle({bool? reported}) async {
    try {
      await _load();
      if (_isRetired) return;

      if (_state == _SignOutOptOutState.applied && reported != null) {
        if (!reported) {
          _confirmed = true;
        } else if (_confirmed) {
          // Switched back on by somebody else, so the opt-out is over and a
          // later one is the person's own.
          _state = null;
          _unsaved = true;
        }
      }
      if (_unsaved) await _persist();
      if (_state == null) return;

      // Read here and not by the caller: a sign-in can follow a sign-out while
      // this waits in the queue, and only the latest intent counts.
      if (_manager.pushIntent == null) {
        await _optOut();
      } else {
        await _optIn();
      }
    } catch (e) {
      NotificationLog.error('Failed to settle the sign-out opt-out: $e');
    }
  }

  Future<void> _optOut() async {
    if (_state == _SignOutOptOutState.applied && _confirmed) return;

    // Not opted in takes no push, and the state stays rather than settles: it
    // is a person's own opt-out, but also an SDK still starting or a
    // permission the OS can be given later.
    final PushDriver? driver = _manager.pushDriverOrNull;
    if (driver == null || !driver.isOptedIn) return;

    // Recorded first, and only a recorded one is made: opted out with nothing
    // to say why, no later launch would opt the device in again. A kill in
    // between leaves `applied` on an opted-in device, which the next pass
    // opts out.
    if (_state == _SignOutOptOutState.owed) {
      _state = _SignOutOptOutState.applied;
      _confirmed = false;
      if (!await _persist()) {
        _state = _SignOutOptOutState.owed;

        return;
      }

      // Somebody signed in during that write, and nothing was switched off.
      // Their own settle drops what is owed, unless they are leaving too.
      if (_manager.pushIntent != null) {
        _state = _SignOutOptOutState.owed;
        await _persist();

        return;
      }
    }

    // A throw keeps `applied`, because the call may have taken effect all the
    // same. When it did not, the next pass still finds the device opted in.
    await driver.optOut();
  }

  Future<void> _optIn() async {
    // The person is leaving: what is stored is theirs to need, and an app
    // killed before the sign-out ends has nothing else to go by.
    if (_manager.isSigningOut) return;

    // The opt-out never happened, so there is nothing to give back; an
    // unread vault may still say otherwise.
    if (_state == _SignOutOptOutState.owed) {
      if (!_known) return;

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
      // the full request over a provisional one. A full permission leaves it
      // nothing to ask, with one exception the driver cannot see: iOS shows
      // the open-settings dialog when every alert style is switched off.
      if (await driver.permissionState() != PushPermissionState.authorized) {
        return;
      }

      // Again after the wait: a sign-out ends the opt-in, and another account
      // has a login of its own to land first.
      if (_isRetired ||
          _manager.isSigningOut ||
          _manager.pushIntent == null ||
          !_manager.isPushIdentityConverged) {
        return;
      }

      // Dropped before the call, so a sign-out arriving during it owes its
      // own opt-out instead of finding this one.
      _state = null;
      _confirmed = false;
      await driver.optIn();
    } catch (e) {
      // Over an `owed` a sign-out set meanwhile too: the device is still the
      // one this package opted out.
      NotificationLog.error('Failed to opt the device in again: $e');
      _state = _SignOutOptOutState.applied;
    }

    await _persist();
  }

  Future<void> _load() async {
    if (_known) return;

    await (_loading ??= _read().whenComplete(() => _loading = null));
  }

  Future<void> _read() async {
    try {
      if (Magic.bound('vault')) {
        final String? stored = await Vault.get(vaultKey);
        _state = _SignOutOptOutState.values.asNameMap()[stored] ?? _state;
      }
      _known = true;
    } catch (e) {
      NotificationLog.error('Failed to read the sign-out opt-out: $e');
    }
  }

  /// Writes [_state] to the vault, answering whether a later launch will find
  /// it there.
  Future<bool> _persist() async {
    if (!Magic.bound('vault')) return false;

    final _SignOutOptOutState? state = _state;
    _unsaved = true;
    if (!_known && state != _SignOutOptOutState.applied) return false;

    final Future<bool> write = _writes.then((_) => _write(state));
    _writes = write;

    return write;
  }

  /// One vault write. Never throws, or it would end [_writes].
  Future<bool> _write(_SignOutOptOutState? state) async {
    if (_isRetired) return false;

    try {
      await boundedVaultWrite(
        state == null
            ? Vault.delete(vaultKey)
            : Vault.put(vaultKey, state.name),
        onLate: () {
          if (_isRetired || _state == state) return;

          unawaited(_persist());
        },
      );
      _known = true;
      _unsaved = _state != state;

      return true;
    } catch (e) {
      NotificationLog.error('Failed to persist the sign-out opt-out: $e');

      return false;
    }
  }
}
