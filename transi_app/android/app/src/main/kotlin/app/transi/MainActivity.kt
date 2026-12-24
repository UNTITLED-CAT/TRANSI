package app.transi

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.transi/system").setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> result.success(show(Intent(Intent.ACTION_VIEW, Uri.parse(call.arguments as String))))
                "install" -> result.success(install(File(call.arguments as String)))
                else -> result.notImplemented()
            }
        }
    }

    /** Hands a new version of this app to the installer of Android, which asks the user. False: it is not one. */
    private fun install(file: File): Boolean {
        val own = packageManager.getPackageInfo(packageName, signed)
        val next = packageManager.getPackageArchiveInfo(file.path, signed) ?: return false
        if (next.packageName != packageName || version(next) <= version(own)) return false
        if (signers(next).isEmpty() || signers(next) != signers(own)) return false
        val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
        return show(
            Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, "application/vnd.android.package-archive")
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        )
    }

    private fun show(intent: Intent): Boolean = try {
        startActivity(intent)
        true
    } catch (_: ActivityNotFoundException) {
        false
    }

    @Suppress("DEPRECATION")
    private val signed =
        if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES

    @Suppress("DEPRECATION")
    private fun version(p: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) p.longVersionCode else p.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signers(p: PackageInfo): Set<String> =
        (if (Build.VERSION.SDK_INT >= 28) p.signingInfo?.apkContentsSigners else p.signatures)
            .orEmpty().map { it.toCharsString() }.toSet()
}
