import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/location_service.dart';
import '../data/api/landmark_api.dart';
import '../data/repository/landmark_repository.dart';
import '../models/landmark.dart';
import '../models/visit.dart';
import 'score_palette.dart';
import 'widgets/feedback.dart';

/// Detail view for one landmark, opened from a map marker or a list row.
///
/// Also owns the visit flow (requirement 3): grab GPS, hand the visit to the
/// repository, then watch the local row until the background worker resolves
/// its job and the distance appears. The sheet never polls the network itself.
Future<void> showLandmarkSheet(
  BuildContext context,
  Landmark landmark,
  ScoreScale scale,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _LandmarkSheet(landmark: landmark, scale: scale),
  );
}

class _LandmarkSheet extends StatefulWidget {
  final Landmark landmark;
  final ScoreScale scale;

  const _LandmarkSheet({required this.landmark, required this.scale});

  @override
  State<_LandmarkSheet> createState() => _LandmarkSheetState();
}

class _LandmarkSheetState extends State<_LandmarkSheet> {
  bool _submitting = false;

  /// Local id of the visit started from this sheet, so we can show its progress
  /// inline rather than making the user go to the Activity tab.
  int? _watchedVisitId;

  Future<void> _visit() async {
    final repo = context.read<LandmarkRepository>();
    setState(() => _submitting = true);

    try {
      final visit = await repo.visitLandmark(widget.landmark);
      if (!mounted) return;
      setState(() => _watchedVisitId = visit.localId);

      showSuccess(
        context,
        repo.isOnline
            ? 'Visit recorded. Waiting for the server to measure the distance…'
            : 'Offline — visit queued. It will sync when you are back online.',
      );
    } on LocationException catch (e) {
      if (!mounted) return;
      await showError(context, e.message, title: 'Location unavailable');
    } on ApiException catch (e) {
      if (!mounted) return;
      await showError(context, e.message, title: 'Visit failed');
    } catch (e) {
      if (!mounted) return;
      await showError(context, '$e', title: 'Visit failed');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<LandmarkRepository>();
    final l = widget.landmark;
    final theme = Theme.of(context);

    // Read the watched visit back out of the repository each build, so the
    // 2-second cache re-read drives this UI with no extra plumbing.
    final watched = _watchedVisitId == null
        ? null
        : repo.visits.where((v) => v.localId == _watchedVisitId).firstOrNull;

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 24,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (l.imageUrl != null)
              LandmarkThumb(
                url: l.imageUrl,
                width: double.infinity,
                height: 170,
                radius: BorderRadius.circular(14),
              ),
            const SizedBox(height: 14),
            Text(
              l.title,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                ScoreBadge(score: l.score, scale: widget.scale),
                _Pill(
                  icon: Icons.how_to_reg,
                  label: '${l.visitCount} visits',
                ),
                _Pill(
                  icon: Icons.straighten,
                  label: 'avg ${formatDistance(l.avgDistance)}',
                ),
              ],
            ),
            const SizedBox(height: 14),
            _KeyValue(
              label: 'Coordinates',
              value:
                  '${l.lat.toStringAsFixed(5)}, ${l.lon.toStringAsFixed(5)}',
            ),
            _KeyValue(label: 'Score band', value: widget.scale.bandFor(l.score)),
            _KeyValue(label: 'Raw score', value: l.score.toStringAsFixed(2)),
            const SizedBox(height: 18),

            if (watched != null) _VisitProgress(visit: watched),
            if (watched != null) const SizedBox(height: 12),

            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _submitting ? null : _visit,
                icon: _submitting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.location_on),
                label: Text(
                  _submitting ? 'Getting your location…' : 'Visit this landmark',
                ),
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Uses your current GPS position. The server measures the distance '
              'in the background, so the result appears a few seconds later.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Live status of the visit started from this sheet.
class _VisitProgress extends StatelessWidget {
  final Visit visit;

  const _VisitProgress({required this.visit});

  @override
  Widget build(BuildContext context) {
    final (icon, color, title, subtitle) = switch (visit.status) {
      VisitStatus.queued => (
        Icons.cloud_upload_outlined,
        const Color(0xFF616161),
        'Queued',
        'Waiting for a connection to send this visit.',
      ),
      VisitStatus.pending => (
        Icons.hourglass_top,
        const Color(0xFFF9A825),
        'Processing…',
        'Job #${visit.jobId ?? '—'} is being measured by the server.',
      ),
      VisitStatus.done => (
        Icons.check_circle,
        const Color(0xFF2E7D32),
        'Distance: ${formatDistance(visit.distance ?? 0)}',
        'You were this far from the landmark.',
      ),
      VisitStatus.failed => (
        Icons.error_outline,
        const Color(0xFFD32F2F),
        'Visit failed',
        visit.error ?? 'The server could not process this visit.',
      ),
    };

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          if (visit.status == VisitStatus.pending)
            SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2, color: color),
            )
          else
            Icon(icon, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontWeight: FontWeight.w700, color: color),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final IconData icon;
  final String label;

  const _Pill({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Text(label, style: const TextStyle(fontSize: 12)),
        ],
      ),
    );
  }
}

class _KeyValue extends StatelessWidget {
  final String label;
  final String value;

  const _KeyValue({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: scheme.outline),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}
