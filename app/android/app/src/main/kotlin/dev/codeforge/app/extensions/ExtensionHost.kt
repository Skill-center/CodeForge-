package dev.codeforge.app.extensions

import android.content.Context
import android.content.pm.PackageManager
import android.os.Handler
import android.os.Looper
import android.util.Log
import dev.codeforge.runtime.core.HarnessPaths
import java.io.File
import java.io.IOException
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException

/**
 * The installer's host (Phase 8 W4; pigeons/extension_api.dart;
 * docs/EXTENSION_API.md §2, §8): Dart's typed way to the files of an
 * extension, and nothing else.
 *
 * It is a thin front for [ExtensionInstaller], which owns the one property
 * worth having here — after any call an extension is whole at its place or
 * not there at all — and for [ExtensionPackage], which decides whether a
 * `.cfext` may be installed at all. This class adds three things and no
 * decisions:
 *
 *  * **One thread.** Every call runs on a single background thread, in the
 *    order Dart made it, and answers on the main one. Unpacking a package
 *    is file work, and the installer is `@Synchronized` anyway; a queue of
 *    one keeps two installs from racing for the same staging folder.
 *  * **The manifest as text.** What crosses to Dart is the package's own
 *    `extension.json`, which Dart parses with its own reader
 *    (core/extensions/extension_manifest.dart). Neither side mirrors the
 *    other's schema, so neither can drift from the file.
 *  * **A sweep before the first list.** Leftovers from an install that was
 *    interrupted by a process death go before anyone looks.
 *
 * What the host never does: grant an extension anything, start one, or
 * remember whether one is on. That is the register's, in Dart
 * (services/extensions/extension_register.dart) — installing is not
 * enabling.
 *
 * A refusal crosses as a [FlutterError] whose code is the
 * [ExtensionProblem] and whose message is the installer's own words, so
 * the screen can say exactly what was wrong with the file the user picked.
 */
class ExtensionHost(context: Context) : ExtensionApi {
    private val app = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val pool: ExecutorService = Executors.newSingleThreadExecutor { task ->
        Thread(task, "codeforge-extensions").apply { isDaemon = true }
    }

    @Volatile
    private var closed = false

    private var swept = false

    /**
     * Made on the worker, never the main thread: [HarnessPaths.forApp]
     * creates the runtime's folders, whose `codeforge/` holds our state.
     */
    private val installer: ExtensionInstaller by lazy {
        ExtensionInstaller(HarnessPaths.forApp(app).root(), version())
    }

    override fun installed(callback: (Result<List<InstalledExtensionMessage>>) -> Unit) {
        work("installed", callback) {
            sweepOnce()
            installer.installed().mapNotNull { message(it) }
        }
    }

    override fun inspect(path: String, callback: (Result<String>) -> Unit) {
        work("inspect", callback) {
            val file = File(path)
            // The whole decision, exactly as an install makes it: a package
            // that would be refused is refused here, before the user has
            // been shown anything to agree to.
            ExtensionPackage.inspect(file, version())
            ExtensionPackage.read(
                file,
                ExtensionManifest.MANIFEST,
                ExtensionPackage.MAX_MANIFEST_BYTES.toLong(),
            ).toString(Charsets.UTF_8)
        }
    }

    override fun install(path: String, callback: (Result<InstalledExtensionMessage>) -> Unit) {
        work("install", callback) {
            val file = File(path)
            try {
                val outcome = installer.install(file)
                message(outcome.installed)
                    ?: throw ExtensionFailure(
                        ExtensionProblem.STORAGE,
                        "${outcome.installed.id} was installed and could not be read back",
                    )
            } finally {
                // The picker's copy is the app's own; it has done its work
                // whether the install took or not.
                deletePicked(file)
            }
        }
    }

    override fun remove(id: String, callback: (Result<Unit>) -> Unit) {
        work("remove", callback) { installer.remove(id) }
    }

    /** Ends the host with its engine; calls after this are refused. */
    fun close() {
        closed = true
        pool.shutdownNow()
    }

    /** Runs [body] on the worker and answers on the main thread. */
    private fun <T> work(what: String, callback: (Result<T>) -> Unit, body: () -> T) {
        if (closed) {
            answer(callback, Result.failure(refusal(ExtensionProblem.STORAGE, "the app is closing")))
            return
        }
        try {
            pool.execute {
                val result = try {
                    Result.success(body())
                } catch (refused: ExtensionFailure) {
                    Log.i(TAG, "$what refused: ${refused.problem.code}")
                    Result.failure(refusal(refused.problem, refused.message ?: refused.problem.code))
                } catch (broken: IOException) {
                    Log.w(TAG, "$what failed", broken)
                    Result.failure(refusal(ExtensionProblem.STORAGE, broken.message ?: "the device could not do it"))
                } catch (unexpected: RuntimeException) {
                    Log.w(TAG, "$what failed", unexpected)
                    Result.failure(refusal(ExtensionProblem.STORAGE, unexpected.message ?: "the app could not do it"))
                }
                answer(callback, result)
            }
        } catch (rejected: RejectedExecutionException) {
            answer(callback, Result.failure(refusal(ExtensionProblem.STORAGE, "the app is closing")))
        }
    }

    private fun <T> answer(callback: (Result<T>) -> Unit, result: Result<T>) {
        main.post { callback(result) }
    }

    private fun refusal(problem: ExtensionProblem, message: String): FlutterError =
        FlutterError(problem.code, message, null)

    /** Once per process, before anything is listed. */
    private fun sweepOnce() {
        if (swept) return
        swept = true
        val gone = installer.sweep()
        if (gone > 0) Log.i(TAG, "swept $gone leftover folder(s)")
    }

    /**
     * What Dart is told about an installed extension, or null when its
     * `extension.json` has gone: the installer only lists what it could
     * read, and a folder that changed under us is simply not one.
     */
    private fun message(installed: ExtensionInstaller.Installed): InstalledExtensionMessage? {
        val manifest = try {
            File(installed.directory, ExtensionManifest.MANIFEST).readText(Charsets.UTF_8)
        } catch (unreadable: IOException) {
            Log.w(TAG, "the manifest of ${installed.id} could not be read", unreadable)
            return null
        }
        return InstalledExtensionMessage(
            id = installed.id,
            version = installed.manifest.version,
            manifest = manifest,
            root = installed.directory.path,
            files = installed.files.toLong(),
            bytes = installed.bytes,
            installedAt = installed.installedAt,
        )
    }

    /** The copy the picker made, inside the app's cache, and nothing else. */
    private fun deletePicked(file: File) {
        try {
            val cache = app.cacheDir.canonicalFile.path + File.separator
            if (file.canonicalFile.path.startsWith(cache)) file.delete()
        } catch (unreadable: IOException) {
            Log.w(TAG, "the picked file could not be removed", unreadable)
        }
    }

    /** This build's version, which a package's `engines.codeforge` must accept. */
    private fun version(): String =
        try {
            app.packageManager.getPackageInfo(app.packageName, 0).versionName.orEmpty()
        } catch (missing: PackageManager.NameNotFoundException) {
            ""
        }

    companion object {
        private const val TAG = "CodeForgeExtensions"
    }
}
