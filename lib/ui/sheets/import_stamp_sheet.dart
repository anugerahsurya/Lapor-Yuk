import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

import '../../core/dates.dart';
import '../../core/theme.dart';
import '../../data/models.dart';
import '../../services/location_service.dart';
import '../../services/storage_service.dart';
import '../../services/watermark.dart';
import '../../state/providers.dart';
import '../widgets/common.dart';

class _ImportItem {
  _ImportItem({
    required this.name,
    required this.rawPath,
    required this.capturedAt,
    required this.timeSource,
    this.lat,
    this.lng,
    this.accuracy,
  });

  final String name;
  final String rawPath;
  DateTime capturedAt;
  String timeSource;
  final double? lat;
  final double? lng;
  final double? accuracy;

  bool get hasGps => lat != null && lng != null;
}

/// Picks photos from the phone gallery, reads camera EXIF metadata (capture
/// time & GPS coordinates), lets the user review/adjust stamp options, and
/// produces stamped [Evidence] items (or raw images if [allowRaw] is true).
Future<List<Evidence>?> importPhotosWithStamp(
  BuildContext context,
  WidgetRef ref, {
  bool allowRaw = false,
  bool saveToLoose = false,
}) async {
  try {
    await Permission.accessMediaLocation.request();
  } catch (_) {}

  final picked = await ImagePicker().pickMultiImage();
  if (picked.isEmpty || !context.mounted) return null;

  final storage = ref.read(repoProvider).storage;
  final items = <_ImportItem>[];
  for (final x in picked) {
    final ext = p.extension(x.path).replaceFirst('.', '').toLowerCase();
    final raw = storage.newStagingPath(ext.isEmpty ? 'jpg' : ext);
    await x.saveTo(raw);
    final exif = await Native.readExif(raw);
    final fileTime = parseFilenameDateTime(x.name);
    final capturedAt = exif.dateTime ?? fileTime ?? DateTime.now();
    final source = exif.dateTime != null
        ? 'EXIF kamera'
        : fileTime != null
        ? 'Nama berkas'
        : 'Waktu impor';
    items.add(
      _ImportItem(
        name: x.name,
        rawPath: raw,
        capturedAt: capturedAt,
        timeSource: source,
        lat: exif.lat,
        lng: exif.lng,
        accuracy: exif.accuracy,
      ),
    );
  }
  if (!context.mounted) {
    await storage.deleteAll(items.map((e) => e.rawPath));
    return null;
  }

  final res = await showModalBottomSheet<List<Evidence>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ImportStampSheet(items: items, allowRaw: allowRaw, saveToLoose: saveToLoose),
  );
  if (res == null) {
    await storage.deleteAll(items.map((e) => e.rawPath));
  }
  return res;
}

class _ImportStampSheet extends ConsumerStatefulWidget {
  const _ImportStampSheet({required this.items, required this.allowRaw, required this.saveToLoose});

  final List<_ImportItem> items;
  final bool allowRaw;
  final bool saveToLoose;

  @override
  ConsumerState<_ImportStampSheet> createState() => _ImportStampSheetState();
}

class _ImportStampSheetState extends ConsumerState<_ImportStampSheet> {
  bool _useCurrentGpsFallback = false;
  bool _busy = false;
  int _done = 0;

  bool get _anyMissingGps => widget.items.any((e) => !e.hasGps);

  Future<void> _editTime(_ImportItem item) async {
    if (_busy) return;
    final pickedDate = await showDatePicker(
      context: context,
      initialDate: item.capturedAt,
      firstDate: DateTime(2015),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (pickedDate == null || !mounted) return;
    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(item.capturedAt),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (pickedTime == null || !mounted) return;
    setState(() {
      item.capturedAt = DateTime(
        pickedDate.year,
        pickedDate.month,
        pickedDate.day,
        pickedTime.hour,
        pickedTime.minute,
        item.capturedAt.second,
      );
      item.timeSource = 'Diubah manual';
    });
  }

  Future<void> _stampAndFinish() async {
    setState(() {
      _busy = true;
      _done = 0;
    });
    final repo = ref.read(repoProvider);
    final storage = repo.storage;
    final s = ref.read(settingsProvider);
    Position? fallbackPos;
    if (_useCurrentGpsFallback && _anyMissingGps) {
      fallbackPos = await LocationService.current();
    }

    final addrCache = <String, String?>{};
    final outList = <Evidence>[];
    try {
      for (final item in widget.items) {
        final lat = item.lat ?? fallbackPos?.latitude;
        final lng = item.lng ?? fallbackPos?.longitude;
        final accuracy = item.accuracy ?? fallbackPos?.accuracy;
        String? address;
        if (lat != null && lng != null) {
          final key = '${lat.toStringAsFixed(4)},${lng.toStringAsFixed(4)}';
          if (addrCache.containsKey(key)) {
            address = addrCache[key];
          } else {
            address = await LocationService.address(lat, lng);
            addrCache[key] = address;
          }
        }
        var isLandscape = false;
        final data = StampData(
          name: s.profile.name,
          time: item.capturedAt,
          lat: lat,
          lng: lng,
          accuracy: accuracy,
          address: address,
          showBrand: s.stampShowBrand,
          showName: s.stampShowName,
        );
        final out = await renderStamped(
          rawPath: item.rawPath,
          outPath: storage.newStagingPath('jpg'),
          data: data,
          onOriented: (l) => isLandscape = l,
        );
        final keepRaw = address == null && lat != null;
        if (!keepRaw) await storage.deleteAll([item.rawPath]);

        final t = item.capturedAt;
        var ev = Evidence(
          kind: EvidenceKind.camera,
          name: 'Foto ${two(t.hour)}.${two(t.minute)}',
          masterPath: out,
          rawPath: keepRaw ? item.rawPath : null,
          lat: lat,
          lng: lng,
          accuracy: accuracy,
          address: address,
          author: s.profile.name,
          stampBrand: s.stampShowBrand,
          stampName: s.stampShowName,
          landscape: isLandscape,
          capturedAt: t,
        );
        if (widget.saveToLoose) {
          ev = await repo.saveLoose(ev);
        }
        outList.add(ev);
        if (mounted) setState(() => _done++);
      }
      if (widget.saveToLoose) {
        ref.invalidate(looseProvider);
      }
      if (mounted) Navigator.pop(context, outList);
    } catch (e) {
      if (widget.saveToLoose && outList.isNotEmpty) {
        ref.invalidate(looseProvider);
      }
      await storage.deleteAll([
        for (final ev in outList) ...[if (ev.id == null) ev.masterPath, if (ev.id == null) ev.rawPath],
      ]);
      if (mounted) {
        setState(() => _busy = false);
        toast(context, 'Gagal memproses foto: $e', icon: Icons.error_outline_rounded);
      }
    }
  }

  void _attachRaw() {
    final out = [
      for (final item in widget.items)
        Evidence(kind: EvidenceKind.image, name: item.name, masterPath: item.rawPath, capturedAt: item.capturedAt),
    ];
    Navigator.pop(context, out);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final s = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .82),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Impor dengan timestamp', style: context.t.headlineSmall),
              const SizedBox(height: 4),
              Text(
                '${widget.items.length} foto dipilih · waktu & GPS diambil otomatis dari catatan kamera HP.',
                style: context.t.bodySmall,
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _OptionChip(
                    icon: s.stampShowBrand ? Icons.verified_rounded : Icons.verified_outlined,
                    label: 'Tulisan Lapor Yuk',
                    active: s.stampShowBrand,
                    onTap: () => notifier.setStamp(showBrand: !s.stampShowBrand),
                  ),
                  _OptionChip(
                    icon: s.stampShowName ? Icons.person_rounded : Icons.person_outline_rounded,
                    label: 'Nama user',
                    active: s.stampShowName,
                    onTap: () => notifier.setStamp(showName: !s.stampShowName),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Flexible(
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: widget.items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 8),
                  itemBuilder: (_, i) {
                    final item = widget.items[i];
                    return Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.surface2,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: c.line),
                      ),
                      child: Row(
                        children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.file(
                              File(item.rawPath),
                              width: 52,
                              height: 52,
                              fit: BoxFit.cover,
                              cacheWidth: 160,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Pressable(
                                  onTap: () => _editTime(item),
                                  child: Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          '${fmtDateShort(item.capturedAt)} · ${fmtTime(item.capturedAt)}',
                                          style: context.t.titleSmall,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(Icons.edit_rounded, size: 13, color: c.primary),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    Tag(item.timeSource, icon: Icons.schedule_rounded, color: c.primary),
                                    if (item.hasGps)
                                      Tag('GPS kamera', icon: Icons.place_rounded, color: c.success)
                                    else
                                      Tag('Tanpa GPS', icon: Icons.location_off_rounded, color: c.muted),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ),
              if (_anyMissingGps) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Pakai lokasi HP saat ini untuk foto tanpa GPS',
                        style: context.t.bodySmall!.copyWith(color: c.ink),
                      ),
                    ),
                    Switch.adaptive(
                      value: _useCurrentGpsFallback,
                      activeTrackColor: c.brand,
                      onChanged: _busy ? null : (v) => setState(() => _useCurrentGpsFallback = v),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              AppButton(
                label: _busy
                    ? 'Memproses $_done/${widget.items.length}…'
                    : (widget.saveToLoose ? 'Pasang timestamp & simpan' : 'Pasang timestamp & lampirkan'),
                icon: Icons.auto_awesome_rounded,
                expand: true,
                busy: _busy,
                onTap: _stampAndFinish,
              ),
              if (widget.allowRaw) ...[
                const SizedBox(height: 8),
                AppButton(
                  label: 'Lampirkan asli tanpa timestamp',
                  style: BtnStyle.ghost,
                  expand: true,
                  onTap: _busy ? null : _attachRaw,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _OptionChip extends StatelessWidget {
  const _OptionChip({required this.icon, required this.label, required this.active, required this.onTap});

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Pressable(
      onTap: onTap,
      scale: .94,
      child: AnimatedContainer(
        duration: Motion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: active ? c.primarySoft : c.surface2,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? c.primary : c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: active ? c.primary : c.muted),
            const SizedBox(width: 6),
            Text(label, style: context.t.labelMedium!.copyWith(color: active ? c.primary : c.muted)),
          ],
        ),
      ),
    );
  }
}
