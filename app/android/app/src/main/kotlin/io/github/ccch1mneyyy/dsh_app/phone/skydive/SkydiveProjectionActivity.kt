package io.github.ccch1mneyyy.dsh_app.phone.skydive

import android.app.Activity
import android.content.Intent
import android.media.projection.MediaProjectionConfig
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle

/**
 * Single-use transparent Activity that requests Android MediaProjection consent for Skydive
 * main-screen capture (`main_privileged` and `main_a11y`) and forwards the consent token
 * directly to [SkydiveProjectionService]. The consent Intent is never persisted.
 */
class SkydiveProjectionActivity : Activity() {
    private var requestId = 0L
    private var width = 480
    private var height = 1056
    private var fps = 20
    private var bitrate = 2_500_000
    private var withMicrophone = false
    private var requested = false
    private var handedOff = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        requestId = intent.getLongExtra(EXTRA_REQUEST_ID, 0L)
        width = intent.getIntExtra(EXTRA_WIDTH, 480)
        height = intent.getIntExtra(EXTRA_HEIGHT, 1056)
        fps = intent.getIntExtra(EXTRA_FPS, 20)
        bitrate = intent.getIntExtra(EXTRA_BITRATE, 2_500_000)
        withMicrophone = intent.getBooleanExtra(EXTRA_WITH_MICROPHONE, false)
        requested = savedInstanceState?.getBoolean(STATE_REQUESTED) == true

        if (!SkydiveProjectionService.isPendingRequest(requestId)) {
            finish()
            return
        }
        if (requested) return
        requested = true
        try {
            val manager = getSystemService(MediaProjectionManager::class.java)
            val consent = if (Build.VERSION.SDK_INT >= 34) {
                manager.createScreenCaptureIntent(MediaProjectionConfig.createConfigForDefaultDisplay())
            } else {
                manager.createScreenCaptureIntent()
            }
            @Suppress("DEPRECATION")
            startActivityForResult(consent, REQUEST_CODE)
        } catch (_: Exception) {
            SkydiveProjectionService.onConsentFailed(requestId, "projection_intent_failed")
            finish()
        }
    }

    override fun onSaveInstanceState(outState: Bundle) {
        outState.putBoolean(STATE_REQUESTED, requested)
        super.onSaveInstanceState(outState)
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_CODE || handedOff) return
        if (resultCode != RESULT_OK || data == null || !SkydiveProjectionService.isPendingRequest(requestId)) {
            SkydiveProjectionService.onConsentFailed(requestId, "projection_denied")
            finish()
            return
        }
        try {
            val serviceIntent = Intent(this, SkydiveProjectionService::class.java)
                .putExtra(EXTRA_REQUEST_ID, requestId)
                .putExtra(EXTRA_RESULT_CODE, resultCode)
                .putExtra(EXTRA_RESULT_DATA, data)
                .putExtra(EXTRA_WIDTH, width)
                .putExtra(EXTRA_HEIGHT, height)
                .putExtra(EXTRA_FPS, fps)
                .putExtra(EXTRA_BITRATE, bitrate)
                .putExtra(EXTRA_WITH_MICROPHONE, withMicrophone)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                startForegroundService(serviceIntent)
            } else {
                startService(serviceIntent)
            }
            handedOff = true
        } catch (_: Exception) {
            SkydiveProjectionService.onConsentFailed(requestId, "projection_service_failed")
        }
        finish()
    }

    override fun onDestroy() {
        if (isFinishing && !handedOff) {
            SkydiveProjectionService.onConsentFailed(requestId, "projection_cancelled")
        }
        super.onDestroy()
    }

    companion object {
        private const val REQUEST_CODE = 1
        private const val STATE_REQUESTED = "requested"

        const val EXTRA_REQUEST_ID = "request_id"
        const val EXTRA_RESULT_CODE = "result_code"
        const val EXTRA_RESULT_DATA = "result_data"
        const val EXTRA_WIDTH = "width"
        const val EXTRA_HEIGHT = "height"
        const val EXTRA_FPS = "fps"
        const val EXTRA_BITRATE = "bitrate"
        const val EXTRA_WITH_MICROPHONE = "with_microphone"
    }
}
