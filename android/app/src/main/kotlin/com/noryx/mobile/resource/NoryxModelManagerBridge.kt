package com.noryx.mobile.resource

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * Flutter bridge for user-selected local model import. It copies the selected
 * content URI into app-private storage and verifies the declared SHA-256.
 * It never downloads a model or extracts an archive.
 */
class NoryxModelManagerBridge : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistryActivityResultCompat {

    private var appContext: Context? = null
    private var activity: Activity? = null
    private var binding: ActivityPluginBinding? = null
    private var channel: MethodChannel? = null
    private var pendingImport: MethodChannel.Result? = null
    private var pendingManifest: LocalModelStore.ModelManifest? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.noryx.mobile/models").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: return result.error("DETACHED", "Model manager detached", null)
        when (call.method) {
            "listModels" -> {
                result.success(runCatching { store(context).list().map(::toMap) }
                    .getOrElse { return result.error("REGISTRY_ERROR", it.message, null) })
            }
            "importModel" -> {
                val current = activity ?: return result.error("NO_ACTIVITY", "Open the model manager from NORYX first", null)
                if (pendingImport != null) return result.error("BUSY", "A model import is already in progress", null)
                val manifest = try {
                    parseManifest(call.arguments as? Map<*, *> ?: error("Missing model descriptor"))
                } catch (failure: Exception) {
                    return result.error("INVALID_MANIFEST", failure.message, null)
                }
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = "*/*"
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                }
                pendingImport = result
                pendingManifest = manifest
                try {
                    current.startActivityForResult(intent, REQUEST_IMPORT)
                } catch (failure: Exception) {
                    pendingImport = null
                    pendingManifest = null
                    result.error("PICKER_FAILED", failure.message, null)
                }
            }
            "removeModel" -> {
                val id = call.argument<String>("modelId")
                    ?: return result.error("INVALID_ID", "modelId is required", null)
                val guard = NoryxModelManagerHooks.removalGuard
                    ?: return result.error("RUNTIME_NOT_READY", "Model runtime must be connected before a model can be removed", null)
                if (!guard.unloadIfIdle(id)) {
                    return result.error("MODEL_IN_USE", "Unload is not safe while the model has active leases", null)
                }
                result.success(store(context).remove(id))
            }
            else -> result.notImplemented()
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_IMPORT) return false
        val methodResult = pendingImport ?: return true
        val manifest = pendingManifest
        pendingImport = null
        pendingManifest = null

        if (resultCode != Activity.RESULT_OK || data?.data == null || manifest == null) {
            methodResult.error("IMPORT_CANCELLED", "No model was imported", null)
            return true
        }
        val context = appContext
        if (context == null) {
            methodResult.error("DETACHED", "NORYX was detached during model import", null)
            return true
        }
        try {
            val modelStore = store(context)
            val imported = modelStore.import(data.data!!, manifest)
            if (manifest.role.equals("LOCAL_LLM", ignoreCase = true)) {
                val validator = NoryxModelManagerHooks.ggufImportValidator
                if (validator == null) {
                    modelStore.remove(imported.modelId)
                    error("A pinned llama.cpp GGUF metadata validator must be registered before LOCAL_LLM imports are enabled")
                }
                try {
                    validator.validate(imported.file)
                } catch (validationFailure: Exception) {
                    runCatching { modelStore.remove(imported.modelId) }
                    throw IllegalArgumentException(
                        "GGUF validation failed; model was removed from the registry: ${validationFailure.message}",
                        validationFailure,
                    )
                }
            }
            methodResult.success(toMap(imported))
        } catch (failure: Exception) {
            methodResult.error("IMPORT_FAILED", failure.message ?: "Model import failed", null)
        }
        return true
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        this.binding = binding
        binding.addActivityResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = detachActivity()
    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)
    override fun onDetachedFromActivity() = detachActivity()

    private fun detachActivity() {
        binding?.removeActivityResultListener(this)
        binding = null
        activity = null
        pendingImport?.error("ACTIVITY_DETACHED", "Activity detached before model selection completed", null)
        pendingImport = null
        pendingManifest = null
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        detachActivity()
        channel?.setMethodCallHandler(null)
        channel = null
        appContext = null
    }

    private fun store(context: Context) = LocalModelStore(context.filesDir, context.contentResolver)

    private fun parseManifest(values: Map<*, *>): LocalModelStore.ModelManifest {
        fun string(key: String) = values[key] as? String ?: error("$key is required")
        fun number(key: String) = (values[key] as? Number)?.toLong() ?: error("$key is required")
        val abis = (values["supportedAbis"] as? List<*>)?.map {
            it as? String ?: error("supportedAbis must contain strings")
        }?.toSet() ?: error("supportedAbis is required")
        val review = values["licenseReviewed"] as? Boolean ?: false
        require(review) { "The model license must be reviewed and acknowledged before import" }
        return LocalModelStore.ModelManifest(
            modelId = string("modelId"),
            revision = string("revision"),
            role = string("role"),
            expectedSha256 = string("sha256"),
            licenseId = string("licenseId"),
            sourceUrl = string("sourceUrl"),
            attribution = string("attribution"),
            supportedAbis = abis,
            estimatedResidentBytes = number("estimatedResidentBytes"),
            estimatedPeakAdditionalBytes = number("estimatedPeakAdditionalBytes"),
            licenseReviewed = review,
        )
    }

    private fun toMap(model: LocalModelStore.ImportedModel): Map<String, Any> = mapOf(
        "modelId" to model.modelId,
        "revision" to model.revision,
        "role" to model.role,
        "sha256" to model.sha256,
        "fileBytes" to model.fileBytes,
        "licenseId" to model.licenseId,
        "sourceUrl" to model.sourceUrl,
        "attribution" to model.attribution,
        "supportedAbis" to model.supportedAbis.toList(),
        "estimatedResidentBytes" to model.estimatedResidentBytes,
        "estimatedPeakAdditionalBytes" to model.estimatedPeakAdditionalBytes,
        "licenseReviewed" to model.licenseReviewed,
    )

    companion object { private const val REQUEST_IMPORT = 7411 }
}

/** App integration must register a runtime-aware unload guard before removals are enabled. */
fun interface ModelRemovalGuard {
    fun unloadIfIdle(modelId: String): Boolean
}

fun interface GgufImportValidator {
    /** Must parse and validate the GGUF metadata through the pinned runtime reader. */
    fun validate(file: java.io.File)
}

object NoryxModelManagerHooks {
    @Volatile var removalGuard: ModelRemovalGuard? = null
    @Volatile var ggufImportValidator: GgufImportValidator? = null
}

/** Small adapter interface keeps this source compatible with Flutter embedding's ActivityResultListener. */
interface PluginRegistryActivityResultCompat : io.flutter.plugin.common.PluginRegistry.ActivityResultListener
