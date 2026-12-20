package com.shocknight.finance

import android.content.Context
import androidx.core.content.ContextCompat
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.TimeUnit

/** Only a service name and a one-way account identifier enter WorkManager. */
internal object FinanceJobs {
    private const val tag = "shocknight.periodic"
    const val workerChannel = "com.shocknight.finance/worker"

    fun validate(value: String?) = requireNotNull(value).also {
        require(it.matches(Regex("^(gmail|drive):[a-f0-9]{64}$")))
    }

    fun attach(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.shocknight.finance/jobs").setMethodCallHandler { call, result ->
            try {
                val manager = WorkManager.getInstance(context)
                val operation = when (call.method) {
                    "cancelAll" -> manager.cancelAllWorkByTag(tag)
                    "cancel" -> manager.cancelUniqueWork(validate(call.arguments as? String))
                    "schedule" -> {
                        val key = validate(call.argument("key"))
                        val minutes = requireNotNull(call.argument<Int>("minutes"))
                        require(minutes in 15..44640)
                        val constraints = Constraints.Builder()
                            .setRequiredNetworkType(NetworkType.CONNECTED)
                            .setRequiresStorageNotLow(true).build()
                        val work = PeriodicWorkRequestBuilder<FinanceWorker>(minutes.toLong(), TimeUnit.MINUTES)
                            .setInputData(workDataOf("key" to key))
                            .setConstraints(constraints)
                            .setInitialDelay(minutes.toLong(), TimeUnit.MINUTES)
                            .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 1, TimeUnit.MINUTES)
                            .addTag(tag).build()
                        manager.enqueueUniquePeriodicWork(key, ExistingPeriodicWorkPolicy.UPDATE, work)
                    }
                    else -> {
                        result.notImplemented()
                        return@setMethodCallHandler
                    }
                }
                val future = operation.result
                future.addListener({
                    try {
                        future.get()
                        result.success(null)
                    } catch (_: Exception) {
                        result.error("schedule", null, null)
                    }
                }, ContextCompat.getMainExecutor(context))
            } catch (_: Exception) {
                result.error("schedule", null, null)
            }
        }
    }
}

class FinanceWorker(context: Context, args: WorkerParameters) : CoroutineWorker(context, args) {
    override suspend fun doWork(): Result {
        val key = FinanceJobs.validate(inputData.getString("key"))
        val finished = CompletableDeferred<Boolean>()
        var engine: FlutterEngine? = null
        return try {
            withContext(Dispatchers.Main) {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(applicationContext)
                loader.ensureInitializationComplete(applicationContext, null)
                val instance = FlutterEngine(applicationContext)
                engine = instance
                val messenger = instance.dartExecutor.binaryMessenger
                Vault(applicationContext).attach(messenger)
                GoogleAccess(applicationContext).attach(messenger)
                PaperReader(applicationContext).attach(messenger)
                MethodChannel(messenger, FinanceJobs.workerChannel).setMethodCallHandler { call, result ->
                    when (call.method) {
                        "ready" -> result.success(key)
                        "done" -> {
                            result.success(null)
                            finished.complete(call.arguments == true)
                        }
                        else -> result.notImplemented()
                    }
                }
                instance.dartExecutor.executeDartEntrypoint(
                    DartExecutor.DartEntrypoint(loader.findAppBundlePath(), "financeWorker")
                )
            }
            val retry = withTimeoutOrNull(9 * 60 * 1000L) { finished.await() } ?: true
            if (retry && runAttemptCount < 3) Result.retry() else Result.success()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            if (runAttemptCount < 3) Result.retry() else Result.failure()
        } finally {
            withContext(NonCancellable + Dispatchers.Main) { engine?.destroy() }
        }
    }
}
