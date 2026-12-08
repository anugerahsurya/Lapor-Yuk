import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';

import 'storage_service.dart';

abstract final class LocationService {
  /// Asks for permission if needed. Returns false if location is unusable.
  static Future<bool> ensurePermission() async {
    if (!await Geolocator.isLocationServiceEnabled()) return false;
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) perm = await Geolocator.requestPermission();
    return perm == LocationPermission.always || perm == LocationPermission.whileInUse;
  }

  static Stream<Position> stream() => Geolocator.getPositionStream(
    locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 3),
  );

  static Future<Position?> current() async {
    if (!await ensurePermission()) return null;
    try {
      return await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 12)),
      );
    } catch (_) {
      return Geolocator.getLastKnownPosition();
    }
  }

  static Future<bool> isOnline() async {
    try {
      final r = await Connectivity().checkConnectivity();
      return r.any((e) => e != ConnectivityResult.none);
    } catch (_) {
      return false;
    }
  }

  static Stream<bool> onlineChanges() =>
      Connectivity().onConnectivityChanged.map((r) => r.any((e) => e != ConnectivityResult.none));

  /// Reverse geocode via Android native Geocoder, falling back to OpenStreetMap
  /// Nominatim or the geocoding plugin. Returns null when offline or failing.
  static Future<String?> address(double lat, double lng) async {
    if (!await isOnline()) return null;
    try {
      final nativeAddr = await Native.reverseGeocode(lat, lng);
      if (nativeAddr != null && nativeAddr.trim().isNotEmpty) return nativeAddr.trim();
    } catch (_) {}
    try {
      final nom = await _nominatimAddress(lat, lng);
      if (nom != null && nom.trim().isNotEmpty) return nom.trim();
    } catch (_) {}
    try {
      final list = await Geocoding().placemarkFromCoordinates(lat, lng).timeout(const Duration(seconds: 6));
      if (list.isEmpty) return null;
      final pm = list.first;
      return formatAddressParts([pm.street, pm.subLocality, pm.locality, pm.subAdministrativeArea, pm.administrativeArea]);
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _nominatimAddress(double lat, double lng) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final uri = Uri.parse(
        'https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=$lat&lon=$lng&accept-language=id&zoom=16',
      );
      final req = await client.getUrl(uri);
      req.headers.set(HttpHeaders.userAgentHeader, 'LaporYuk/1.8 (com.anugerahsurya.laporyuk)');
      final resp = await req.close().timeout(const Duration(seconds: 7));
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      return parseNominatimAddress(jsonDecode(body) as Map<String, dynamic>);
    } finally {
      client.close();
    }
  }
}

String? formatAddressParts(Iterable<String?> candidates) {
  final parts = <String>[];
  for (final s in candidates) {
    final v = s?.trim() ?? '';
    if (v.isEmpty || v.contains('+')) continue; // skip plus-codes
    if (parts.any((x) => x.toLowerCase() == v.toLowerCase())) continue;
    parts.add(v);
  }
  return parts.isEmpty ? null : parts.join(', ');
}

String? parseNominatimAddress(Map<String, dynamic> json) {
  final addr = json['address'];
  if (addr is Map<String, dynamic>) {
    final formatted = formatAddressParts([
      addr['road'] as String?,
      (addr['village'] ?? addr['suburb'] ?? addr['neighbourhood']) as String?,
      (addr['city_district'] ?? addr['subdistrict']) as String?,
      (addr['city'] ?? addr['town'] ?? addr['county'] ?? addr['municipality']) as String?,
      addr['state'] as String?,
    ]);
    if (formatted != null) return formatted;
  }
  final disp = (json['display_name'] as String?)?.trim();
  return (disp == null || disp.isEmpty) ? null : disp;
}

String fmtCoord(double lat, double lng) =>
    '${lat.abs().toStringAsFixed(5)}° ${lat < 0 ? 'LS' : 'LU'}  ${lng.abs().toStringAsFixed(5)}° ${lng < 0 ? 'BB' : 'BT'}';
