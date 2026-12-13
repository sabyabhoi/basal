import 'package:flutter/services.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';

/// Opens the Google consent page and returns the `basal://oauth?...` callback URL, or null when
/// the user closed the browser without finishing. Tests and the e2e run fake this.
abstract class OAuthLauncher {
  Future<String?> launch(String authorizeUrl);
}

/// The system browser (ASWebAuthenticationSession / Custom Tabs), never a WebView.
class WebAuthLauncher implements OAuthLauncher {
  const WebAuthLauncher();

  static const callbackScheme = 'basal';

  @override
  Future<String?> launch(String authorizeUrl) async {
    try {
      return await FlutterWebAuth2.authenticate(
        url: authorizeUrl,
        callbackUrlScheme: callbackScheme,
      );
    } on PlatformException {
      // CANCELED (browser closed) or no browser: treated as "no callback".
      return null;
    }
  }
}

/// What the `basal://oauth` callback said: `status=pending&ticket=<ticket>` (the app then
/// calls `POST /api/google/complete`) or `status=error&reason=<reason>`.
class OAuthCallback {
  OAuthCallback.parse(String callbackUrl)
    : this._(Uri.tryParse(callbackUrl)?.queryParameters ?? const {});

  OAuthCallback._(Map<String, String> q)
    : ticket = q['status'] == 'pending' ? q['ticket'] : null,
      reason = q['reason'];

  /// Set on success: the single-use ticket for `POST /api/google/complete`.
  final String? ticket;

  /// `denied`, `invalid_state`, ... when the callback reported an error.
  final String? reason;
}

/// The inline message on Connect your Fitbit (docs/ux.md) for a failure `reason`, from the
/// callback or from `POST /api/google/complete`.
String connectFailureMessage(String? reason) => switch (reason) {
  'denied' =>
    'You cancelled the Google step. Basal needs access to read your data.',
  'account_not_linked' => "This Google account isn't set up in Google Health yet. Open the Google Health app, sign in, then try again.",
  'missing_scopes' => 'Basal needs at least one of sleep, activity or health metrics. Try again and leave the boxes ticked.',
  _ => "That didn't go through. Try again.", // invalid_state, exchange_failed, unknown
};
