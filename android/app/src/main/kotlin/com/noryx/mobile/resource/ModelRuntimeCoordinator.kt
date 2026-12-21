package com.noryx.mobile.resource

import java.io.Closeable
import java.io.File
import java.util.concurrent.locks.ReentrantLock
import kotlin.concurrent.withLock

/**
 * Single-resident-model coordinator. It serializes native loads and inference,
 * refuses implicit eviction, and uses the existing pure admission policy.
 * A backend must close all native handles in release().
 */
class ModelRuntimeCoordinator(
    private val telemetry: AndroidResourceTelemetry,
    private val config: ModelAdmissionPolicy.GovernorConfig,
    private val backend: ModelBackend,
) : Closeable {
    interface ModelBackend {
        fun load(file: File, role: ModelAdmissionPolicy.ModelRole): RuntimeHandle
    }

    interface RuntimeHandle : Closeable {
        fun infer(input: String): String
    }

    private data class Resident(
        val modelId: String,
        val sha256: String,
        val residentBytes: Long,
        val handle: RuntimeHandle,
        var leases: Int,
    )

    private val lock = ReentrantLock()
    private val inferenceLock = ReentrantLock()
    private val residents = linkedMapOf<String, Resident>()
    private var closed = false

    inner class Lease internal constructor(private val residentId: String) : Closeable {
        private var released = false

        fun infer(input: String): String {
            check(!released) { "Model lease is closed" }
            require(input.isNotBlank() && input.length <= MAX_INPUT_CHARS)
            return inferenceLock.withLock {
                lock.withLock {
                    check(!closed) { "Model coordinator is closed" }
                    residents[residentId]?.handle ?: error("Model was unloaded")
                }.infer(input)
            }
        }

        override fun close() {
            lock.withLock {
                if (released) return
                released = true
                residents[residentId]?.let { it.leases = (it.leases - 1).coerceAtLeast(0) }
            }
        }
    }

    data class LoadResult(
        val decision: ModelAdmissionPolicy.Decision,
        val lease: Lease?,
    )

    fun acquire(
        artifact: ModelAdmissionPolicy.Artifact,
        modelFile: File,
        priority: ModelAdmissionPolicy.WorkloadPriority,
    ): LoadResult = lock.withLock {
        check(!closed) { "Model coordinator is closed" }
        require(modelFile.isFile && modelFile.length() == artifact.fileBytes)
        val installed = telemetry.snapshot()
        val residentSnapshot = residents.values.map {
            ModelAdmissionPolicy.ResidentModel(it.modelId, it.sha256, it.residentBytes, it.leases)
        }
        val decision = ModelAdmissionPolicy.evaluate(
            artifact = artifact,
            telemetry = installed,
            config = config,
            residentModels = residentSnapshot,
            priority = priority,
        )
        when (decision.outcome) {
            ModelAdmissionPolicy.Outcome.REUSE_RESIDENT_INSTANCE -> {
                val existing = residents.values.firstOrNull { it.sha256 == artifact.sha256 }
                    ?: return LoadResult(decision, null)
                existing.leases += 1
                LoadResult(decision, Lease(existing.modelId))
            }
            ModelAdmissionPolicy.Outcome.ALLOW_NEW_LOAD -> {
                val handle = backend.load(modelFile, artifact.role)
                val entry = Resident(
                    modelId = artifact.modelId,
                    sha256 = artifact.sha256,
                    residentBytes = artifact.estimatedResidentBytes,
                    handle = handle,
                    leases = 1,
                )
                residents[artifact.modelId] = entry
                LoadResult(decision, Lease(artifact.modelId))
            }
            ModelAdmissionPolicy.Outcome.EVICTION_REQUIRED,
            ModelAdmissionPolicy.Outcome.DENY,
            ModelAdmissionPolicy.Outcome.JOIN_EXISTING_LOAD -> LoadResult(decision, null)
        }
    }

    /** Caller must request explicit eviction and retry after observing success. */
    fun unload(modelId: String): Boolean = inferenceLock.withLock {
        lock.withLock {
            val item = residents[modelId] ?: return false
            if (item.leases != 0) return false
            item.handle.close()
            residents.remove(modelId)
            true
        }
    }

    fun residentModelIds(): List<String> = lock.withLock { residents.keys.sorted() }

    override fun close() = inferenceLock.withLock {
        lock.withLock {
            if (closed) return
            check(residents.values.none { it.leases > 0 }) {
                "Cannot close the model coordinator while inference leases are active"
            }
            residents.values.forEach { runCatching { it.handle.close() } }
            residents.clear()
            closed = true
        }
    }

    companion object {
        private const val MAX_INPUT_CHARS = 64_000
    }
}
