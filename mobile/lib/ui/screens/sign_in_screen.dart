import 'package:material_ui/material_ui.dart';

import '../../api/api.dart';
import '../../auth/session.dart';
import '../components/buttons.dart';
import '../components/layout.dart';
import '../components/text_field.dart';
import '../theme/theme.dart';

const unreachableMessage =
    "Can't reach this server. Check the address and your connection.";

/// Sign in (docs/ux.md §1): wordmark, one line, Email, Password, **Sign in**, then the server
/// row with an inline Change. Errors sit under the field they belong to.
class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.session});

  final Session session;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  late final _server = TextEditingController(text: widget.session.serverUrl);

  bool _busy = false;
  bool _editingServer = false;
  bool _showAccountHelp = false;
  String? _emailError;
  String? _passwordError;
  String? _serverError;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _server.dispose();
    super.dispose();
  }

  String get _serverUrl => _editingServer
      ? normalizeServerUrl(_server.text)
      : widget.session.serverUrl;

  Future<void> _submit() async {
    final email = _email.text.trim();
    final password = _password.text;
    setState(() {
      _emailError = email.isEmpty ? 'Enter your email.' : null;
      _passwordError = password.isEmpty ? 'Enter your password.' : null;
      _serverError = _editingServer && _server.text.trim().isEmpty
          ? "Enter your server's address."
          : null;
    });
    if (_emailError != null || _passwordError != null || _serverError != null) {
      return;
    }
    setState(() => _busy = true);
    try {
      await widget.session.login(email, password, server: _serverUrl);
      return; // the App switches screens
    } on RateLimitedException catch (e) {
      _passwordError = rateLimitMessage(e.retryAfter);
    } on ApiException catch (e) {
      _passwordError = e.status == 401
          ? 'Email or password is incorrect.'
          : "That didn't go through. Try again.";
    } on NetworkException {
      _editingServer = true;
      _serverError = unreachableMessage;
    } on InsecureServerException {
      _editingServer = true;
      _serverError = 'Use an https:// address.';
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(vertical: Space.s32),
            child: AutofillGroup(
              child: ContentColumn(
                gap: Space.s16,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Basal',
                      style: BasalType.headline.copyWith(color: c.text),
                    ),
                  ),
                  Text(
                    'Your Fitbit data, on a server you choose.',
                    style: BasalType.bodyLarge.copyWith(color: c.textMuted),
                  ),
                  const SizedBox(height: Space.s8),
                  BasalTextField(
                    label: 'Email',
                    fieldKey: const Key('email'),
                    controller: _email,
                    error: _emailError,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    autofillHints: const [AutofillHints.email],
                  ),
                  BasalTextField(
                    label: 'Password',
                    fieldKey: const Key('password'),
                    controller: _password,
                    error: _passwordError,
                    obscure: true,
                    textInputAction: TextInputAction.done,
                    autofillHints: const [AutofillHints.password],
                    onSubmitted: (_) => _submit(),
                  ),
                  const SizedBox(height: Space.s8),
                  PrimaryButton(
                    label: 'Sign in',
                    loading: _busy,
                    onPressed: _submit,
                  ),
                  _serverRow(c),
                  if (_editingServer)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        BasalTextField(
                          label: 'Server URL',
                          fieldKey: const Key('server'),
                          controller: _server,
                          error: _serverError,
                          keyboardType: TextInputType.url,
                          hint: 'https://basal.example.com',
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                        ),
                        const SizedBox(height: Space.s8),
                        Text(
                          "Self-hosting? Enter your server's address.",
                          style: BasalType.label.copyWith(color: c.textMuted),
                        ),
                      ],
                    ),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: LinkButton(
                      label: 'How do I get an account?',
                      flush: true,
                      onPressed: () =>
                          setState(() => _showAccountHelp = !_showAccountHelp),
                    ),
                  ),
                  if (_showAccountHelp)
                    Prose(
                      'Accounts are created by the server owner. If you use the hosted server, you received an invite.',
                      style: BasalType.body.copyWith(color: c.textMuted),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _serverRow(BasalColors c) {
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'Server: ${serverHost(widget.session.serverUrl)}',
          style: BasalType.label.copyWith(color: c.textMuted),
        ),
        // The text button's own 8px side padding is the gap; no separator glyph.
        if (!_editingServer)
          LinkButton(
            label: 'Change',
            onPressed: () => setState(() => _editingServer = true),
          ),
      ],
    );
  }
}

/// "Too many attempts. Try again in 12 minutes." (minutes from Retry-After, rounded up).
String rateLimitMessage(Duration? retryAfter) {
  if (retryAfter == null) return 'Too many attempts. Try again later.';
  final minutes = (retryAfter.inSeconds / 60).ceil().clamp(1, 1 << 30);
  return 'Too many attempts. Try again in $minutes '
      '${minutes == 1 ? 'minute' : 'minutes'}.';
}
