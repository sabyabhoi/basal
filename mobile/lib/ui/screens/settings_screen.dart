import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../auth/session.dart';
import '../../format/copy.dart';
import '../../format/format.dart';
import '../../links.dart';
import '../../state/settings_controller.dart';
import '../components/buttons.dart';
import '../components/layout.dart';
import '../components/segmented_pill.dart';
import '../components/status.dart';
import '../components/text_field.dart';
import '../theme/theme.dart';
import 'signed_in.dart';

/// Settings (pushed from the avatar): Account, Fitbit, Daily step goal, Appearance, About.
class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.services});

  final Services services;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Services get s => widget.services;
  late final StepGoalController _goal = StepGoalController(
    s.repo,
    onSaved: s.connection.dataChanged,
  );

  bool _confirmDisconnect = false;
  bool _disconnecting = false;
  String? _disconnectError;

  @override
  void initState() {
    super.initState();
    _goal.load();
  }

  @override
  void dispose() {
    _goal.dispose();
    super.dispose();
  }

  Future<void> _disconnect({required bool deleteData}) async {
    setState(() {
      _disconnecting = true;
      _disconnectError = null;
    });
    try {
      await s.repo.disconnect(deleteData: deleteData);
      await s.connection.reload(); // routes to Connect your Fitbit
    } on Object {
      if (mounted) {
        setState(() => _disconnectError = "That didn't go through. Try again.");
      }
    }
    if (mounted) setState(() => _disconnecting = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.only(top: Space.s8, bottom: Space.s48),
        children: [
          ContentColumn(
            children: [
              Section(
                title: 'Account',
                child: PanelRows(
                  children: [
                    _Row(label: 'Email', value: s.session.user?.email ?? ''),
                    _Row(
                      label: 'Server',
                      value: serverHost(s.session.serverUrl),
                    ),
                    _ActionRow(label: 'Sign out', onTap: s.session.logout),
                  ],
                ),
              ),
              Section(
                title: 'Fitbit',
                child: ListenableBuilder(
                  listenable: Listenable.merge([s.connection, s.connect]),
                  builder: (context, _) => _fitbit(context, c),
                ),
              ),
              Section(
                title: 'Daily step goal',
                child: ListenableBuilder(
                  listenable: _goal,
                  builder: (context, _) => _stepGoal(c),
                ),
              ),
              Section(
                title: 'Appearance',
                child: ListenableBuilder(
                  listenable: s.appearance,
                  builder: (context, _) => SegmentedPill<ThemeMode>(
                    options: const [
                      ThemeMode.system,
                      ThemeMode.light,
                      ThemeMode.dark,
                    ],
                    labelOf: (m) => switch (m) {
                      ThemeMode.system => 'System',
                      ThemeMode.light => 'Light',
                      ThemeMode.dark => 'Dark',
                    },
                    selected: s.appearance.mode,
                    onChanged: s.appearance.set,
                    semanticLabel: 'Theme',
                  ),
                ),
              ),
              Section(
                title: 'About',
                child: PanelRows(
                  children: [
                    const _Row(label: 'Version', value: appVersion),
                    _ActionRow(
                      label: 'Open-source licences',
                      onTap: () => showLicensePage(
                        context: context,
                        applicationName: 'Basal',
                        applicationVersion: appVersion,
                      ),
                    ),
                    _ActionRow(
                      label: 'Scores explained',
                      onTap: () => s.open(Links.scores),
                    ),
                    _ActionRow(
                      label: 'Source code',
                      onTap: () => s.open(Links.repo),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _fitbit(BuildContext context, BasalColors c) {
    final conn = s.connection.connection;
    if (conn == null) return const SizedBox.shrink();
    final banner = connectionBanner(conn, s.now());
    final at = conn.lastSyncAt;
    final syncing = s.connection.syncing || s.connection.importing;
    final status = syncing
        ? 'Syncing…'
        : conn.lastSyncError != null
        ? 'Last sync failed'
        : at == null
        ? 'Not synced yet'
        : 'Last synced ${formatAgo(s.now().difference(at.instant))}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (banner != null) ...[
          InlineBanner(icon: Ph.warningCircle, text: banner),
          const SizedBox(height: Space.s12),
        ],
        PanelRows(
          children: [
            _Row(
              label: connectionWords(conn),
              value: status,
              valueStyle: BasalType.label,
            ),
            _ActionRow(
              label: 'Sync now',
              icon: Ph.arrowsClockwise,
              onTap: syncing ? null : s.connection.syncNow,
            ),
            if (needsReconnect(conn, s.now()))
              _ActionRow(
                label: 'Reconnect',
                busy: s.connect.busy,
                onTap: s.connect.connect,
                footnote: s.connect.message,
              ),
            _disconnectRow(c),
          ],
        ),
      ],
    );
  }

  Widget _disconnectRow(BasalColors c) {
    if (!_confirmDisconnect) {
      return _ActionRow(
        label: 'Disconnect',
        destructive: true,
        onTap: () => setState(() => _confirmDisconnect = true),
      );
    }
    final err = _disconnectError;
    return Padding(
      padding: const EdgeInsets.all(Space.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Disconnect your Fitbit? Basal stops syncing. You can keep what has synced or delete it.',
            style: BasalType.body.copyWith(color: c.text),
          ),
          const SizedBox(height: Space.s16),
          SecondaryButton(
            label: 'Keep my data',
            onPressed: _disconnecting
                ? null
                : () => _disconnect(deleteData: false),
          ),
          const SizedBox(height: Space.s8),
          SecondaryButton(
            label: 'Delete my data too',
            onPressed: _disconnecting
                ? null
                : () => _disconnect(deleteData: true),
          ),
          const SizedBox(height: Space.s8),
          Center(
            child: LinkButton(
              label: 'Cancel',
              onPressed: _disconnecting
                  ? null
                  : () => setState(() {
                      _confirmDisconnect = false;
                      _disconnectError = null;
                    }),
            ),
          ),
          if (err != null) FieldError(err),
        ],
      ),
    );
  }

  Widget _stepGoal(BasalColors c) {
    final g = _goal.goal;
    if (g == null) {
      return Panel(
        padding: const EdgeInsets.all(Space.s16),
        child: _goal.error == null
            ? Text('…', style: BasalType.value.copyWith(color: c.textMuted))
            : Row(
                children: [
                  Expanded(
                    child: Text(
                      "Couldn't load your step goal.",
                      style: BasalType.body.copyWith(color: c.textMuted),
                    ),
                  ),
                  LinkButton(label: 'Try again', onPressed: _goal.load),
                ],
              ),
      );
    }
    return Panel(
      padding: const EdgeInsets.all(Space.s16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              RoundIconButton(
                icon: Ph.minus,
                semanticLabel: 'Decrease step goal by 500',
                onPressed: _goal.canDecrease
                    ? () => _goal.change(-Settings.goalStep)
                    : null,
              ),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  label: 'Daily step goal ${formatNumber(g)} steps',
                  excludeSemantics: true,
                  child: Column(
                    children: [
                      Text(
                        formatNumber(g),
                        textAlign: TextAlign.center,
                        style: BasalType.value.copyWith(color: c.text),
                      ),
                      Text(
                        'steps a day',
                        textAlign: TextAlign.center,
                        style: BasalType.caption.copyWith(color: c.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
              RoundIconButton(
                icon: Ph.plus,
                semanticLabel: 'Increase step goal by 500',
                onPressed: _goal.canIncrease
                    ? () => _goal.change(Settings.goalStep)
                    : null,
              ),
            ],
          ),
          if (_goal.saveFailed) ...[
            const SizedBox(height: Space.s8),
            const FieldError("Couldn't save your step goal. Try again."),
          ],
        ],
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.label, required this.value, this.valueStyle});

  final String label;
  final String value;
  final TextStyle? valueStyle;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Semantics(
      label: '$label, $value',
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: Space.s16,
            vertical: Space.s12,
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.s12,
            runSpacing: Space.s4,
            children: [
              Text(label, style: BasalType.body.copyWith(color: c.text)),
              Text(
                value,
                style: (valueStyle ?? BasalType.body).copyWith(
                  color: c.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.label,
    required this.onTap,
    this.icon,
    this.busy = false,
    this.destructive = false,
    this.footnote,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;
  final bool busy;

  /// Destructive actions (Disconnect) read in `error` instead of `accent`.
  final bool destructive;
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final color = onTap == null
        ? c.textFaint
        : destructive
        ? c.error
        : c.accent;
    return Semantics(
      button: true,
      enabled: onTap != null && !busy,
      label: busy ? '$label, in progress' : label,
      onTap: busy ? null : onTap,
      excludeSemantics: true,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Space.s16,
              vertical: Space.s12,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: 20, color: color),
                      const SizedBox(width: Space.s12),
                    ],
                    Expanded(
                      child: Text(
                        busy ? '$label…' : label,
                        style: BasalType.body.copyWith(color: color),
                      ),
                    ),
                  ],
                ),
                if (footnote != null) ...[
                  const SizedBox(height: Space.s4),
                  Text(
                    footnote!,
                    style: BasalType.label.copyWith(color: c.textMuted),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
