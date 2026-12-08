package com.anugerahsurya.laporyuk

import android.graphics.Bitmap
import android.location.Address
import android.location.Geocoder
import android.media.ExifInterface
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "lapor_sur/native").setMethodCallHandler { call, result ->
            when (call.method) {
                "sdkInt" -> result.success(Build.VERSION.SDK_INT)
                "externalRoot" -> result.success(Environment.getExternalStorageDirectory().absolutePath)
                "hasAllFilesAccess" -> result.success(
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) Environment.isExternalStorageManager() else true
                )
                "scanFiles" -> {
                    val paths = call.argument<List<String>>("paths") ?: emptyList()
                    if (paths.isNotEmpty()) MediaScannerConnection.scanFile(this, paths.toTypedArray(), null, null)
                    result.success(null)
                }
                "readExif" -> {
                    val path = call.argument<String>("path")
                    if (path == null) {
                        result.error("EXIF", "Missing path", null)
                    } else {
                        Thread {
                            try {
                                val data = readExif(path)
                                runOnUiThread { result.success(data) }
                            } catch (e: Exception) {
                                runOnUiThread { result.success(emptyMap<String, Any?>()) }
                            }
                        }.start()
                    }
                }
                "reverseGeocode" -> {
                    val lat = call.argument<Double>("lat")
                    val lng = call.argument<Double>("lng")
                    if (lat == null || lng == null) {
                        result.success(null)
                    } else {
                        Thread {
                            val addr = try {
                                reverseGeocode(lat, lng)
                            } catch (_: Exception) {
                                null
                            }
                            runOnUiThread { result.success(addr) }
                        }.start()
                    }
                }
                "saveJpeg" -> {
                    // Runs off the UI thread: encoding a full frame takes a moment.
                    Thread {
                        try {
                            saveJpeg(
                                call.argument<ByteArray>("rgba")!!,
                                call.argument<Int>("width")!!,
                                call.argument<Int>("height")!!,
                                call.argument<String>("path")!!,
                                call.argument<Int>("quality") ?: 90,
                                call.argument<Double>("lat"),
                                call.argument<Double>("lng"),
                                call.argument<Long>("timeMillis"),
                            )
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("JPEG", e.message, null) }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun saveJpeg(
        rgba: ByteArray, width: Int, height: Int, path: String, quality: Int,
        lat: Double?, lng: Double?, timeMillis: Long?,
    ) {
        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bmp.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
        File(path).parentFile?.mkdirs()
        FileOutputStream(path).use { bmp.compress(Bitmap.CompressFormat.JPEG, quality, it) }
        bmp.recycle()

        val exif = ExifInterface(path)
        if (lat != null && lng != null) {
            exif.setAttribute(ExifInterface.TAG_GPS_LATITUDE, toDms(lat))
            exif.setAttribute(ExifInterface.TAG_GPS_LATITUDE_REF, if (lat >= 0) "N" else "S")
            exif.setAttribute(ExifInterface.TAG_GPS_LONGITUDE, toDms(lng))
            exif.setAttribute(ExifInterface.TAG_GPS_LONGITUDE_REF, if (lng >= 0) "E" else "W")
        }
        if (timeMillis != null) {
            val stamp = SimpleDateFormat("yyyy:MM:dd HH:mm:ss", Locale.US).format(Date(timeMillis))
            exif.setAttribute(ExifInterface.TAG_DATETIME, stamp)
            exif.setAttribute(ExifInterface.TAG_DATETIME_ORIGINAL, stamp)
        }
        exif.setAttribute(ExifInterface.TAG_SOFTWARE, "Lapor Yuk")
        exif.saveAttributes()
    }

    private fun readExif(path: String): Map<String, Any?> {
        val exif = ExifInterface(path)
        val latLong = FloatArray(2)
        val hasLoc = exif.getLatLong(latLong)
        val dt = exif.getAttribute(ExifInterface.TAG_DATETIME_ORIGINAL)
            ?: exif.getAttribute("DateTimeDigitized")
            ?: exif.getAttribute(ExifInterface.TAG_DATETIME)
        val acc = exif.getAttributeDouble("GPSHPositioningError", Double.NaN)
        return mapOf(
            "lat" to if (hasLoc) latLong[0].toDouble() else null,
            "lng" to if (hasLoc) latLong[1].toDouble() else null,
            "accuracy" to if (acc.isNaN() || acc <= 0) null else acc,
            "dateTime" to dt,
        )
    }

    private fun reverseGeocode(lat: Double, lng: Double): String? {
        if (!Geocoder.isPresent()) return null
        val locales = listOf(Locale("id", "ID"), Locale.getDefault())
        for (loc in locales) {
            val list = geocodeOnce(Geocoder(this, loc), lat, lng)
            val formatted = formatAddresses(list)
            if (formatted != null) return formatted
        }
        return null
    }

    @Suppress("DEPRECATION")
    private fun geocodeOnce(geocoder: Geocoder, lat: Double, lng: Double): List<Address> {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            val latch = CountDownLatch(1)
            var out: List<Address> = emptyList()
            try {
                geocoder.getFromLocation(lat, lng, 3, object : Geocoder.GeocodeListener {
                    override fun onGeocode(addresses: MutableList<Address>) {
                        out = addresses
                        latch.countDown()
                    }

                    override fun onError(errorMessage: String?) {
                        latch.countDown()
                    }
                })
                latch.await(6, TimeUnit.SECONDS)
            } catch (_: Exception) {}
            return out
        }
        return try {
            geocoder.getFromLocation(lat, lng, 3) ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
    }

    private fun formatAddresses(list: List<Address>): String? {
        if (list.isEmpty()) return null
        val pm = list.first()
        val parts = mutableListOf<String>()
        val candidates = listOf(
            pm.thoroughfare,
            pm.subLocality,
            pm.locality,
            pm.subAdminArea,
            pm.adminArea,
        )
        for (raw in candidates) {
            val v = raw?.trim() ?: ""
            if (v.isEmpty() || v.contains("+")) continue
            if (parts.any { it.equals(v, ignoreCase = true) }) continue
            parts.add(v)
        }
        if (parts.isEmpty()) {
            val line = pm.getAddressLine(0)?.trim() ?: ""
            if (line.isNotEmpty()) return line
        }
        return if (parts.isEmpty()) null else parts.joinToString(", ")
    }

    /** Decimal degrees -> EXIF rational "d/1,m/1,s/10000". */
    private fun toDms(value: Double): String {
        var v = Math.abs(value)
        val d = v.toInt()
        v = (v - d) * 60
        val m = v.toInt()
        val s = Math.round((v - m) * 60 * 10000)
        return "$d/1,$m/1,$s/10000"
    }
}
