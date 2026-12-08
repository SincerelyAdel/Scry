package com.sincerelyadel.scry

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.Settings
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.webkit.CookieManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /// Waiting for the person to choose a book file.
    private var pendingPick: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The in-app browser's cookies for a site, including the ones its
        // scripts can't see. Used after passing ranobes.net's human check.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "scry/cookies")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "get" -> {
                        val manager = CookieManager.getInstance()
                        manager.flush()
                        result.success(manager.getCookie(call.argument<String>("url")))
                    }
                    else -> result.notImplemented()
                }
            }
        // Syncthing sync: access to the shared folder, and a name for this
        // device.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "scry/storage")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAccess" -> result.success(hasStorageAccess())
                    "requestAccess" -> {
                        requestStorageAccess()
                        result.success(null)
                    }
                    "deviceName" -> result.success(
                        listOf(Build.MANUFACTURER, Build.MODEL)
                            .filter { it.isNotBlank() }
                            .distinct()
                            .joinToString(" "),
                    )
                    else -> result.notImplemented()
                }
            }
        // Battery optimization, which makes Android put off background
        // refreshes for apps that aren't opened often.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "scry/power")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isIgnoringBatteryOptimizations" -> {
                        val power = getSystemService(POWER_SERVICE) as PowerManager
                        result.success(power.isIgnoringBatteryOptimizations(packageName))
                    }
                    "requestIgnoreBatteryOptimizations" -> {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName"),
                                ),
                            )
                        } catch (e: Exception) {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // Lets the person choose an EPUB file and hands back its bytes.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "scry/files")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "pickBook" -> pickBook(result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun hasStorageAccess(): Boolean =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            Environment.isExternalStorageManager()
        } else {
            checkSelfPermission(Manifest.permission.WRITE_EXTERNAL_STORAGE) ==
                PackageManager.PERMISSION_GRANTED
        }

    private fun requestStorageAccess() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                        Uri.parse("package:$packageName"),
                    ),
                )
            } catch (e: Exception) {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            }
        } else {
            requestPermissions(
                arrayOf(Manifest.permission.WRITE_EXTERNAL_STORAGE),
                STORAGE_REQUEST,
            )
        }
    }

    private fun pickBook(result: MethodChannel.Result) {
        pendingPick?.success(null)
        pendingPick = result
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            // Some file apps don't know the EPUB type, so allow any file too.
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                arrayOf("application/epub+zip", "application/octet-stream", "*/*"),
            )
        }
        try {
            startActivityForResult(intent, PICK_BOOK)
        } catch (e: Exception) {
            pendingPick = null
            result.error("unavailable", "No app to choose files with", null)
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_BOOK) return
        val result = pendingPick ?: return
        pendingPick = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
            return
        }
        val main = Handler(Looper.getMainLooper())
        // Books can be large; read off the main thread.
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                main.post { result.success(bytes) }
            } catch (e: Exception) {
                main.post { result.error("read", "Couldn't read the file", null) }
            }
        }.start()
    }

    companion object {
        private const val PICK_BOOK = 4711
        private const val STORAGE_REQUEST = 4712
    }
}
