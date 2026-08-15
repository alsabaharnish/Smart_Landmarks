import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

/// Requirement 9 in one place: successes are a SnackBar, failures are a dialog
/// the user has to acknowledge, so an error can never scroll past unnoticed.

void showSuccess(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle, color: Colors.white, size: 20),
            const SizedBox(width: 10),
            Expanded(child: Text(message)),
          ],
        ),
        backgroundColor: const Color(0xFF2E7D32),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
}

void showInfo(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 3),
      ),
    );
}

Future<void> showError(
  BuildContext context,
  String message, {
  String title = 'Something went wrong',
}) async {
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.error_outline, color: Color(0xFFD32F2F)),
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: const Text('OK'),
        ),
      ],
    ),
  );
}

Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: destructive
              ? FilledButton.styleFrom(backgroundColor: const Color(0xFFD32F2F))
              : null,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Thin strip shown above content when the device has no connection, so the
/// user understands why they are looking at cached data.
class OfflineBanner extends StatelessWidget {
  final int queued;

  const OfflineBanner({super.key, this.queued = 0});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF37474F),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            const Icon(Icons.cloud_off, size: 16, color: Colors.white),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                queued > 0
                    ? 'Offline — showing cached data. $queued visit'
                          '${queued == 1 ? '' : 's'} will sync automatically.'
                    : 'Offline — showing cached data.',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Shown when the server answered but rejected the request — most importantly a
/// 403 from a wrong or expired key, which otherwise looks identical to "there
/// are simply no landmarks". Distinct from [OfflineBanner]: that one means we
/// never reached the server at all.
class ApiErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  final VoidCallback onDismiss;

  const ApiErrorBanner({
    super.key,
    required this.message,
    required this.onRetry,
    required this.onDismiss,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFFB3261E),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(Icons.warning_amber, size: 17, color: Colors.white),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
            TextButton(
              onPressed: onRetry,
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                visualDensity: VisualDensity.compact,
              ),
              child: const Text('Retry'),
            ),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: onDismiss,
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 17, color: Colors.white),
            ),
          ],
        ),
      ),
    );
  }
}

/// Image that degrades gracefully: landmarks with `image: ""` are common in the
/// live data, and a cached image must still render with no connection.
class LandmarkThumb extends StatelessWidget {
  final String? url;
  final double width;
  final double height;
  final BorderRadius? radius;

  const LandmarkThumb({
    super.key,
    required this.url,
    this.width = 64,
    this.height = 64,
    this.radius,
  });

  @override
  Widget build(BuildContext context) {
    final border = radius ?? BorderRadius.circular(10);
    final placeholder = Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: border,
      ),
      child: Icon(
        Icons.photo_outlined,
        size: width * 0.4,
        color: Theme.of(context).colorScheme.outline,
      ),
    );

    if (url == null) return placeholder;

    // CachedNetworkImage rather than Image.network: it writes to disk, so a
    // landmark photo fetched while online is still there when the device is
    // offline. Image.network only holds an in-memory cache that dies with the
    // process, which would leave the offline list full of grey boxes.
    return ClipRRect(
      borderRadius: border,
      child: CachedNetworkImage(
        imageUrl: url!,
        width: width,
        height: height,
        fit: BoxFit.cover,
        placeholder: (_, _) => placeholder,
        errorWidget: (_, _, _) => placeholder,
      ),
    );
  }
}
