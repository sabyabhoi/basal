import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../auth/session.dart';
import '../../links.dart';
import '../components/buttons.dart';
import '../components/layout.dart';
import '../components/text_field.dart';
import '../theme/theme.dart';
import 'signed_in.dart';

/// Connect your Fitbit (docs/ux.md §2). Shown while the Connection is `disconnected` (or
/// `not_configured`, which replaces the button with a setup note).
class ConnectScreen extends StatelessWidget {
  const ConnectScreen({super.key, required this.services});

  final Services services;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final connect = services.connect;
    final host = serverHost(services.session.serverUrl);
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([connect, services.connection]),
          builder: (context, _) {
            final notConfigured =
                connect.notConfigured ||
                services.connection.connection?.status ==
                    ConnectionStatus.notConfigured;
            final message = connect.message;
            return SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: Space.s32),
              child: ContentColumn(
                gap: Space.s24,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Connect your Fitbit',
                      style: BasalType.headline.copyWith(color: c.text),
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _Fact(
                        icon: Ph.heartbeat,
                        text: 'Basal reads sleep, steps and vitals from Google Health.',
                      ),
                      _Fact(
                        icon: Ph.hardDrives,
                        text: 'Your data is stored on $host, not shared.',
                      ),
                      const _Fact(
                        icon: Ph.trash,
                        text: 'You can disconnect and delete it at any time.',
                      ),
                    ],
                  ),
                  if (notConfigured)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Prose(
                          "This server isn't set up for Google Health yet. If you run it, see the setup guide.",
                          style: BasalType.body.copyWith(color: c.text),
                        ),
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: LinkButton(
                            label: 'Setup guide',
                            flush: true,
                            onPressed: () => services.open(Links.setupGuide),
                          ),
                        ),
                      ],
                    )
                  else
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        PrimaryButton(
                          label: 'Connect with Google',
                          loading: connect.busy,
                          onPressed: connect.connect,
                        ),
                        if (message != null) ...[
                          const SizedBox(height: Space.s12),
                          FieldError(message),
                        ],
                        const SizedBox(height: Space.s16),
                        Prose(
                          'First, sign in to the Google Health app on this phone with the same Google account.',
                          style: BasalType.label.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: LinkButton(
                      label: 'Sign out',
                      flush: true,
                      onPressed: services.session.logout,
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.s8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: c.textMuted),
          const SizedBox(width: Space.s12),
          Expanded(
            child: Text(text, style: BasalType.body.copyWith(color: c.text)),
          ),
        ],
      ),
    );
  }
}
