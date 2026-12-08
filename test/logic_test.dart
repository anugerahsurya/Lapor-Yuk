import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lapor_sur/core/dates.dart';
import 'package:lapor_sur/core/quotes.dart';
import 'package:lapor_sur/core/sky.dart';
import 'package:lapor_sur/data/models.dart';
import 'package:lapor_sur/services/location_service.dart';
import 'package:lapor_sur/services/rekap_pdf.dart';
import 'package:lapor_sur/services/storage_service.dart';
import 'package:lapor_sur/services/watermark.dart';
import 'package:lapor_sur/ui/sheets/todo_sheet.dart' show nextWorkday;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('reportWindow', () {
    test('one month back to today', () {
      final w = reportWindow(DateTime(2026, 10, 9, 15));
      expect(w.min, DateTime(2026, 9, 9));
      expect(w.max, DateTime(2026, 10, 9));
    });

    test('clamps day overflow (31 Mar -> 28 Feb)', () {
      expect(reportWindow(DateTime(2026, 3, 31)).min, DateTime(2026, 2, 28));
    });

    test('crosses the year', () {
      expect(reportWindow(DateTime(2027, 1, 15)).min, DateTime(2026, 12, 15));
    });

    test('rejects future and too-old dates', () {
      final now = DateTime(2026, 10, 9);
      expect(inWindow(DateTime(2026, 10, 10), now), isFalse);
      expect(inWindow(DateTime(2026, 9, 8), now), isFalse);
      expect(inWindow(DateTime(2026, 9, 9), now), isTrue);
      expect(inWindow(DateTime(2026, 10, 9), now), isTrue);
    });
  });

  group('cross-month activity', () {
    final a = Activity(
      id: 1,
      title: 'Pengawasan Ujian',
      achievement: defaultAchievement('Pengawasan Ujian'),
      start: DateTime(2026, 9, 28),
      end: DateTime(2026, 10, 3),
      createdAt: DateTime(2026, 10, 3),
      updatedAt: DateTime(2026, 10, 3),
    );

    test('appears in both months, flagged as continuation in the second', () {
      expect(a.months, [DateTime(2026, 9), DateTime(2026, 10)]);
      expect(a.touchesMonth(DateTime(2026, 9)), isTrue);
      expect(a.touchesMonth(DateTime(2026, 10)), isTrue);
      expect(a.touchesMonth(DateTime(2026, 11)), isFalse);
      expect(a.isContinuationIn(DateTime(2026, 9)), isFalse);
      expect(a.isContinuationIn(DateTime(2026, 10)), isTrue);
    });

    test('achievement formula', () {
      expect(a.achievement, 'Persentase Terselesaikannya Pengawasan Ujian Sebesar 100%');
    });
  });

  test('sun times for Padang look plausible', () {
    final s = sunTimes(DateTime(2026, 10, 9), -0.9471, 100.4172);
    final len = s.sunset.difference(s.sunrise);
    // Near the equator the day is ~12h.
    expect(len.inMinutes, inInclusiveRange(11 * 60 + 50, 12 * 60 + 15));
  });

  test('four sky phases follow clock and real sun', () {
    final day = DateTime(2026, 10, 9);
    final sun = SunTimes(DateTime(2026, 10, 9, 6, 15), DateTime(2026, 10, 9, 18, 20));
    SkyPhase at(int h, int m) => phaseAt(DateTime(day.year, day.month, day.day, h, m), sun);
    expect(at(5, 30), SkyPhase.malam);
    expect(at(5, 50), SkyPhase.pagi); // 25 min before sunrise
    expect(at(10, 59), SkyPhase.pagi);
    expect(at(11, 0), SkyPhase.siang);
    expect(at(14, 59), SkyPhase.siang);
    expect(at(15, 0), SkyPhase.sore);
    expect(at(18, 40), SkyPhase.sore); // 20 min after sunset
    expect(at(18, 50), SkyPhase.malam);
  });

  test('next workday skips Saturday and Sunday', () {
    expect(nextWorkday(DateTime(2026, 10, 9)), DateTime(2026, 10, 12)); // Fri -> Mon
    expect(nextWorkday(DateTime(2026, 10, 10)), DateTime(2026, 10, 12)); // Sat -> Mon
    expect(nextWorkday(DateTime(2026, 10, 12)), DateTime(2026, 10, 13)); // Mon -> Tue
  });

  test('quote of the day is stable within a day and cycles through all', () {
    expect(quoteOfDay(DateTime(2026, 10, 9, 7)), quoteOfDay(DateTime(2026, 10, 9, 22)));
    final seen = {for (var d = 0; d < quotes.length; d++) quoteOfDay(DateTime(2026, 1, 1).add(Duration(days: d))).text};
    expect(seen.length, quotes.length);
  });

  test('rekap PDF builds', () async {
    // 1x1 transparent PNG as signature.
    final png = Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 1, 0, 0, 0, 1,
      8, 6, 0, 0, 0, 0x1F, 0x15, 0xC4, 0x89, 0, 0, 0, 0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0, 1, 0, 0,
      5, 0, 1, 0x0D, 0x0A, 0x2D, 0xB4, 0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
    ]);
    final acts = [
      for (var i = 1; i <= 12; i++)
        Activity(
          id: i,
          title: 'Kegiatan nomor $i',
          achievement: defaultAchievement('Kegiatan nomor $i'),
          start: DateTime(2026, 9, i * 2),
          end: DateTime(2026, 9, i * 2 + (i.isEven ? 1 : 0)),
          createdAt: DateTime(2026, 9, 1),
          updatedAt: DateTime(2026, 9, 1),
        ),
    ];
    final bytes = await buildRekapPdf(
      month: DateTime(2026, 9),
      activities: acts,
      profile: const Profile(name: 'Pegawai Contoh', nip: '199001012020121001', position: 'Pelaksana', unit: 'BPS Provinsi Contoh', city: 'Padang'),
      signaturePng: png,
      printedAt: DateTime(2026, 10, 9),
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
    final out = Directory.systemTemp.createTempSync('rekap');
    File('${out.path}/Rekap_CKP_2026-09.pdf').writeAsBytesSync(bytes);
    // ignore: avoid_print
    print('PDF: ${out.path}/Rekap_CKP_2026-09.pdf');
  });

  group('stamp & evidence options', () {
    test('Evidence serializes and restores stamp options with safe legacy defaults', () {
      final ev = Evidence(
        id: 7,
        kind: EvidenceKind.camera,
        name: 'Foto 10.00',
        masterPath: '/tmp/a.jpg',
        author: 'Budi',
        stampBrand: false,
        stampName: false,
        landscape: true,
        capturedAt: DateTime(2026, 12, 8, 10, 0),
      );
      final row = ev.toRow();
      expect(row['stamp_brand'], 0);
      expect(row['stamp_name'], 0);
      expect(row['landscape'], 1);

      final restored = Evidence.fromRow(row);
      expect(restored.stampBrand, isFalse);
      expect(restored.stampName, isFalse);
      expect(restored.landscape, isTrue);

      final legacy = Evidence.fromRow({
        'id': 1,
        'activity_id': null,
        'kind': 'camera',
        'name': 'Foto',
        'master_path': '/tmp/old.jpg',
        'captured_at': '2026-10-09T08:00:00.000',
      });
      expect(legacy.stampBrand, isTrue);
      expect(legacy.stampName, isTrue);
      expect(legacy.landscape, isFalse);
    });

    test('paintStamp renders cleanly in portrait and landscape with optional brand and name', () async {
      final sizes = [const Size(360, 480), const Size(480, 360), const Size(640, 360)];
      final configs = [
        (brand: true, name: true, user: 'Anugerah Surya'),
        (brand: false, name: true, user: 'Anugerah Surya'),
        (brand: true, name: false, user: 'Anugerah Surya'),
        (brand: false, name: false, user: 'Anugerah Surya'),
        (brand: true, name: true, user: ''),
      ];
      for (final sz in sizes) {
        for (final cfg in configs) {
          final rec = ui.PictureRecorder();
          final canvas = Canvas(rec);
          paintStamp(
            canvas,
            sz,
            StampData(
              name: cfg.user,
              time: DateTime(2026, 12, 8, 10, 38),
              lat: -0.9471,
              lng: 100.4172,
              accuracy: 8,
              address: 'Jl. Khatib Sulaiman No. 1, Padang',
              showBrand: cfg.brand,
              showName: cfg.name,
            ),
          );
          final img = await rec.endRecording().toImage(sz.width.round(), sz.height.round());
          expect(img.width, sz.width.round());
          expect(img.height, sz.height.round());
          img.dispose();
        }
      }
    });

    test('parses EXIF and camera filename timestamps cleanly', () {
      expect(parseExifDateTime('2026:12:08 11:30:45'), DateTime(2026, 12, 8, 11, 30, 45));
      expect(parseExifDateTime('2026-12-08T07:05:09'), DateTime(2026, 12, 8, 7, 5, 9));
      expect(parseExifDateTime('0000:00:00 00:00:00'), isNull);
      expect(parseExifDateTime('invalid'), isNull);

      expect(parseFilenameDateTime('IMG_20261208_113045.jpg'), DateTime(2026, 12, 8, 11, 30, 45));
      expect(parseFilenameDateTime('PXL_20261208_043045123.jpg'), DateTime(2026, 12, 8, 4, 30, 45));
      expect(parseFilenameDateTime('20261208_140500_001.jpg'), DateTime(2026, 12, 8, 14, 5, 0));
      expect(parseFilenameDateTime('random_photo.jpg'), isNull);
    });

    test('formats native and Nominatim addresses cleanly', () {
      expect(
        formatAddressParts(['Jl. Khatib Sulaiman', '8765+22', 'Alai Parak Kopi', 'Padang Utara', 'padang utara', 'Sumatera Barat']),
        'Jl. Khatib Sulaiman, Alai Parak Kopi, Padang Utara, Sumatera Barat',
      );
      expect(
        parseNominatimAddress({
          'address': {
            'road': 'Jl. Jenderal Sudirman',
            'suburb': 'Jati',
            'city_district': 'Padang Timur',
            'city': 'Kota Padang',
            'state': 'Sumatera Barat',
          },
          'display_name': 'Full Display Name',
        }),
        'Jl. Jenderal Sudirman, Jati, Padang Timur, Kota Padang, Sumatera Barat',
      );
      expect(parseNominatimAddress({'display_name': 'Padang, Sumatera Barat'}), 'Padang, Sumatera Barat');
      expect(parseNominatimAddress({}), isNull);
    });
  });
}
