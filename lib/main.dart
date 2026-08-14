import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'data/repository/landmark_repository.dart';
import 'ui/home_shell.dart';
import 'workers/sync_worker.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Registers the background isolate entry point and the 15-minute safety-net
  // task. Done before runApp so a visit created on the first screen already has
  // somewhere to be scheduled.
  await SyncScheduler.initialize();

  runApp(const SmartLandmarksApp());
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
