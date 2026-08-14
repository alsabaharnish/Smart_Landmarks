import 'package:flutter/material.dart';

/// Maps a landmark's score onto a low→high colour ramp for the map markers
/// (requirement 2) and the list badges.
///
/// The obvious implementation — fixed thresholds like "under 10 is red" — is
/// wrong against this backend. Real scores from the live API run from about
/// -89,000 down to -1,550,000, because the server's formula penalises distance
/// and most recorded visits were made from far away. Any hard-coded band would
/// paint every single marker the same colour.
///
/// A plain min/max stretch is not much better: one extreme outlier drags every
/// other landmark into the same corner of the ramp. So the scale is built from
/// the *ranks* of the scores. Position in the sorted order, not raw magnitude,
/// decides the colour, which guarantees the full ramp is used and stays
/// readable whatever range the server decides to hand out this semester.
class ScoreScale {
  /// Sorted ascending; index of a score is its rank.
  final List<double> _sorted;

  final double min;
  final double max;

  ScoreScale._(this._sorted, this.min, this.max);

  factory ScoreScale.from(Iterable<double> scores) {
    final sorted = scores.toList()..sort();
    if (sorted.isEmpty) return ScoreScale._(const [], 0, 0);
    return ScoreScale._(sorted, sorted.first, sorted.last);
  }

  bool get isEmpty => _sorted.isEmpty;

  /// 0.0 for the lowest-scoring landmark, 1.0 for the highest.
  double fraction(double score) {
    if (_sorted.length < 2) return 1;
    // Number of entries strictly below this score, so ties share a position.
    var lo = 0;
    var hi = _sorted.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_sorted[mid] < score) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo / (_sorted.length - 1);
  }

  /// Red (worst) → amber → green (best).
  Color colorFor(double score) => rampColor(fraction(score));

  /// Human label for the legend and detail sheet.
  String bandFor(double score) {
    final f = fraction(score);
    if (f >= 0.75) return 'High';
    if (f >= 0.45) return 'Medium';
    if (f >= 0.2) return 'Low';
    return 'Lowest';
  }

  static Color rampColor(double t) {
    final f = t.clamp(0.0, 1.0);
    // Two-leg interpolation keeps the middle a readable amber rather than the
    // muddy brown a direct red→green lerp passes through.
    if (f < 0.5) {
      return Color.lerp(
        const Color(0xFFD32F2F),
        const Color(0xFFF9A825),
        f / 0.5,
      )!;
    }
    return Color.lerp(
      const Color(0xFFF9A825),
      const Color(0xFF2E7D32),
      (f - 0.5) / 0.5,
    )!;
  }
}

/// Compact score chip used in the list and on the detail sheet.
class ScoreBadge extends StatelessWidget {
  final double score;
  final ScoreScale scale;
  final bool dense;

  const ScoreBadge({
    super.key,
    required this.score,
    required this.scale,
    this.dense = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = scale.colorFor(score);
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 8 : 10,
        vertical: dense ? 3 : 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.55)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.circle, size: dense ? 8 : 10, color: color),
          const SizedBox(width: 6),
          Text(
            formatScore(score),
            style: TextStyle(
              fontSize: dense ? 12 : 13,
              fontWeight: FontWeight.w600,
              color: color,
            ),
          ),
        ],
      ),
    );
  }
}

/// Scores can be in the millions, so thousands are abbreviated to keep list
/// rows from wrapping.
String formatScore(double score) {
  final abs = score.abs();
  if (abs >= 1000000) return '${(score / 1000000).toStringAsFixed(2)}M';
  if (abs >= 1000) return '${(score / 1000).toStringAsFixed(1)}k';
  return score.toStringAsFixed(1);
}

/// Distances come back in metres.
String formatDistance(double metres) {
  if (metres < 1000) return '${metres.toStringAsFixed(0)} m';
  return '${(metres / 1000).toStringAsFixed(2)} km';
}
