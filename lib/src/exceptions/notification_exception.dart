import 'package:magic/magic.dart' show MagicResponse;

/// Base exception for notification errors
class NotificationException implements Exception {
  /// Error message
  final String message;

  /// Optional error code
  final String? code;

  /// The answer that made the call fail, or `null` when there was none.
  ///
  /// A failed page read carries it: the answer that was not a 2xx, and the 2xx
  /// whose body is not a notification page. Status `0` is the answer of magic's
  /// own driver when nothing readable arrived: no connection, a timeout, or a
  /// body labelled as JSON that is not valid JSON, whatever its real status
  /// was. [toString] leaves it out, because the body is the backend's and may
  /// hold personal data.
  final MagicResponse? response;

  const NotificationException(this.message, {this.code, this.response});

  @override
  String toString() =>
      'NotificationException: $message${code != null ? ' ($code)' : ''}';
}

/// Thrown when a call needs a push driver this build has no arm for.
///
/// The stub arm of the platform factory throws this instead of returning a
/// driver that would silently do nothing: a caller that only wants "push did
/// not work" catches [NotificationException] for free, and a caller that
/// wants to say something specific about the platform catches this subtype.
class UnsupportedPlatformException extends NotificationException {
  const UnsupportedPlatformException(super.message);
}
