import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../core/config.dart';
import '../data/repository/landmark_repository.dart';
import '../models/landmark.dart';
import 'landmark_detail_sheet.dart';
import 'score_palette.dart';

/// Requirement 2. OpenStreetMap tiles through flutter_map — the assignment
/// lists OSM as an accepted option and it needs no billing-enabled API key,
/// so the project builds and runs on any machine straight from the repo.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _controller = MapController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _recentre() => _controller.move(
    const LatLng(Config.bdCenterLat, Config.bdCenterLon),
    Config.bdInitialZoom,
  );

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<LandmarkRepository>();
    final landmarks = repo.landmarks;
    final scale = ScoreScale.from(landmarks.map((l) => l.score));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Map'),
        actions: [
          IconButton(
            tooltip: 'Re-centre on Bangladesh',
            onPressed: _recentre,
            icon: const Icon(Icons.center_focus_strong),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: repo.isRefreshing ? null : repo.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _controller,
            options: const MapOptions(
              // Requirement: the map opens centred on Bangladesh.
              initialCenter: LatLng(Config.bdCenterLat, Config.bdCenterLon),
              initialZoom: Config.bdInitialZoom,
              minZoom: 3,
              maxZoom: 18,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                // OSM's tile usage policy requires an identifying agent.
                userAgentPackageName: 'com.cse489.smartlandmarks',
                maxNativeZoom: 19,
              ),
              MarkerLayer(
                markers: [
                  for (final l in landmarks)
                    Marker(
                      point: LatLng(l.lat, l.lon),
                      width: 42,
                      height: 42,
                      alignment: Alignment.topCenter,
                      child: _ScoreMarker(
                        landmark: l,
                        color: scale.colorFor(l.score),
                        onTap: () => showLandmarkSheet(context, l, scale),
                      ),
                    ),
                ],
              ),
              const RichAttributionWidget(
                attributions: [
                  TextSourceAttribution('OpenStreetMap contributors'),
                ],
              ),
            ],
          ),

          if (repo.isLoading)
            const Center(child: CircularProgressIndicator())
          else if (landmarks.isEmpty)
            const Center(
              child: Card(
                margin: EdgeInsets.all(32),
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    'No landmarks cached yet.\nPull a refresh once you are online.',
                    textAlign: TextAlign.center,
                  ),
                ),
              ),
            ),

          Positioned(left: 12, bottom: 24, child: _Legend(scale: scale)),
        ],
      ),
    );
  }
}

/// A pin whose fill encodes the score. Colour comes from [ScoreScale], which
/// ranks scores rather than thresholding them — see score_palette.dart for why
/// fixed bands do not work against this API's numbers.
class _ScoreMarker extends StatelessWidget {
  final Landmark landmark;
  final Color color;
  final VoidCallback onTap;

  const _ScoreMarker({
    required this.landmark,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      // A tooltip gives the title on long-press without opening the sheet.
      child: Tooltip(
        message: '${landmark.title}\nScore ${formatScore(landmark.score)}',
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: color,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white, width: 2.5),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black38,
                    blurRadius: 4,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: const Icon(Icons.place, size: 14, color: Colors.white),
            ),
            // Little stem so the circle reads as a pin anchored to the point.
            Container(width: 2, height: 8, color: Colors.white70),
          ],
        ),
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  final ScoreScale scale;

  const _Legend({required this.scale});

  @override
  Widget build(BuildContext context) {
    if (scale.isEmpty) return const SizedBox.shrink();
    return Card(
      elevation: 3,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Score',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 5),
            Container(
              width: 108,
              height: 8,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                gradient: LinearGradient(
                  colors: [
                    ScoreScale.rampColor(0),
                    ScoreScale.rampColor(0.5),
                    ScoreScale.rampColor(1),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 4),
            SizedBox(
              width: 108,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatScore(scale.min),
                    style: const TextStyle(fontSize: 9),
                  ),
                  Text(
                    formatScore(scale.max),
                    style: const TextStyle(fontSize: 9),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
