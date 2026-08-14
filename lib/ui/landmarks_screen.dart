import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/repository/landmark_repository.dart';
import '../models/landmark.dart';
import 'landmark_detail_sheet.dart';
import 'score_palette.dart';
import 'widgets/feedback.dart';

enum _Sort {
  scoreDesc('Score: high → low'),
  scoreAsc('Score: low → high'),
  titleAsc('Title: A → Z'),
  visitsDesc('Most visited');

  const _Sort(this.label);

  final String label;
}

/// Requirement 4: every landmark as a list row showing title, score and image,
/// with sorting by score and filtering by a minimum score.
class LandmarksScreen extends StatefulWidget {
  const LandmarksScreen({super.key});

  @override
  State<LandmarksScreen> createState() => _LandmarksScreenState();
}

class _LandmarksScreenState extends State<LandmarksScreen> {
  _Sort _sort = _Sort.scoreDesc;

  /// Null means "no minimum". Stored as an absolute score, but presented as a
  /// slider over the actual data range — see [_FilterBar] for why.
  double? _minScore;

  String _query = '';

  List<Landmark> _apply(List<Landmark> source) {
    final list = source.where((l) {
      if (_minScore != null && l.score < _minScore!) return false;
      if (_query.isNotEmpty &&
          !l.title.toLowerCase().contains(_query.toLowerCase())) {
        return false;
      }
      return true;
    }).toList();

    list.sort(switch (_sort) {
      _Sort.scoreDesc => (a, b) => b.score.compareTo(a.score),
      _Sort.scoreAsc => (a, b) => a.score.compareTo(b.score),
      _Sort.titleAsc => (a, b) =>
          a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      _Sort.visitsDesc => (a, b) => b.visitCount.compareTo(a.visitCount),
    });
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<LandmarkRepository>();
    final all = repo.landmarks;
    final scale = ScoreScale.from(all.map((l) => l.score));
    final visible = _apply(all);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Landmarks'),
        actions: [
          PopupMenuButton<_Sort>(
            tooltip: 'Sort',
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (s) => setState(() => _sort = s),
            itemBuilder: (_) => [
              for (final s in _Sort.values)
                PopupMenuItem(value: s, child: Text(s.label)),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          _FilterBar(
            scale: scale,
            minScore: _minScore,
            sortLabel: _sort.label,
            onQuery: (q) => setState(() => _query = q),
            onMinScore: (v) => setState(() => _minScore = v),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Row(
              children: [
                Text(
                  '${visible.length} of ${all.length} landmarks',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const Spacer(),
                if (repo.lastSync != null)
                  Text(
                    'Synced ${_ago(repo.lastSync!)}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: repo.refresh,
              child: repo.isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : visible.isEmpty
                  ? _Empty(hasData: all.isNotEmpty)
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                      itemCount: visible.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => _LandmarkTile(
                        landmark: visible[i],
                        scale: scale,
                        onTap: () =>
                            showLandmarkSheet(context, visible[i], scale),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inSeconds < 60) return 'just now';
  if (d.inMinutes < 60) return '${d.inMinutes}m ago';
  if (d.inHours < 24) return '${d.inHours}h ago';
  return '${d.inDays}d ago';
}

class _FilterBar extends StatelessWidget {
  final ScoreScale scale;
  final double? minScore;
  final String sortLabel;
  final ValueChanged<String> onQuery;
  final ValueChanged<double?> onMinScore;

  const _FilterBar({
    required this.scale,
    required this.minScore,
    required this.sortLabel,
    required this.onQuery,
    required this.onMinScore,
  });

  @override
  Widget build(BuildContext context) {
    // The slider spans the range actually present in the data. A fixed 0–100
    // slider would be useless here: this API's scores are large negatives, so
    // every landmark would sit below zero and the control would do nothing.
    final lo = scale.isEmpty ? 0.0 : scale.min;
    final hi = scale.isEmpty ? 1.0 : scale.max;
    final usable = hi > lo;
    final value = (minScore ?? lo).clamp(lo, hi);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            onChanged: onQuery,
            decoration: InputDecoration(
              hintText: 'Search by title',
              prefixIcon: const Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              const Icon(Icons.filter_alt_outlined, size: 16),
              const SizedBox(width: 6),
              Text(
                'Min score',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Expanded(
                child: Slider(
                  value: value,
                  min: lo,
                  max: usable ? hi : lo + 1,
                  label: formatScore(value),
                  // Snapping to the lowest score means "show everything", which
                  // is the natural resting state of the control.
                  onChanged: usable
                      ? (v) => onMinScore(v <= lo ? null : v)
                      : null,
                ),
              ),
              SizedBox(
                width: 62,
                child: Text(
                  minScore == null ? 'All' : '≥ ${formatScore(minScore!)}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          Row(
            children: [
              Chip(
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.sort, size: 14),
                label: Text(sortLabel, style: const TextStyle(fontSize: 11)),
              ),
              if (minScore != null) ...[
                const SizedBox(width: 6),
                ActionChip(
                  visualDensity: VisualDensity.compact,
                  avatar: const Icon(Icons.clear, size: 14),
                  label: const Text(
                    'Clear filter',
                    style: TextStyle(fontSize: 11),
                  ),
                  onPressed: () => onMinScore(null),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class _LandmarkTile extends StatelessWidget {
  final Landmark landmark;
  final ScoreScale scale;
  final VoidCallback onTap;

  const _LandmarkTile({
    required this.landmark,
    required this.scale,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              LandmarkThumb(url: landmark.imageUrl, width: 62, height: 62),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      landmark.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    ScoreBadge(
                      score: landmark.score,
                      scale: scale,
                      dense: true,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${landmark.visitCount} visits · '
                      '${landmark.lat.toStringAsFixed(3)}, '
                      '${landmark.lon.toStringAsFixed(3)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right),
            ],
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final bool hasData;

  const _Empty({required this.hasData});

  @override
  Widget build(BuildContext context) {
    // Must stay scrollable so RefreshIndicator still works on an empty list.
    return ListView(
      children: [
        const SizedBox(height: 80),
        Icon(
          hasData ? Icons.filter_alt_off : Icons.travel_explore,
          size: 48,
          color: Theme.of(context).colorScheme.outline,
        ),
        const SizedBox(height: 12),
        Text(
          hasData
              ? 'No landmarks match the current filter.'
              : 'Nothing cached yet. Pull down to fetch landmarks.',
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}
