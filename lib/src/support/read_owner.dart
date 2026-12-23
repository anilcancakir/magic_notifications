import 'package:magic/magic.dart';

import '../facades/notify.dart';

/// Who was signed in when a controller started a read.
///
/// On a direct account switch the clear follows the declaration, and so comes
/// after a read a host started on the auth change itself. That read is the new
/// person's, and the clear takes it with the previous person's rows.
class ReadOwner {
  /// The person of this moment.
  ReadOwner.now()
    : _authState = _currentAuthState(),
      _intent = Notify.manager.pushIntent;

  final int? _authState;
  final String? _intent;

  /// The `Auth.stateNotifier` generation, or `null` when the host binds none.
  static int? _currentAuthState() =>
      Magic.bound('auth') ? Auth.stateNotifier.value : null;

  /// Whether the read is the person's who is declared now, although somebody
  /// else still was when it started: same generation, another intent.
  ///
  /// False on a sign-out, which finds the reader's own intent or nobody.
  bool get isDeclaredSince {
    final String? intent = Notify.manager.pushIntent;

    return _authState != null &&
        _authState == _currentAuthState() &&
        intent != null &&
        intent != _intent;
  }
}
