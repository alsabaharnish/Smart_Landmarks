import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';

import '../core/location_service.dart';
import '../data/api/landmark_api.dart';
import '../data/repository/landmark_repository.dart';
import '../models/landmark.dart';
import 'landmark_detail_sheet.dart';
import 'score_palette.dart';
import 'widgets/feedback.dart';

/// The fourth tab. "Add" is requirement 6; "View" is the management side of
/// requirement 7 — soft delete and restore, which need a screen of their own
/// because a deleted landmark disappears from every other list in the app.
class ManageScreen extends StatefulWidget {
  const ManageScreen({super.key});

  @override
  State<ManageScreen> createState() => _ManageScreenState();
}

class _ManageScreenState extends State<ManageScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabs = TabController(length: 2, vsync: this);

  @override
  void dispose() {
    _tabs.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Add / View'),
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(icon: Icon(Icons.add_location_alt), text: 'Add landmark'),
            Tab(icon: Icon(Icons.manage_search), text: 'Manage'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabs,
        children: const [_AddLandmarkForm(), _ManageList()],
      ),
    );
  }
}

// ------------------------------------------------------------------- add form

class _AddLandmarkForm extends StatefulWidget {
  const _AddLandmarkForm();

  @override
  State<_AddLandmarkForm> createState() => _AddLandmarkFormState();
}

class _AddLandmarkFormState extends State<_AddLandmarkForm>
    with AutomaticKeepAliveClientMixin {
  final _formKey = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _lat = TextEditingController();
  final _lon = TextEditingController();

  File? _image;
  bool _locating = false;
  bool _saving = false;

  // Keeps a half-filled form alive when the user tabs away to check the map.
  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    // Requirement 6 asks for the GPS location to be auto-fetched for a new
    // entry, so the form arrives pre-filled rather than waiting for a tap.
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetchLocation());
  }

  @override
  void dispose() {
    _title.dispose();
    _lat.dispose();
    _lon.dispose();
    super.dispose();
  }

  Future<void> _fetchLocation({bool announce = false}) async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final pos = await context.read<LandmarkRepository>().currentPosition();
      if (!mounted) return;
      _lat.text = pos.lat.toStringAsFixed(6);
      _lon.text = pos.lon.toStringAsFixed(6);
      if (announce && mounted) showSuccess(context, 'Location updated.');
    } catch (e) {
      // Silent on the automatic first attempt — the fields are still editable
      // by hand, so an unprompted error dialog on tab open would just be noise.
      // Catching everything, not just LocationException: this runs from a
      // post-frame callback, where anything that escapes is an unhandled async
      // error with no route back to the user.
      final message = e is LocationException ? e.message : '$e';
      if (announce && mounted) {
        await showError(context, message, title: 'Location unavailable');
      }
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picked = await ImagePicker().pickImage(
        source: source,
        // The API caps uploads at 2 MB, so downscale before we ever get there
        // rather than letting the server reject a full-resolution phone photo.
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 82,
      );
      if (picked != null && mounted) {
        setState(() => _image = File(picked.path));
      }
    } catch (e) {
      // A denied photo/camera permission arrives as a PlatformException, but
      // the picker can also fail on unreadable files and cancelled activities.
      final message = e is PlatformException
          ? (e.message ?? 'Could not open the picker.')
          : 'Could not open the picker: $e';
      if (mounted) {
        await showError(context, message, title: 'Image unavailable');
      }
    }
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;

    setState(() => _saving = true);
    try {
      await context.read<LandmarkRepository>().addLandmark(
        title: _title.text.trim(),
        lat: double.parse(_lat.text.trim()),
        lon: double.parse(_lon.text.trim()),
        image: _image,
      );
      if (!mounted) return;
      showSuccess(context, 'Landmark "${_title.text.trim()}" created.');
      _title.clear();
      setState(() => _image = null);
      await _fetchLocation();
    } on ApiException catch (e) {
      if (mounted) await showError(context, e.message, title: 'Create failed');
    } catch (e) {
      if (mounted) await showError(context, '$e', title: 'Create failed');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String? _validateCoord(String? v, {required double limit, required String n}) {
    final parsed = double.tryParse((v ?? '').trim());
    if (parsed == null) return 'Enter a number';
    if (parsed < -limit || parsed > limit) return '$n must be ±$limit';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final repo = context.watch<LandmarkRepository>();

    return AbsorbPointer(
      absorbing: _saving,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          if (!repo.isOnline)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: Card(
                color: Color(0xFFFFF3E0),
                child: ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text(
                    'Creating a landmark needs a connection',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  subtitle: Text(
                    'Unlike visits, new landmarks are not queued offline — the '
                    'image upload has to reach the server.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ),
            ),
          Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: _title,
                  textCapitalization: TextCapitalization.words,
                  decoration: const InputDecoration(
                    labelText: 'Title *',
                    hintText: 'e.g. Lalbagh Fort',
                    prefixIcon: Icon(Icons.title),
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) => (v ?? '').trim().isEmpty
                      ? 'A title is required'
                      : null,
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    Expanded(
                      child: TextFormField(
                        controller: _lat,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Latitude *',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) =>
                            _validateCoord(v, limit: 90, n: 'Latitude'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextFormField(
                        controller: _lon,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                          signed: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Longitude *',
                          border: OutlineInputBorder(),
                        ),
                        validator: (v) =>
                            _validateCoord(v, limit: 180, n: 'Longitude'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    onPressed: _locating
                        ? null
                        : () => _fetchLocation(announce: true),
                    icon: _locating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.my_location, size: 18),
                    label: Text(
                      _locating ? 'Getting GPS fix…' : 'Use my current location',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _ImagePickerCard(
                  image: _image,
                  onCamera: () => _pickImage(ImageSource.camera),
                  onGallery: () => _pickImage(ImageSource.gallery),
                  onClear: () => setState(() => _image = null),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _saving ? null : _submit,
                    icon: _saving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save),
                    label: Text(_saving ? 'Uploading…' : 'Create landmark'),
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(vertical: 15),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Sent as multipart/form-data — the server reads the photo from '
                  r'$_FILES, which stays empty for a raw JSON body.',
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

class _ImagePickerCard extends StatelessWidget {
  final File? image;
  final VoidCallback onCamera;
  final VoidCallback onGallery;
  final VoidCallback onClear;

  const _ImagePickerCard({
    required this.image,
    required this.onCamera,
    required this.onGallery,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.image_outlined, size: 18),
                const SizedBox(width: 8),
                const Text(
                  'Image (optional)',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                const Spacer(),
                if (image != null)
                  TextButton(onPressed: onClear, child: const Text('Remove')),
              ],
            ),
            if (image != null) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: Image.file(
                  image!,
                  height: 150,
                  width: double.infinity,
                  fit: BoxFit.cover,
                ),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onCamera,
                    icon: const Icon(Icons.photo_camera, size: 18),
                    label: const Text('Camera'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: onGallery,
                    icon: const Icon(Icons.photo_library, size: 18),
                    label: const Text('Gallery'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// --------------------------------------------------------------- manage tab

class _ManageList extends StatefulWidget {
  const _ManageList();

  @override
  State<_ManageList> createState() => _ManageListState();
}

class _ManageListState extends State<_ManageList> {
  List<({int id, String title, DateTime deletedAt})> _deleted = const [];

  @override
  void initState() {
    super.initState();
    _loadDeleted();
  }

  Future<void> _loadDeleted() async {
    final rows = await context.read<LandmarkRepository>().deletedLandmarks();
    if (mounted) setState(() => _deleted = rows);
  }

  Future<void> _delete(Landmark landmark) async {
    final ok = await confirm(
      context,
      title: 'Delete "${landmark.title}"?',
      message:
          'This is a soft delete — the landmark is hidden from the API but can '
          'be restored from this screen afterwards.',
      confirmLabel: 'Delete',
      destructive: true,
    );
    if (!ok || !mounted) return;

    try {
      await context.read<LandmarkRepository>().deleteLandmark(landmark);
      if (!mounted) return;
      showSuccess(context, '"${landmark.title}" deleted.');
      await _loadDeleted();
    } catch (e) {
      final message = e is ApiException ? e.message : '$e';
      if (mounted) await showError(context, message, title: 'Delete failed');
    }
  }

  Future<void> _restore(int id, String title) async {
    try {
      await context.read<LandmarkRepository>().restoreLandmark(id);
      if (!mounted) return;
      showSuccess(context, '"$title" restored.');
      await _loadDeleted();
    } catch (e) {
      final message = e is ApiException ? e.message : '$e';
      if (mounted) await showError(context, message, title: 'Restore failed');
    }
  }

  @override
  Widget build(BuildContext context) {
    final repo = context.watch<LandmarkRepository>();
    final scale = ScoreScale.from(repo.landmarks.map((l) => l.score));

    return RefreshIndicator(
      onRefresh: () async {
        await repo.refresh();
        await _loadDeleted();
      },
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
        children: [
          if (_deleted.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(4, 0, 4, 8),
              child: Text(
                'Deleted on this device',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            for (final d in _deleted)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: ListTile(
                  leading: const Icon(Icons.delete_outline),
                  title: Text(d.title),
                  subtitle: Text('id ${d.id} · soft-deleted'),
                  trailing: TextButton.icon(
                    onPressed: () => _restore(d.id, d.title),
                    icon: const Icon(Icons.restore, size: 18),
                    label: const Text('Restore'),
                  ),
                ),
              ),
            const Divider(height: 26),
          ],
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              'Active landmarks (${repo.landmarks.length})',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
          for (final l in repo.landmarks)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: LandmarkThumb(url: l.imageUrl, width: 46, height: 46),
                title: Text(
                  l.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(
                  'id ${l.id} · score ${formatScore(l.score)}',
                  style: const TextStyle(fontSize: 12),
                ),
                trailing: IconButton(
                  tooltip: 'Soft delete',
                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                  onPressed: () => _delete(l),
                ),
                onTap: () => showLandmarkSheet(context, l, scale),
              ),
            ),
        ],
      ),
    );
  }
}
