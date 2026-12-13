import 'package:material_ui/material_ui.dart';

import '../components/status.dart';
import '../theme/theme.dart';
import 'signed_in.dart';
import 'sleep_screen.dart';
import 'steps_screen.dart';
import 'today_screen.dart';
import 'vitals_screen.dart';

/// The four tabs (Today, Sleep, Vitals, Steps) on a bottom NavigationBar. Each tab keeps its
/// own state and scroll position (IndexedStack).
class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.services});

  final Services services;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  void _go(int i) => setState(() => _tab = i);

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final s = widget.services;
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        // Hidden tabs keep their state but neither animate nor load (they load when shown).
        children: [
          for (final (i, tab) in [
            TodayScreen(
              services: s,
              active: _tab == 0,
              openSleep: () => _go(1),
              openSteps: () => _go(3),
            ),
            SleepScreen(services: s, active: _tab == 1),
            VitalsScreen(services: s, active: _tab == 2),
            StepsScreen(services: s, active: _tab == 3),
          ].indexed)
            TickerMode(enabled: _tab == i, child: tab),
        ],
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: c.border)),
        ),
        // Tab labels may grow to 150% so four destinations still fit at 200% text.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.5,
          child: NavigationBar(
            selectedIndex: _tab,
            onDestinationSelected: _go,
            animationDuration: context.motion(Motion.state),
            labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
            destinations: const [
              NavigationDestination(
                icon: Icon(Ph.house),
                selectedIcon: Icon(PhFill.house),
                label: 'Today',
              ),
              NavigationDestination(
                icon: Icon(Ph.moonStars),
                selectedIcon: Icon(PhFill.moonStars),
                label: 'Sleep',
              ),
              NavigationDestination(
                icon: Icon(Ph.heartbeat),
                selectedIcon: Icon(PhFill.heartbeat),
                label: 'Vitals',
              ),
              NavigationDestination(
                icon: Icon(Ph.sneakerMove),
                selectedIcon: Icon(PhFill.sneakerMove),
                label: 'Steps',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Tab screens reload when the selected day changes and when a sync or import poll brings
/// new data ([ConnectionController.revision]). A hidden tab (the IndexedStack keeps all four
/// alive) only notes that it is stale, and loads when it is shown again.
mixin FollowsDayAndSync<T extends StatefulWidget> on State<T> {
  Services get services;

  /// This tab is the one on screen.
  bool get isActive;

  int _revision = 0;
  bool _loaded = false;
  bool _dayDirty = false;
  bool _syncDirty = false;

  /// The first load, done the first time the tab is on screen.
  void initialLoad();

  /// The day changed: drop the old day's data and load the new one.
  void onDayChanged();

  /// New data may be on the server: reload, keeping what is on screen.
  void onSynced();

  /// Call from `initState`.
  void followDayAndSync() {
    _revision = services.connection.revision;
    services.connection.addListener(_onConnection);
    services.day.addListener(_onDay);
    activeChanged();
  }

  /// Call from `didUpdateWidget` when the tab may have been shown or hidden.
  void activeChanged() {
    if (!isActive) return;
    if (!_loaded) {
      _loaded = true;
      _dayDirty = _syncDirty = false;
      initialLoad();
    } else if (_dayDirty) {
      _dayDirty = _syncDirty = false;
      onDayChanged();
    } else if (_syncDirty) {
      _syncDirty = false;
      onSynced();
    }
  }

  void _onDay() {
    if (!_loaded) return; // the first load reads the current day
    if (isActive) {
      onDayChanged();
    } else {
      _dayDirty = true;
    }
  }

  void _onConnection() {
    final r = services.connection.revision;
    if (r == _revision) return;
    _revision = r;
    if (!_loaded) return;
    if (isActive) {
      onSynced();
    } else {
      _syncDirty = true;
    }
  }

  void unfollowDayAndSync() {
    services.connection.removeListener(_onConnection);
    services.day.removeListener(_onDay);
  }
}

/// A tab's scrolling body: pull to refresh (POST /api/sync), safe area, content column.
class TabBody extends StatelessWidget {
  const TabBody({
    super.key,
    required this.services,
    required this.children,
    this.wash = false,
  });

  final Services services;
  final List<Widget> children;

  /// The Today sky wash behind the header.
  final bool wash;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final top = MediaQuery.paddingOf(context).top;
    final content = Padding(
      padding: EdgeInsets.only(top: top + Space.s12, bottom: Space.s48),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Space.maxContentWidth),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.screen),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
    return RefreshIndicator(
      color: c.accent,
      backgroundColor: c.surface,
      onRefresh: services.connection.syncNow,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        children: [
          if (wash) SkyWash(topInset: top, child: content) else content,
        ],
      ),
    );
  }
}

/// Vertical space between sections (32) and inside a group (12).
const sectionGap = SizedBox(height: Space.section);
const groupGap = SizedBox(height: Space.s12);
