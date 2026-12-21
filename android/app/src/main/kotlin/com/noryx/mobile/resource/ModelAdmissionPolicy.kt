package com.noryx.mobile.resource

/**
 * Hardware-parameterized model admission policy for NORYX.
 *
 * This module is a pure Kotlin/JVM decision core. It does not read Android
 * telemetry, load models, unload runtimes, or select a model for a device.
 */
object ModelAdmissionPolicy {
    enum class ModelRole {
        WAKE_WORD,
        ASR,
        TTS,
        LOCAL_LLM,
        SPEAKER_PERSONALIZATION,
        SCREEN_UNDERSTANDING,
        EMBEDDING,
        RERANKER,
    }

    enum class WorkloadPriority {
        WAKE_WORD,
        USER_INTERACTIVE,
        BACKGROUND,
    }

    enum class ThermalSeverity {
        UNKNOWN,
        NONE,
        LIGHT,
        MODERATE,
        SEVERE,
        CRITICAL,
        EMERGENCY,
        SHUTDOWN,
    }

    enum class Outcome {
        ALLOW_NEW_LOAD,
        REUSE_RESIDENT_INSTANCE,
        JOIN_EXISTING_LOAD,
        EVICTION_REQUIRED,
        DENY,
    }

    enum class Reason {
        ADMISSION_ALLOWED,
        EXACT_ARTIFACT_ALREADY_RESIDENT,
        IDENTICAL_ARTIFACT_ALREADY_RESIDENT,
        IDENTICAL_LOAD_ALREADY_IN_PROGRESS,
        IDENTITY_DIGEST_CONFLICT,
        INVALID_MODEL_DESCRIPTOR,
        INVALID_TELEMETRY,
        INVALID_GOVERNOR_CONFIG,
        MODEL_NOT_IMPORTED_LOCALLY,
        MODEL_CHECKSUM_NOT_VERIFIED,
        MODEL_LICENSE_NOT_REVIEWED,
        MODEL_ABI_UNSUPPORTED,
        DEVICE_API_UNSUPPORTED,
        MODEL_PEAK_EXCEEDS_CONFIGURED_LIMIT,
        INSUFFICIENT_MEMORY_HEADROOM,
        LOW_MEMORY_SIGNAL_ACTIVE,
        THERMAL_LIMIT_ACTIVE,
        UNKNOWN_THERMAL_BACKGROUND_DENIED,
        UNKNOWN_THERMAL_DENIED,
        MODERATE_THERMAL_BACKGROUND_DENIED,
        IN_FLIGHT_LOAD_LIMIT,
        RESIDENT_MODEL_LIMIT,
        ACTIVE_MODEL_CANNOT_BE_EVICTED,
        DUPLICATE_RESIDENT_REGISTRY_ENTRY,
        DUPLICATE_RESIDENT_DIGEST,
        DUPLICATE_IN_FLIGHT_REGISTRY_ENTRY,
        INVALID_RUNTIME_REGISTRY_ENTRY,
    }

    data class Artifact(
        val modelId: String,
        val sha256: String,
        val role: ModelRole,
        val fileBytes: Long,
        val estimatedResidentBytes: Long,
        val estimatedPeakAdditionalBytes: Long,
        val supportedAbis: Set<String>,
        val importedLocally: Boolean,
        val checksumVerified: Boolean,
        val licenseReviewed: Boolean,
    )

    data class DeviceTelemetry(
        val apiLevel: Int,
        val abi: String,
        val totalRamBytes: Long,
        val availableRamBytes: Long,
        val appPssBytes: Long,
        val thermal: ThermalSeverity,
        val lowMemory: Boolean,
    )

    data class GovernorConfig(
        val minimumSystemReserveBytes: Long,
        val minimumAvailableAfterLoadBytes: Long,
        val maximumPeakAdditionalBytes: Long,
        val maximumResidentModels: Int = 1,
        val maximumConcurrentLoads: Int = 1,
        val allowInteractiveLoadWhenThermalUnknown: Boolean = true,
    )

    data class ResidentModel(
        val modelId: String,
        val sha256: String,
        val residentBytes: Long,
        val activeLeaseCount: Int,
    )

    data class InFlightLoad(
        val modelId: String,
        val sha256: String,
    )

    data class Decision(
        val outcome: Outcome,
        val reason: Reason,
        val explanation: String,
        val estimatedAvailableAfterLoadBytes: Long? = null,
        val requiredAvailableBeforeLoadBytes: Long? = null,
        val modelsRequiringExplicitEviction: List<String> = emptyList(),
        val serializeInference: Boolean = true,
    )

    fun evaluate(
        artifact: Artifact,
        telemetry: DeviceTelemetry,
        config: GovernorConfig,
        residentModels: List<ResidentModel> = emptyList(),
        inFlightLoads: List<InFlightLoad> = emptyList(),
        priority: WorkloadPriority = WorkloadPriority.USER_INTERACTIVE,
    ): Decision {
        validateDescriptor(artifact)?.let { return deny(it, "Model descriptor is invalid.") }
        validateTelemetry(telemetry)?.let { return deny(it, "Device telemetry is invalid or incomplete.") }
        validateConfig(config)?.let { return deny(it, "Resource governor configuration is invalid.") }
        if (residentModels.map { it.modelId }.toSet().size != residentModels.size) {
            return deny(Reason.DUPLICATE_RESIDENT_REGISTRY_ENTRY, "Resident model registry contains duplicate model IDs.")
        }
        if (residentModels.map { it.sha256 }.toSet().size != residentModels.size) {
            return deny(Reason.DUPLICATE_RESIDENT_DIGEST, "Resident model registry contains duplicate content digests and would retain duplicate copies.")
        }
        if (residentModels.any { it.modelId.isBlank() || !SHA256.matches(it.sha256) || it.residentBytes < 0L || it.activeLeaseCount < 0 }) {
            return deny(Reason.INVALID_RUNTIME_REGISTRY_ENTRY, "Resident model registry contains invalid identity, digest, size or lease count.")
        }
        if (inFlightLoads.map { it.modelId }.toSet().size != inFlightLoads.size) {
            return deny(Reason.DUPLICATE_IN_FLIGHT_REGISTRY_ENTRY, "In-flight load registry contains duplicate model IDs.")
        }
        if (inFlightLoads.any { it.modelId.isBlank() || !SHA256.matches(it.sha256) }) {
            return deny(Reason.INVALID_RUNTIME_REGISTRY_ENTRY, "In-flight load registry contains an invalid model ID or digest.")
        }

        if (telemetry.apiLevel < 26) return deny(Reason.DEVICE_API_UNSUPPORTED, "The NORYX baseline requires Android API 26 or later.")
        if (!artifact.importedLocally) return deny(Reason.MODEL_NOT_IMPORTED_LOCALLY, "Only explicitly imported local model artifacts can be loaded.")
        if (!artifact.checksumVerified) return deny(Reason.MODEL_CHECKSUM_NOT_VERIFIED, "The model artifact SHA-256 has not been verified.")
        if (!artifact.licenseReviewed) return deny(Reason.MODEL_LICENSE_NOT_REVIEWED, "The exact model/runtime license has not been reviewed.")
        if (telemetry.abi !in artifact.supportedAbis) return deny(Reason.MODEL_ABI_UNSUPPORTED, "The artifact does not declare support for the detected device ABI.")

        val sameIdResident = residentModels.firstOrNull { it.modelId == artifact.modelId }
        if (sameIdResident != null) {
            return if (sameIdResident.sha256 == artifact.sha256) {
                Decision(
                    Outcome.REUSE_RESIDENT_INSTANCE,
                    Reason.EXACT_ARTIFACT_ALREADY_RESIDENT,
                    "The exact artifact is already resident; reuse the single runtime instance and serialize inference.",
                    serializeInference = true,
                )
            } else {
                deny(Reason.IDENTITY_DIGEST_CONFLICT, "A resident model ID is bound to a different SHA-256 digest.")
            }
        }
        val identicalResident = residentModels.firstOrNull { it.sha256 == artifact.sha256 }
        if (identicalResident != null) {
            return Decision(
                Outcome.REUSE_RESIDENT_INSTANCE,
                Reason.IDENTICAL_ARTIFACT_ALREADY_RESIDENT,
                "The same content digest is already resident as ${identicalResident.modelId}; do not create a duplicate copy.",
                serializeInference = true,
            )
        }

        val sameIdLoading = inFlightLoads.firstOrNull { it.modelId == artifact.modelId }
        if (sameIdLoading != null && sameIdLoading.sha256 != artifact.sha256) {
            return deny(Reason.IDENTITY_DIGEST_CONFLICT, "An in-flight model ID is bound to a different SHA-256 digest.")
        }
        val identicalLoading = inFlightLoads.firstOrNull { it.sha256 == artifact.sha256 }
        if (identicalLoading != null) {
            return Decision(
                Outcome.JOIN_EXISTING_LOAD,
                Reason.IDENTICAL_LOAD_ALREADY_IN_PROGRESS,
                "The same content digest is already loading as ${identicalLoading.modelId}; await its future rather than starting a duplicate loader.",
                serializeInference = true,
            )
        }
        if (inFlightLoads.size >= config.maximumConcurrentLoads) {
            return deny(Reason.IN_FLIGHT_LOAD_LIMIT, "The configured concurrent model-load limit is already reached.")
        }

        thermalFailure(telemetry.thermal, priority, config)?.let {
            return deny(it, "Thermal policy denies a new model load at the current device severity and task priority.")
        }
        if (telemetry.lowMemory) return deny(Reason.LOW_MEMORY_SIGNAL_ACTIVE, "Android reports low memory; no new model allocation is admitted.")
        if (artifact.estimatedPeakAdditionalBytes > config.maximumPeakAdditionalBytes) {
            return deny(Reason.MODEL_PEAK_EXCEEDS_CONFIGURED_LIMIT, "The estimated peak allocation exceeds the configured model-load ceiling.")
        }

        val requiredAvailable = safeAdd(config.minimumSystemReserveBytes, config.minimumAvailableAfterLoadBytes)
            ?: return deny(Reason.INVALID_GOVERNOR_CONFIG, "The configured memory reserve overflows the supported integer range.")
        val availableAfterLoad = telemetry.availableRamBytes - artifact.estimatedPeakAdditionalBytes
        if (availableAfterLoad < requiredAvailable) {
            return Decision(
                Outcome.DENY,
                Reason.INSUFFICIENT_MEMORY_HEADROOM,
                "Projected available RAM after peak allocation is below the configured OS reserve plus post-load headroom.",
                estimatedAvailableAfterLoadBytes = availableAfterLoad,
                requiredAvailableBeforeLoadBytes = requiredAvailable,
            )
        }

        if (residentModels.size >= config.maximumResidentModels) {
            val active = residentModels.filter { it.activeLeaseCount > 0 }
            if (active.isNotEmpty()) {
                return deny(Reason.ACTIVE_MODEL_CANNOT_BE_EVICTED, "A loaded model still has active inference leases; do not unload it or load another model.")
            }
            return Decision(
                Outcome.EVICTION_REQUIRED,
                Reason.RESIDENT_MODEL_LIMIT,
                "Resident model limit reached. Explicitly unload an idle model, verify teardown, then retry admission.",
                estimatedAvailableAfterLoadBytes = availableAfterLoad,
                requiredAvailableBeforeLoadBytes = requiredAvailable,
                modelsRequiringExplicitEviction = residentModels.map { it.modelId }.sorted(),
            )
        }

        return Decision(
            Outcome.ALLOW_NEW_LOAD,
            Reason.ADMISSION_ALLOWED,
            "Model load is admitted by the supplied telemetry and reviewed artifact manifest. The runtime must still handle allocation failure.",
            estimatedAvailableAfterLoadBytes = availableAfterLoad,
            requiredAvailableBeforeLoadBytes = requiredAvailable,
        )
    }

    private fun thermalFailure(
        thermal: ThermalSeverity,
        priority: WorkloadPriority,
        config: GovernorConfig,
    ): Reason? = when (thermal) {
        ThermalSeverity.SEVERE, ThermalSeverity.CRITICAL, ThermalSeverity.EMERGENCY, ThermalSeverity.SHUTDOWN -> Reason.THERMAL_LIMIT_ACTIVE
        ThermalSeverity.MODERATE -> if (priority == WorkloadPriority.BACKGROUND) Reason.MODERATE_THERMAL_BACKGROUND_DENIED else null
        ThermalSeverity.UNKNOWN -> when {
            priority == WorkloadPriority.BACKGROUND -> Reason.UNKNOWN_THERMAL_BACKGROUND_DENIED
            !config.allowInteractiveLoadWhenThermalUnknown -> Reason.UNKNOWN_THERMAL_DENIED
            else -> null
        }
        ThermalSeverity.NONE, ThermalSeverity.LIGHT -> null
    }

    private fun validateDescriptor(artifact: Artifact): Reason? {
        if (artifact.modelId.isBlank() || artifact.modelId.length > 128) return Reason.INVALID_MODEL_DESCRIPTOR
        if (!SHA256.matches(artifact.sha256)) return Reason.INVALID_MODEL_DESCRIPTOR
        if (artifact.fileBytes <= 0L || artifact.estimatedResidentBytes < 0L || artifact.estimatedPeakAdditionalBytes <= 0L) {
            return Reason.INVALID_MODEL_DESCRIPTOR
        }
        if (artifact.supportedAbis.isEmpty() || artifact.supportedAbis.any { it.isBlank() }) return Reason.INVALID_MODEL_DESCRIPTOR
        return null
    }

    private fun validateTelemetry(telemetry: DeviceTelemetry): Reason? {
        if (telemetry.apiLevel < 0 || telemetry.abi.isBlank()) return Reason.INVALID_TELEMETRY
        if (telemetry.totalRamBytes <= 0L || telemetry.availableRamBytes < 0L || telemetry.appPssBytes < 0L) return Reason.INVALID_TELEMETRY
        if (telemetry.availableRamBytes > telemetry.totalRamBytes || telemetry.appPssBytes > telemetry.totalRamBytes) return Reason.INVALID_TELEMETRY
        return null
    }

    private fun validateConfig(config: GovernorConfig): Reason? {
        if (config.minimumSystemReserveBytes < 0L || config.minimumAvailableAfterLoadBytes < 0L) return Reason.INVALID_GOVERNOR_CONFIG
        if (config.maximumPeakAdditionalBytes <= 0L || config.maximumResidentModels < 1 || config.maximumConcurrentLoads < 1) {
            return Reason.INVALID_GOVERNOR_CONFIG
        }
        if (safeAdd(config.minimumSystemReserveBytes, config.minimumAvailableAfterLoadBytes) == null) {
            return Reason.INVALID_GOVERNOR_CONFIG
        }
        return null
    }

    private fun safeAdd(left: Long, right: Long): Long? {
        if (right > 0L && left > Long.MAX_VALUE - right) return null
        return left + right
    }

    private fun deny(reason: Reason, explanation: String) = Decision(Outcome.DENY, reason, explanation)

    private val SHA256 = Regex("^[0-9a-f]{64}$")
}
