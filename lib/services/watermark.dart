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
void paintStamp(Canvas canvas, Size size, StampData d) {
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

  if (isLandscape) {
    final lu = u * 0.85;
    final margin = 10 * lu;
    final pad = 10 * lu;
    final innerW = size.width - margin * 2 - pad * 2;
    final time = tp(fmtTime(d.time), 26 * lu, FontWeight.w800, maxW: innerW, ls: -0.4 * lu);
    final dayP = tp(fmtDay(d.time), 8.5 * lu, FontWeight.w700, maxW: innerW, color: _accent);
    final dateP = tp(fmtDate(d.time), 8.5 * lu, FontWeight.w600, maxW: innerW);
    final dateColW = math.max(dayP.width, dateP.width);
    final leftW = 3 * lu + 7 * lu + time.width + 8 * lu + 0.8 * lu + 7 * lu + dateColW;
    final sepGap = 11 * lu;
    final rightMaxW = innerW - leftW - sepGap * 2 - 0.8 * lu;

    if (rightMaxW >= 110 * lu) {
      final leftH = math.max(time.height, dayP.height + dateP.height);
      final brand = d.showBrand
          ? tp('LAPOR YUK', 6 * lu, FontWeight.w800, maxW: rightMaxW, color: soft.withValues(alpha: .7), ls: 1.1 * lu)
          : null;
      final nameMaxW = brand == null ? rightMaxW : math.max(40 * lu, rightMaxW - brand.width - 8 * lu);
      final nameP = hasName ? tp(d.name.trim(), 10.5 * lu, FontWeight.w700, maxW: nameMaxW, lines: 1) : null;
      final addrP = tp(addrText, 8.2 * lu, FontWeight.w500, maxW: rightMaxW, color: addrColor, lines: 2);
      final coordP = coordText == null
          ? null
          : tp(coordText, 7.8 * lu, FontWeight.w600, maxW: math.max(40 * lu, rightMaxW - 10 * lu), color: soft, lines: 1);

      final rightTopOffset = !hasName && brand != null ? brand.height + 2 * lu : 0.0;
      final firstRowH = nameP != null
          ? math.max(nameP.height, brand?.height ?? 0) + 2 * lu
          : rightTopOffset;
      final rightH = firstRowH + addrP.height + (coordP == null ? 0 : 3 * lu + coordP.height);
      final contentH = math.max(leftH, rightH);
      final panelH = contentH + pad * 2;
      final panel = RRect.fromRectAndRadius(
        Rect.fromLTWH(margin, size.height - margin - panelH, size.width - margin * 2, panelH),
        Radius.circular(10 * lu),
      );

      _paintPanel(canvas, size, panel, lu);

      // Left column: accent bar + time + vertical divider + day/date.
      final leftTop = panel.top + pad + (contentH - leftH) / 2;
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(panel.left + pad, leftTop, 3 * lu, leftH), Radius.circular(2 * lu)),
        Paint()..color = _accent,
      );
      final tx = panel.left + pad + 10 * lu;
      time.paint(canvas, Offset(tx, leftTop + (leftH - time.height) / 2));
      final dx = tx + time.width + 8 * lu;
      canvas.drawRect(
        Rect.fromLTWH(dx, leftTop + 4 * lu, .8 * lu, math.max(0, leftH - 8 * lu)),
        Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: .3),
      );
      final stackH = dayP.height + dateP.height;
      final dateTop = leftTop + (leftH - stackH) / 2;
      dayP.paint(canvas, Offset(dx + 7 * lu, dateTop));
      dateP.paint(canvas, Offset(dx + 7 * lu, dateTop + dayP.height));

      // Column divider.
      final colSepX = panel.left + pad + leftW + sepGap;
      canvas.drawRect(
        Rect.fromLTWH(colSepX, panel.top + pad + 2 * lu, .8 * lu, math.max(0, contentH - 4 * lu)),
        Paint()..color = const Color(0xFFFFFFFF).withValues(alpha: .16),
      );

      // Right column: optional brand, optional name, address, coords.
      final rx = colSepX + .8 * lu + sepGap;
      var ry = panel.top + pad + (contentH - rightH) / 2;
      if (brand != null) {
        brand.paint(canvas, Offset(panel.right - pad - brand.width, panel.top + pad));
      }
      if (nameP != null) {
        nameP.paint(canvas, Offset(rx, ry));
        ry += firstRowH;
      } else if (brand != null) {
        ry = panel.top + pad + rightTopOffset;
      }
      addrP.paint(canvas, Offset(rx, ry));
      ry += addrP.height;
      if (coordP != null) {
        ry += 3 * lu;
        _pin(canvas, Offset(rx + 3.5 * lu, ry + coordP.height / 2), 3.4 * lu);
        coordP.paint(canvas, Offset(rx + 10 * lu, ry));
      }
      return;
    }
  }

  final margin = 12 * u;
  final pad = 12 * u;
  final maxW = size.width - margin * 2 - pad * 2 - 4 * u;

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
    Rect.fromLTWH(margin, size.height - margin - panelH, size.width - margin * 2, panelH),
    Radius.circular(10 * u),
  );

  _paintPanel(canvas, size, panel, u);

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

void _paintPanel(Canvas canvas, Size size, RRect panel, double u) {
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
  paintStamp(canvas, Size(w.toDouble(), h.toDouble()), data);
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
