import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../core/dates.dart';
import '../core/theme.dart';
import 'location_service.dart';
import 'storage_service.dart';

class StampData {
  const StampData({
    required this.name,
    required this.time,
    this.lat,
    this.lng,
    this.accuracy,
    this.address,
    this.showBrand = true,
    this.showName = true,
  });

  final String name;
  final DateTime time;
  final double? lat;
  final double? lng;
  final double? accuracy;
  final String? address;
  final bool showBrand;
  final bool showName;
}

const _accent = Color(0xFFF2B35A);

/// Paints the timestamp card. Used both for the live camera overlay and for
/// burning into the final JPEG, so preview == result.
void paintStamp(
  Canvas canvas,
  Size size,
  StampData d, {
  ui.Image? replaceSrc,
  Rect? replaceCrop,
}) {
  final isLandscape = size.width > size.height;
  final u = math.min(size.width, size.height) / 360;
  final hasName = d.showName && d.name.trim().isNotEmpty;
  final soft = const Color(0xFFFFFFFF).withValues(alpha: .78);

  TextPainter tp(
    String text,
    double fs,
    FontWeight w, {
    required double maxW,
    Color color = const Color(0xFFFFFFFF),
    int? lines,
    double ls = 0,
  }) {
    return TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(fontFamily: kFont, fontSize: fs, fontWeight: w, color: color, height: 1.25, letterSpacing: ls),
      ),
      textDirection: TextDirection.ltr,
      maxLines: lines,
      ellipsis: lines == null ? null : '…',
    )..layout(maxWidth: maxW);
  }

  final addrText = d.address ?? (d.lat == null ? 'Lokasi tidak tersedia' : 'Alamat dilengkapi otomatis saat online');
  final addrColor = d.address == null ? soft.withValues(alpha: .6) : soft;
  final coordText = d.lat == null
      ? null
      : '${fmtCoord(d.lat!, d.lng!)}${d.accuracy != null ? '   ±${d.accuracy!.round()} m' : ''}';

  final margin = (isLandscape ? 10 : 12) * u;
  final pad = (isLandscape ? 10 : 12) * u;
  final panelW = isLandscape ? math.min(size.width - margin * 2, 240 * u) : size.width - margin * 2;
  final maxW = panelW - pad * 2 - 4 * u;

  final time = tp(fmtTime(d.time), 30 * u, FontWeight.w800, maxW: maxW, ls: -0.5 * u);
  final dayP = tp(fmtDay(d.time), 9.5 * u, FontWeight.w700, maxW: maxW, color: _accent);
  final dateP = tp(fmtDate(d.time), 9.5 * u, FontWeight.w600, maxW: maxW);
  final nameP = hasName ? tp(d.name.trim(), 11 * u, FontWeight.w700, maxW: maxW, lines: 1) : null;
  final addrP = tp(addrText, 8.6 * u, FontWeight.w500, maxW: maxW, color: addrColor, lines: 2);
  final coordP = coordText == null
      ? null
      : tp(coordText, 8 * u, FontWeight.w600, maxW: math.max(40 * u, maxW - 10 * u), color: soft, lines: 1);

  final gap = 6 * u;
  final headerH = time.height;
  final nameH = nameP == null ? 0.0 : nameP.height + 2 * u;
  final contentH = headerH + gap + nameH + addrP.height + (coordP == null ? 0 : 3 * u + coordP.height);
  final panelH = contentH + pad * 2;
  final panel = RRect.fromRectAndRadius(
    Rect.fromLTWH(margin, size.height - margin - panelH, panelW, panelH),
    Radius.circular(10 * u),
  );

  if (replaceSrc != null && replaceCrop != null) {
    final sampleTop = math.max(0.0, panel.top - 22 * u);
    final sampleH = math.max(4.0, panel.top - 4 * u - sampleTop);
    final sx = replaceCrop.left + (panel.left / size.width) * replaceCrop.width;
    final sy = replaceCrop.top + (sampleTop / size.height) * replaceCrop.height;
    final sw = (panel.width / size.width) * replaceCrop.width;
    final sh = (sampleH / size.height) * replaceCrop.height;
    final cover = panel.outerRect.inflate(1.5 * u);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(cover, Radius.circular(10 * u)));
    canvas.drawImageRect(
      replaceSrc,
      Rect.fromLTWH(sx, sy, sw, sh),
      cover,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 10 * u, sigmaY: 10 * u),
    );
    canvas.restore();
  }

  _paintPanel(canvas, size, panel, u, skipScrim: replaceSrc != null);

  // Accent bar
  canvas.drawRRect(
    RRect.fromRectAndRadius(Rect.fromLTWH(panel.left + pad, panel.top + pad, 3 * u, headerH), Radius.circular(2 * u)),
    Paint()..color = _accent,
  );

  final x = panel.left + pad + 9 * u;
  var y = panel.top + pad;
  time.paint(canvas, Offset(x, y));
  final dx = x + time.width + 10 * u;
  canvas.drawRect(
    Rect.fromLTWH(dx - 5 * u, y + 4 * u, .8 * u, headerH - 8 * u),
    Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: .3),
  );
  final stackH = dayP.height + dateP.height;
  dayP.paint(canvas, Offset(dx + 2 * u, y + (headerH - stackH) / 2));
  dateP.paint(canvas, Offset(dx + 2 * u, y + (headerH - stackH) / 2 + dayP.height));

  // Brand mark, top-right of panel.
  if (d.showBrand) {
    final brand = tp('LAPOR YUK', 6.5 * u, FontWeight.w800, maxW: maxW, color: soft.withValues(alpha: .7), ls: 1.2 * u);
    brand.paint(canvas, Offset(panel.right - pad - brand.width, panel.top + pad));
  }

  y += headerH + gap;
  if (nameP != null) {
    nameP.paint(canvas, Offset(panel.left + pad, y));
    y += nameP.height + 2 * u;
  }
  addrP.paint(canvas, Offset(panel.left + pad, y));
  y += addrP.height;
  if (coordP != null) {
    y += 3 * u;
    _pin(canvas, Offset(panel.left + pad + 3.5 * u, y + coordP.height / 2), 3.6 * u);
    coordP.paint(canvas, Offset(panel.left + pad + 10 * u, y));
  }
}

void _paintPanel(Canvas canvas, Size size, RRect panel, double u, {bool skipScrim = false}) {
  if (!skipScrim) {
    // Soft scrim behind everything so text survives bright photos.
    final scrim = Rect.fromLTWH(0, panel.top - 40 * u, size.width, size.height - panel.top + 40 * u);
    canvas.drawRect(
      scrim,
      Paint()
        ..shader = ui.Gradient.linear(scrim.topCenter, scrim.bottomCenter, [
          const Color(0x00000000),
          const Color(0x73000000),
        ]),
    );
  }
  canvas.drawRRect(panel, Paint()..color = const Color(0xFF0E1117).withValues(alpha: .62));
  canvas.drawRRect(
    panel,
    Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = .8 * u
      ..color = const Color(0xFFFFFFFF).withValues(alpha: .14),
  );
}

void _pin(Canvas c, Offset center, double r) {
  final path = Path()
    ..moveTo(center.dx, center.dy + r * 1.5)
    ..cubicTo(
      center.dx - r * 1.6,
      center.dy - r * .1,
      center.dx - r,
      center.dy - r * 1.4,
      center.dx,
      center.dy - r * 1.4,
    )
    ..cubicTo(
      center.dx + r,
      center.dy - r * 1.4,
      center.dx + r * 1.6,
      center.dy - r * .1,
      center.dx,
      center.dy + r * 1.5,
    )
    ..close();
  c.drawPath(path, Paint()..color = _accent);
  c.drawCircle(Offset(center.dx, center.dy - r * .45), r * .42, Paint()..color = const Color(0xFF0E1117));
}

/// Decodes [rawPath], center-crops it to a 3:4 portrait or 4:3 landscape frame,
/// draws the stamp and encodes to JPEG at [outPath]. Decoding is size-capped so
/// 50 MP sensors don't exhaust memory.
Future<String> renderStamped({
  required String rawPath,
  required String outPath,
  required StampData data,
  int maxSide = 2400,
  bool mirror = false,
  bool? landscape,
  bool replaceExisting = false,
  void Function(bool landscape)? onOriented,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(await File(rawPath).readAsBytes());
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (iw, ih) {
      final k = math.min(1.0, (maxSide * 1.34) / math.max(iw, ih));
      return ui.TargetImageSize(width: (iw * k).round());
    },
  );
  final frame = await codec.getNextFrame();
  final src = frame.image;

  // Portrait -> 3:4; landscape (phone held sideways or 4:3 mode) -> 4:3.
  var cw = src.width.toDouble(), ch = src.height.toDouble();
  final isLandscape = landscape ?? (cw > ch);
  onOriented?.call(isLandscape);
  final target = isLandscape ? 4 / 3 : 3 / 4;
  if (cw / ch > target) {
    cw = ch * target;
  } else {
    ch = cw / target;
  }
  final crop = Rect.fromLTWH((src.width - cw) / 2, (src.height - ch) / 2, cw, ch);
  final scale = math.min(1.0, maxSide / math.max(cw, ch));
  final w = (cw * scale).round();
  final h = (ch * scale).round();

  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  if (mirror) {
    // Front camera: match the selfie-style preview. Only the photo is flipped;
    // the stamp below is drawn normally.
    canvas.save();
    canvas.translate(w.toDouble(), 0);
    canvas.scale(-1, 1);
  }
  canvas.drawImageRect(
    src,
    crop,
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..filterQuality = FilterQuality.high,
  );
  if (mirror) canvas.restore();
  paintStamp(
    canvas,
    Size(w.toDouble(), h.toDouble()),
    data,
    replaceSrc: replaceExisting ? src : null,
    replaceCrop: replaceExisting ? crop : null,
  );
  final out = await rec.endRecording().toImage(w, h);
  src.dispose();

  try {
    final rgba = (await out.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    await Native.saveJpeg(
      rgba: rgba,
      width: w,
      height: h,
      path: outPath,
      quality: 88,
      lat: data.lat,
      lng: data.lng,
      time: data.time,
    );
    return outPath;
  } catch (_) {
    // Fallback if the native encoder is unavailable: lossless PNG.
    final png = (await out.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final pngPath = outPath.replaceAll(RegExp(r'\.jpe?g$'), '.png');
    await File(pngPath).writeAsBytes(png, flush: true);
    return pngPath;
  } finally {
    out.dispose();
  }
}

/// Center-crops a camera shot to a 3:4 portrait frame (stories, photostrip)
/// without a stamp. Front-camera shots are flipped to match the preview.
Future<String> cropPortrait({
  required String rawPath,
  required String outPath,
  int maxSide = 1600,
  bool mirror = false,
}) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(await File(rawPath).readAsBytes());
  final codec = await ui.instantiateImageCodecWithSize(
    buffer,
    getTargetSize: (iw, ih) {
      final k = math.min(1.0, (maxSide * 1.34) / math.max(iw, ih));
      return ui.TargetImageSize(width: (iw * k).round());
    },
  );
  final src = (await codec.getNextFrame()).image;
  var cw = src.width.toDouble(), ch = src.height.toDouble();
  if (cw / ch > 3 / 4) {
    cw = ch * 3 / 4;
  } else {
    ch = cw * 4 / 3;
  }
  final scale = math.min(1.0, maxSide / ch);
  final w = (cw * scale).round();
  final h = (ch * scale).round();

  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  if (mirror) {
    canvas.translate(w.toDouble(), 0);
    canvas.scale(-1, 1);
  }
  canvas.drawImageRect(
    src,
    Rect.fromLTWH((src.width - cw) / 2, (src.height - ch) / 2, cw, ch),
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..filterQuality = FilterQuality.high,
  );
  final out = await rec.endRecording().toImage(w, h);
  src.dispose();
  try {
    final rgba = (await out.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
    await Native.saveJpeg(rgba: rgba, width: w, height: h, path: outPath, quality: 90);
    return outPath;
  } finally {
    out.dispose();
  }
}
