import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data/repository/landmark_repository.dart';
import 'ui/home_shell.dart';
import 'workers/sync_worker.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // Deliberately not awaited before runApp. Registering work with WorkManager
  // crosses a platform channel into Play Services, which on a busy device can
  // take many seconds — and anything awaited here holds back the first frame,
  // leaving the user on a blank launch screen. SyncScheduler registers itself
  // lazily on first use instead, so the UI paints immediately either way.
  runApp(const SmartLandmarksApp());

  SyncScheduler.ensureInitialized();
}

class SmartLandmarksApp extends StatelessWidget {
  const SmartLandmarksApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider(
      create: (_) => LandmarkRepository()..bootstrap(),
      child: MaterialApp(
        title: 'Smart Landmarks',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF00695C)),
          useMaterial3: true,
          appBarTheme: const AppBarTheme(centerTitle: false),
        ),
        home: const HomeShell(),
      ),
    );
  }
}
