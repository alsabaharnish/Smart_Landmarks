import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repository/landmark_repository.dart';
import 'activity_screen.dart';
import 'landmarks_screen.dart';
import 'manage_screen.dart';
import 'map_screen.dart';
import 'widgets/feedback.dart';

/// The four tabs the assignment asks for: Map, Landmarks, Activity, Add/View.
///
/// An [IndexedStack] rather than swapping children keeps each tab's state — the
/// map camera, the sort/filter settings, half-typed form fields — alive when
/// the user tabs away and back.
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> with WidgetsBindingObserver {
  int _index = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back to the foreground is the moment results the background
    // worker committed while we were away should appear.
    if (state == AppLifecycleState.resumed && mounted) {
      context.read<LandmarkRepository>().onResumed();
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<LandmarkRepository>();
    final pending = repo.unsettledCount;

    return Scaffold(
      body: Column(
        children: [
          if (!repo.isOnline)
            OfflineBanner(queued: pending)
          // Only when we are online: offline already explains itself, and
          // stacking both banners would just be noise.
          else if (repo.lastError != null)
            ApiErrorBanner(
              message: repo.lastError!,
              onRetry: repo.refresh,
              onDismiss: repo.dismissError,
            ),
          Expanded(
            child: IndexedStack(
              index: _index,
              children: const [
                MapScreen(),
                LandmarksScreen(),
                ActivityScreen(),
                ManageScreen(),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() => _index = i),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map),
            label: 'Map',
          ),
          const NavigationDestination(
            icon: Icon(Icons.place_outlined),
            selectedIcon: Icon(Icons.place),
            label: 'Landmarks',
          ),
          NavigationDestination(
            icon: Badge(
              // Surfaces in-flight visits from anywhere in the app, so the user
              // knows something is still syncing without opening the tab.
              isLabelVisible: pending > 0,
              label: Text('$pending'),
              child: const Icon(Icons.history_outlined),
            ),
            selectedIcon: const Icon(Icons.history),
            label: 'Activity',
          ),
          const NavigationDestination(
            icon: Icon(Icons.add_location_alt_outlined),
            selectedIcon: Icon(Icons.add_location_alt),
            label: 'Add/View',
          ),
        ],
      ),
    );
  }
}
