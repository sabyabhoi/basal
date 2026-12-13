/// External links and build facts shown in the app. One place, so a repo move is one edit.
abstract final class Links {
  static const repo = 'https://github.com/sabyabhoi/basal';
  static const setupGuide = '$repo/blob/main/docs/google-health-setup.md';
  static const scores = '$repo/blob/main/docs/scores.md';
}

/// Keep in step with `version:` in pubspec.yaml.
const appVersion = '0.1.0';

/// Set at build time: `--dart-define=DEFAULT_SERVER_URL=https://basal.example.com`.
const defaultServerUrl = String.fromEnvironment(
  'DEFAULT_SERVER_URL',
  defaultValue: 'https://basal.sabyabhoi.com',
);
