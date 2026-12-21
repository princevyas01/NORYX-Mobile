package com.noryx.mobile.resource

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Debug
import android.os.PowerManager

class AndroidResourceTelemetry(context: Context) {
    private val appContext = context.applicationContext

    fun snapshot(): ModelAdmissionPolicy.DeviceTelemetry {
        val activityManager = appContext.getSystemService(ActivityManager::class.java)
            ?: error("ActivityManager unavailable")
        val memory = ActivityManager.MemoryInfo().also(activityManager::getMemoryInfo)
        val thermal = readThermalSeverity()
        return ModelAdmissionPolicy.DeviceTelemetry(
            apiLevel = Build.VERSION.SDK_INT,
            abi = Build.SUPPORTED_ABIS.firstOrNull().orEmpty(),
            totalRamBytes = memory.totalMem,
            availableRamBytes = memory.availMem,
            appPssBytes = Debug.getPss().toLong() * 1024L,
            thermal = thermal,
            lowMemory = memory.lowMemory,
        )
    }

    private fun readThermalSeverity(): ModelAdmissionPolicy.ThermalSeverity {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return ModelAdmissionPolicy.ThermalSeverity.UNKNOWN
        return runCatching {
            val manager = appContext.getSystemService(PowerManager::class.java)
            when (manager?.currentThermalStatus) {
                PowerManager.THERMAL_STATUS_NONE -> ModelAdmissionPolicy.ThermalSeverity.NONE
                PowerManager.THERMAL_STATUS_LIGHT -> ModelAdmissionPolicy.ThermalSeverity.LIGHT
                PowerManager.THERMAL_STATUS_MODERATE -> ModelAdmissionPolicy.ThermalSeverity.MODERATE
                PowerManager.THERMAL_STATUS_SEVERE -> ModelAdmissionPolicy.ThermalSeverity.SEVERE
                PowerManager.THERMAL_STATUS_CRITICAL -> ModelAdmissionPolicy.ThermalSeverity.CRITICAL
                PowerManager.THERMAL_STATUS_EMERGENCY -> ModelAdmissionPolicy.ThermalSeverity.EMERGENCY
                PowerManager.THERMAL_STATUS_SHUTDOWN -> ModelAdmissionPolicy.ThermalSeverity.SHUTDOWN
                else -> ModelAdmissionPolicy.ThermalSeverity.UNKNOWN
            }
        }.getOrDefault(ModelAdmissionPolicy.ThermalSeverity.UNKNOWN)
    }
}
