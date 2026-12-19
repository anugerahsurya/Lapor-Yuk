import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';

import '../../core/theme.dart';
import '../../data/models.dart';
import '../../state/providers.dart';
import '../../services/location_service.dart';
import '../../services/watermark.dart';
import '../widgets/common.dart';

/// Full-screen 3:4 camera with a live preview of the timestamp stamp.
///
/// Report mode pops with a staged [Evidence] (already stamped) or null.
/// [quick] mode saves each shot straight to "Foto tersimpan" and the month
/// folder, and stays open for the next shot.
class CameraScreen extends ConsumerStatefulWidget {
  const CameraScreen({super.key, this.quick = false});

  final bool quick;

  @override
  ConsumerState<CameraScreen> createState() => _CameraScreenState();
}

class _CameraScreenState extends ConsumerState<CameraScreen> with WidgetsBindingObserver {
  CameraController? _cam;
  List<CameraDescription> _cams = const [];
  int _camIndex = 0;
  FlashMode _flash = FlashMode.off;
  String? _error;
  bool _busy = false;
  bool _flashFx = false;
  bool _landscapeFrame = false;
  int _saved = 0;
  String? _lastShot;

  static const _timerOptions = [0, 3, 5, 10];
  int _timerSeconds = 0;
  int? _countdown;
  Timer? _countdownTimer;
  TimeOfDay? _customTime;

  Position? _pos;
  String? _address;
  bool _locDenied = false;
  StreamSubscription<Position>? _posSub;
  Timer? _clock;
  DateTime _now = DateTime.now();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.portraitUp,
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    _clock = Timer.periodic(const Duration(seconds: 1), (_) => setState(() => _now = DateTime.now()));
    _initCamera();
    _initLocation();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _clock?.cancel();
    _countdownTimer?.cancel();
    _posSub?.cancel();
    _cam?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      cam.dispose();
      _cam = null;
    } else if (state == AppLifecycleState.resumed) {
      _start(_cams[_camIndex]);
    }
  }

  Future<void> _initCamera() async {
    try {
      _cams = await availableCameras();
      if (_cams.isEmpty) throw CameraException('none', 'Kamera tidak ditemukan');
      _camIndex = _cams.indexWhere((c) => c.lensDirection == CameraLensDirection.back).clamp(0, _cams.length - 1);
      await _start(_cams[_camIndex]);
    } on CameraException catch (e) {
      setState(
        () => _error = e.code == 'CameraAccessDenied'
            ? 'Izin kamera ditolak. Aktifkan di Pengaturan > Aplikasi > Lapor Yuk.'
            : (e.description ?? e.code),
      );
    }
  }

  Future<void> _start(CameraDescription d) async {
    final old = _cam;
    final cam = CameraController(d, ResolutionPreset.max, enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
    _cam = cam;
    await old?.dispose();
    try {
      await cam.initialize();
      await cam.setFlashMode(_flash);
      if (mounted) setState(() {});
    } on CameraException catch (e) {
      if (mounted) setState(() => _error = e.description ?? e.code);
    }
  }

  Future<void> _initLocation() async {
    if (!await LocationService.ensurePermission()) {
      if (mounted) setState(() => _locDenied = true);
      return;
    }
    final last = await Geolocator.getLastKnownPosition();
    if (last != null && mounted) setState(() => _pos = last);
    _posSub = LocationService.stream().listen((p) async {
      final first = _pos == null || _address == null;
      if (mounted) setState(() => _pos = p);
      if (first) {
        ref.read(settingsProvider.notifier).setLocation(p.latitude, p.longitude);
        final a = await LocationService.address(p.latitude, p.longitude);
        if (a != null && mounted) setState(() => _address = a);
      }
    });
  }

  DateTime _effectiveTime(DateTime live) {
    final ct = _customTime;
    if (ct == null) return live;
    return DateTime(live.year, live.month, live.day, ct.hour, ct.minute, live.second);
  }

  Future<void> _pickTime() async {
    if (_busy || _countdown != null) return;
    final picked = await showTimePicker(
      context: context,
      initialTime: _customTime ?? TimeOfDay.fromDateTime(_now),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked != null && mounted) {
      setState(() => _customTime = picked);
    }
  }

  StampData _stamp(DateTime t, AppSettings s) => StampData(
    name: s.profile.name,
    time: t,
    lat: _pos?.latitude,
    lng: _pos?.longitude,
    accuracy: _pos?.accuracy,
    address: _address,
    showBrand: s.stampShowBrand,
    showName: s.stampShowName,
  );

  Future<void> _shoot(bool isLandscape) async {
    final cam = _cam;
    if (cam == null || !cam.value.isInitialized || _busy) return;
    HapticFeedback.mediumImpact();
    setState(() {
      _busy = true;
      _flashFx = true;
    });
    Future.delayed(const Duration(milliseconds: 120), () => mounted ? setState(() => _flashFx = false) : null);
    try {
      final shot = await cam.takePicture();
      final storage = ref.read(repoProvider).storage;
      var t = _effectiveTime(DateTime.now());
      final raw = storage.newStagingPath('jpg');
      await File(shot.path).copy(raw);
      try {
        await File(shot.path).delete();
      } catch (_) {}
      final settings = ref.read(settingsProvider);
      var data = _stamp(t, settings);
      final mirror = cam.description.lensDirection == CameraLensDirection.front;
      var out = await renderStamped(
        rawPath: raw,
        outPath: storage.newStagingPath('jpg'),
        data: data,
        mirror: mirror,
        landscape: isLandscape,
      );
      final keepRaw = data.address == null && data.lat != null;
      if (!mounted) {
        if (!keepRaw) await File(raw).delete();
        return;
      }
      final ok = await Navigator.of(context).push<bool>(
        softRoute(
          _Review(
            path: out,
            time: t,
            quick: widget.quick,
            onRetakeTime: (newTime) async {
              final nextData = _stamp(newTime, settings);
              final nextOut = await renderStamped(
                rawPath: raw,
                outPath: storage.newStagingPath('jpg'),
                data: nextData,
                mirror: mirror,
                landscape: isLandscape,
              );
              await storage.deleteAll([out]);
              out = nextOut;
              t = newTime;
              data = nextData;
              return nextOut;
            },
          ),
        ),
      );
      if (ok == true) {
        if (!keepRaw) await File(raw).delete();
        final ev = Evidence(
          kind: EvidenceKind.camera,
          name: 'Foto ${t.hour.toString().padLeft(2, '0')}.${t.minute.toString().padLeft(2, '0')}',
          masterPath: out,
          rawPath: keepRaw ? raw : null,
          lat: data.lat,
          lng: data.lng,
          accuracy: data.accuracy,
          address: data.address,
          author: data.name,
          mirrored: mirror,
          stampBrand: data.showBrand,
          stampName: data.showName,
          landscape: isLandscape,
          capturedAt: t,
        );
        if (widget.quick) {
          final saved = await ref.read(repoProvider).saveLoose(ev);
          ref.invalidate(looseProvider);
          if (!mounted) return;
          setState(() {
            _saved++;
            _lastShot = saved.masterPath;
          });
          toast(context, 'Tersimpan di Foto tersimpan & folder Lapor Yuk');
        } else {
          if (mounted) Navigator.pop(context, ev);
        }
      } else {
        await storage.deleteAll([out, raw]);
      }
    } catch (e) {
      if (mounted) toast(context, 'Gagal mengambil foto: $e', icon: Icons.error_outline_rounded);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _cycleTimer() {
    if (_busy || _countdown != null) return;
    HapticFeedback.selectionClick();
    final idx = _timerOptions.indexOf(_timerSeconds);
    setState(() => _timerSeconds = _timerOptions[(idx + 1) % _timerOptions.length]);
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    if (mounted) setState(() => _countdown = null);
  }

  void _onShutter(bool isLandscape) {
    if (_busy) return;
    if (_countdown != null) {
      HapticFeedback.lightImpact();
      _cancelCountdown();
      return;
    }
    if (_timerSeconds == 0) {
      _shoot(isLandscape);
      return;
    }
    HapticFeedback.selectionClick();
    setState(() => _countdown = _timerSeconds);
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      final next = (_countdown ?? 1) - 1;
      if (next <= 0) {
        t.cancel();
        _countdownTimer = null;
        setState(() => _countdown = null);
        _shoot(isLandscape);
      } else {
        HapticFeedback.selectionClick();
        setState(() => _countdown = next);
      }
    });
  }

  void _toggleFlash() {
    final next = switch (_flash) {
      FlashMode.off => FlashMode.auto,
      FlashMode.auto => FlashMode.always,
      _ => FlashMode.off,
    };
    setState(() => _flash = next);
    _cam?.setFlashMode(next);
  }

  void _switch() {
    if (_cams.length < 2) return;
    _camIndex = (_camIndex + 1) % _cams.length;
    _start(_cams[_camIndex]);
  }

  Widget _flashButton() => _Round(
    icon: switch (_flash) {
      FlashMode.auto => Icons.flash_auto_rounded,
      FlashMode.always => Icons.flash_on_rounded,
      _ => Icons.flash_off_rounded,
    },
    onTap: _toggleFlash,
  );

  Widget _switchButton() => _Round(icon: Icons.cameraswitch_rounded, onTap: _cams.length > 1 ? _switch : null);

  Widget _lastShotThumb() => SizedBox(
    width: 48,
    height: 48,
    child: AnimatedSwitcher(
      duration: Motion.base,
      transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
      child: _lastShot == null
          ? const SizedBox.shrink()
          : Pressable(
              key: ValueKey(_lastShot),
              onTap: () => Navigator.pop(context),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white, width: 2),
                  image: DecorationImage(
                    image: ResizeImage(FileImage(File(_lastShot!)), width: 150),
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
    ),
  );

  Widget _shutterButton(bool isLandscape) {
    final counting = _countdown != null;
    return Pressable(
      onTap: _busy ? null : () => _onShutter(isLandscape),
      scale: .88,
      haptic: false,
      child: AnimatedContainer(
        duration: Motion.base,
        width: 78,
        height: 78,
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: counting ? const Color(0xFFF2B35A) : Colors.white, width: 4),
        ),
        child: AnimatedContainer(
          duration: Motion.base,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _busy
                ? const Color(0xFF2F5FEA)
                : counting
                ? const Color(0xFFF2B35A)
                : Colors.white,
          ),
          child: _busy
              ? const Padding(
                  padding: EdgeInsets.all(22),
                  child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
                )
              : counting
              ? const Icon(Icons.close_rounded, color: Colors.black, size: 30)
              : null,
        ),
      ),
    );
  }

  Widget _stampChips(AppSettings s, {required bool uiLandscape}) {
    final notifier = ref.read(settingsProvider.notifier);
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        _StampChip(
          icon: s.stampShowBrand ? Icons.verified_rounded : Icons.verified_outlined,
          label: 'Lapor Yuk',
          active: s.stampShowBrand,
          onTap: () => notifier.setStamp(showBrand: !s.stampShowBrand),
        ),
        _StampChip(
          icon: s.stampShowName ? Icons.person_rounded : Icons.person_outline_rounded,
          label: 'Nama',
          active: s.stampShowName,
          onTap: () => notifier.setStamp(showName: !s.stampShowName),
        ),
        _StampChip(
          icon: _timerSeconds > 0 ? Icons.timer_rounded : Icons.timer_outlined,
          label: _timerSeconds > 0 ? '${_timerSeconds}s' : 'Timer',
          active: _timerSeconds > 0,
          onTap: _countdown != null ? _cancelCountdown : _cycleTimer,
        ),
        _StampChip(
          icon: Icons.schedule_rounded,
          label: _customTime == null
              ? 'Jam'
              : '${_customTime!.hour.toString().padLeft(2, '0')}.${_customTime!.minute.toString().padLeft(2, '0')}',
          active: _customTime != null,
          onTap: _pickTime,
        ),
        if (_customTime != null)
          _StampChip(
            icon: Icons.refresh_rounded,
            label: 'Auto',
            active: false,
            onTap: () => setState(() => _customTime = null),
          ),
        if (!uiLandscape)
          _StampChip(
            icon: _landscapeFrame ? Icons.crop_landscape_rounded : Icons.crop_portrait_rounded,
            label: _landscapeFrame ? '4:3' : '3:4',
            active: _landscapeFrame,
            onTap: () => setState(() => _landscapeFrame = !_landscapeFrame),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final cam = _cam;
    final s = ref.watch(settingsProvider);
    final uiLandscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final isLandscape = uiLandscape || _landscapeFrame;

    Widget preview;
    if (_error != null) {
      preview = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            _error!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white, fontFamily: kFont),
          ),
        ),
      );
    } else if (cam != null && cam.value.isInitialized) {
      preview = ValueListenableBuilder<CameraValue>(
        valueListenable: cam,
        builder: (_, val, _) {
          final camLandscape = val.deviceOrientation == DeviceOrientation.landscapeLeft ||
              val.deviceOrientation == DeviceOrientation.landscapeRight;
          final previewAspect = camLandscape ? val.aspectRatio : (1 / val.aspectRatio);
          return Stack(
            fit: StackFit.expand,
            children: [
              // Sensor frame scaled to cover the 3:4 or 4:3 window (the saved
              // photo is cropped the same way).
              FittedBox(
                fit: BoxFit.cover,
                clipBehavior: Clip.hardEdge,
                child: SizedBox(width: 300 * previewAspect, height: 300, child: CameraPreview(cam)),
              ),
              // Live stamp – same painter as the saved photo.
              CustomPaint(painter: _StampPainter(_stamp(_effectiveTime(_now), s))),
              if (_countdown != null)
                IgnorePointer(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 112,
                          height: 112,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .55),
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0xFFF2B35A), width: 2.5),
                          ),
                          child: Text(
                            '$_countdown',
                            style: const TextStyle(
                              fontFamily: kFont,
                              fontSize: 56,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              height: 1,
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: .55),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: const Text(
                            'Ketuk tombol foto untuk batal',
                            style: TextStyle(
                              fontFamily: kFont,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _flashFx ? 1 : 0,
                  duration: const Duration(milliseconds: 100),
                  child: const ColoredBox(color: Colors.white),
                ),
              ),
            ],
          );
        },
      );
    } else {
      preview = const Center(child: CircularProgressIndicator(color: Colors.white));
    }

    final frameRatio = isLandscape ? 4 / 3 : 3 / 4;
    final modeText = widget.quick
        ? (_saved == 0 ? 'KAMERA CEPAT' : 'KAMERA CEPAT · $_saved FOTO')
        : 'FOTO BUKTI DUKUNG';
    final ratioLabel = isLandscape ? '4:3 LANDSCAPE' : '3:4';

    final viewfinder = ClipRRect(
      borderRadius: BorderRadius.circular(18),
      child: AspectRatio(
        aspectRatio: frameRatio,
        child: ColoredBox(color: const Color(0xFF0B0B0B), child: preview),
      ),
    );

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: uiLandscape
            ? Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 56,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          _Round(icon: Icons.close_rounded, onTap: () => Navigator.pop(context)),
                          _flashButton(),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Center(
                        child: Stack(
                          alignment: Alignment.topCenter,
                          children: [
                            viewfinder,
                            Positioned(
                              top: 10,
                              child: _LocPill(pos: _pos, address: _address, denied: _locDenied),
                            ),
                          ],
                        ),
                      ),
                    ),
                    SizedBox(
                      width: 154,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [_lastShotThumb(), _switchButton()],
                          ),
                          _shutterButton(isLandscape),
                          Column(
                            children: [
                              _stampChips(s, uiLandscape: true),
                              const SizedBox(height: 8),
                              Text(
                                ratioLabel,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontFamily: kFont,
                                  fontSize: 10,
                                  letterSpacing: 1.1,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white.withValues(alpha: .6),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              )
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
                    child: Row(
                      children: [
                        _Round(icon: Icons.close_rounded, onTap: () => Navigator.pop(context)),
                        const Spacer(),
                        _LocPill(pos: _pos, address: _address, denied: _locDenied),
                        const Spacer(),
                        _flashButton(),
                      ],
                    ),
                  ),
                  Expanded(child: Center(child: viewfinder)),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '$modeText · $ratioLabel',
                          style: TextStyle(
                            fontFamily: kFont,
                            fontSize: 11,
                            letterSpacing: 1.2,
                            fontWeight: FontWeight.w700,
                            color: Colors.white.withValues(alpha: .6),
                          ),
                        ),
                        const SizedBox(height: 10),
                        _stampChips(s, uiLandscape: false),
                        const SizedBox(height: 14),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                          children: [_lastShotThumb(), _shutterButton(isLandscape), _switchButton()],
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

class _StampPainter extends CustomPainter {
  _StampPainter(this.data);
  final StampData data;

  @override
  void paint(Canvas canvas, Size size) => paintStamp(canvas, size, data);

  @override
  bool shouldRepaint(_StampPainter old) =>
      old.data.time.second != data.time.second ||
      old.data.lat != data.lat ||
      old.data.lng != data.lng ||
      old.data.accuracy != data.accuracy ||
      old.data.address != data.address ||
      old.data.name != data.name ||
      old.data.showBrand != data.showBrand ||
      old.data.showName != data.showName;
}

class _StampChip extends StatelessWidget {
  const _StampChip({required this.icon, required this.label, required this.active, required this.onTap});

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFFF2B35A);
    return Pressable(
      onTap: onTap,
      scale: .92,
      child: AnimatedContainer(
        duration: Motion.fast,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active ? Colors.white.withValues(alpha: .16) : Colors.white.withValues(alpha: .06),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: active ? accent.withValues(alpha: .85) : Colors.white.withValues(alpha: .16)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: active ? accent : Colors.white54),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontFamily: kFont,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: active ? Colors.white : Colors.white54,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Round extends StatelessWidget {
  const _Round({required this.icon, this.onTap});
  final IconData icon;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Pressable(
    onTap: onTap,
    scale: .85,
    child: Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: .4), shape: BoxShape.circle),
      child: Icon(icon, color: Colors.white),
    ),
  );
}

class _LocPill extends StatelessWidget {
  const _LocPill({required this.pos, required this.address, required this.denied});
  final Position? pos;
  final String? address;
  final bool denied;

  @override
  Widget build(BuildContext context) {
    final (icon, label, color) = denied
        ? (Icons.location_disabled_rounded, 'Lokasi nonaktif', const Color(0xFFF07167))
        : pos == null
        ? (Icons.gps_not_fixed_rounded, 'Mencari GPS…', Colors.white)
        : address == null
        ? (Icons.gps_fixed_rounded, 'GPS ±${pos!.accuracy.round()} m · offline', const Color(0xFFF2B35A))
        : (Icons.gps_fixed_rounded, 'GPS ±${pos!.accuracy.round()} m', const Color(0xFF4CC08D));
    return AnimatedContainer(
      duration: Motion.base,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(color: Colors.black.withValues(alpha: .45), borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(fontFamily: kFont, color: Colors.white, fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _Review extends StatefulWidget {
  const _Review({required this.path, required this.time, required this.onRetakeTime, this.quick = false});
  final String path;
  final DateTime time;
  final Future<String> Function(DateTime) onRetakeTime;
  final bool quick;

  @override
  State<_Review> createState() => _ReviewState();
}

class _ReviewState extends State<_Review> {
  late String _path = widget.path;
  late DateTime _time = widget.time;
  bool _updating = false;

  Future<void> _editTime() async {
    if (_updating) return;
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_time),
      builder: (ctx, child) => MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: true),
        child: child!,
      ),
    );
    if (picked == null || !mounted) return;
    final nextTime = DateTime(_time.year, _time.month, _time.day, picked.hour, picked.minute, _time.second);
    setState(() => _updating = true);
    try {
      final nextPath = await widget.onRetakeTime(nextTime);
      if (!mounted) return;
      setState(() {
        _path = nextPath;
        _time = nextTime;
      });
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final uiLandscape = MediaQuery.orientationOf(context) == Orientation.landscape;
    final btnHeight = uiLandscape ? 44.0 : 52.0;
    final timeLabel = '${_time.hour.toString().padLeft(2, '0')}.${_time.minute.toString().padLeft(2, '0')}';
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(
                    child: Center(child: Image.file(File(_path), key: ValueKey(_path))),
                  ),
                  Positioned(
                    top: 12,
                    right: 16,
                    child: Pressable(
                      onTap: _updating ? null : _editTime,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .6),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: Colors.white24),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_updating)
                              const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                              )
                            else
                              const Icon(Icons.schedule_rounded, size: 15, color: Color(0xFFF2B35A)),
                            const SizedBox(width: 6),
                            Text(
                              'Jam $timeLabel',
                              style: const TextStyle(
                                fontFamily: kFont,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                            const SizedBox(width: 4),
                            const Icon(Icons.edit_rounded, size: 13, color: Colors.white70),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(20, uiLandscape ? 8 : 12, 20, uiLandscape ? 10 : 16),
              child: Row(
                children: [
                  Expanded(
                    child: Pressable(
                      onTap: _updating ? null : () => Navigator.pop(context, false),
                      child: Container(
                        height: btnHeight,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.white24),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: const Text(
                          'Ulangi',
                          style: TextStyle(fontFamily: kFont, color: Colors.white, fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Pressable(
                      onTap: _updating ? null : () => Navigator.pop(context, true),
                      child: Container(
                        height: btnHeight,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: const Color(0xFF2F5FEA),
                          borderRadius: BorderRadius.circular(16),
                        ),
                        child: Text(
                          widget.quick ? 'Simpan foto' : 'Gunakan foto',
                          style: const TextStyle(fontFamily: kFont, color: Colors.white, fontWeight: FontWeight.w800),
                        ),
                      ),
                    ),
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
