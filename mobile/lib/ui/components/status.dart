import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../format/format.dart';
import '../theme/theme.dart';
import 'buttons.dart';

/// One `caption` line under the Today header: "Synced 12 min ago", "Syncing…" (rotating icon,
/// static under reduced motion), "Last sync failed · Retry", "Offline · showing data from
/// 9:14 AM" (no connection) or "Couldn't load · showing data from 9:14 AM" (any other error).
class SyncLine extends StatelessWidget {
  const SyncLine({
    super.key,
    required this.connection,
    required this.now,
    required this.onRetry,
    this.syncing = false,
    this.staleSince,
    this.offline = false,
  });

  final Connection? connection;
  final DateTime now;
  final VoidCallback onRetry;

  /// A sync or the import is running.
  final bool syncing;

  /// Set when the last load failed: when the data on screen was loaded.
  final DateTime? staleSince;

  /// The failed load could not reach the server (rather than a server or parse error).
  final bool offline;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final style = BasalType.caption.copyWith(color: c.textMuted);
    final use24h = MediaQuery.alwaysUse24HourFormatOf(context);
    final stale = staleSince;
    final conn = connection;
    final Widget line;
    if (stale != null) {
      line = Text(
        '${offline ? 'Offline' : "Couldn't load"} · showing data from '
        '${formatTime(stale, use24h: use24h)}',
        style: style,
      );
    } else if (syncing) {
      line = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _Spinning(
            child: Icon(Ph.arrowsClockwise, size: 14, color: c.textMuted),
          ),
          const SizedBox(width: Space.s4),
          Flexible(child: Text('Syncing…', style: style)),
        ],
      );
    } else if (conn?.lastSyncError != null) {
      line = Semantics(
        button: true,
        label: 'Last sync failed. Retry',
        onTap: onRetry,
        excludeSemantics: true,
        child: InkWell(
          onTap: onRetry,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Space.touch),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              widthFactor: 1,
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Last sync failed',
                      style: style.copyWith(color: c.error),
                    ),
                    TextSpan(text: ' · ', style: style),
                    TextSpan(
                      text: 'Retry',
                      style: style.copyWith(color: c.accent),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      final at = conn?.lastSyncAt;
      line = Text(
        at == null
            ? 'Not synced yet'
            : 'Synced ${formatAgo(now.difference(at.instant))}',
        style: style,
      );
    }
    return Semantics(liveRegion: true, child: line);
  }
}

class _Spinning extends StatefulWidget {
  const _Spinning({required this.child});

  final Widget child;

  @override
  State<_Spinning> createState() => _SpinningState();
}

class _SpinningState extends State<_Spinning>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.reduceMotion) {
      _c.stop();
      _c.value = 0;
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _c, child: widget.child);
}

/// Inline at the top of the content for a state that persists (never a modal or toast): a
/// `surface` panel with a 1px `border`, an icon, one sentence and one action.
class InlineBanner extends StatelessWidget {
  const InlineBanner({
    super.key,
    required this.icon,
    required this.text,
    this.actionLabel,
    this.onAction,
    this.busy = false,
    this.footnote,
  });

  final IconData icon;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool busy;

  /// A follow-up line (the result of the last attempt), in `textMuted`.
  final String? footnote;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: Radii.surfaceRadius,
        border: Border.all(color: c.border),
      ),
      padding: const EdgeInsets.fromLTRB(
        Space.s16,
        Space.s16,
        Space.s16,
        Space.s8,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 20, color: c.text),
              const SizedBox(width: Space.s12),
              Expanded(
                child: Text(
                  text,
                  style: BasalType.body.copyWith(color: c.text),
                ),
              ),
            ],
          ),
          if (footnote != null) ...[
            const SizedBox(height: Space.s8),
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 32),
              child: Text(
                footnote!,
                style: BasalType.label.copyWith(color: c.textMuted),
              ),
            ),
          ],
          if (actionLabel != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: LinkButton(
                label: actionLabel!,
                onPressed: onAction,
                loading: busy,
              ),
            ),
        ],
      ),
    );
  }
}

/// The Today / Recovery sky wash: `skyTop` fading to `bg` over 320px (below any status-bar
/// [topInset]), behind the header.
class SkyWash extends StatelessWidget {
  const SkyWash({super.key, required this.child, this.topInset = 0});

  final Widget child;
  final double topInset;

  static const height = 320.0;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Stack(
      children: [
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          height: height + topInset,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [c.skyTop, c.bg],
                ),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}

/// A centred inline failure with **Try again** (a failed first load).
class LoadFailed extends StatelessWidget {
  const LoadFailed({super.key, required this.onRetry, this.message});

  final VoidCallback onRetry;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.s48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            message ?? "Couldn't load this. Check your connection.",
            textAlign: TextAlign.center,
            style: BasalType.body.copyWith(color: c.textMuted),
          ),
          const SizedBox(height: Space.s16),
          SecondaryButton(label: 'Try again', onPressed: onRetry),
        ],
      ),
    );
  }
}
