import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:intl/date_symbol_data_local.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import 'auth/oauth.dart';
import 'auth/storage.dart';
import 'links.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  Intl.defaultLocale = Intl.verifiedLocale(
    Intl.canonicalizedLocale(
      PlatformDispatcher.instance.locale.toLanguageTag(),
    ),
    DateFormat.localeExists,
    onFailure: (_) => 'en_US',
  );
  LicenseRegistry.addLicense(() async* {
    final ofl = await rootBundle.loadString('assets/fonts/OFL.txt');
    yield LicenseEntryWithLineBreaks(['Instrument Sans'], ofl);
  });
  runApp(
    App(
      client: http.Client(),
      tokens: SecureTokenStore(),
      prefs: SecurePrefs(),
      oauth: const WebAuthLauncher(),
      defaultServerUrl: defaultServerUrl,
      openLink: (uri) async {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      },
    ),
  );
}
