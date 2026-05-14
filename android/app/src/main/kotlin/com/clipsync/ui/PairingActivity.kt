package com.clipsync.ui

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import com.clipsync.pairing.PairingStore
import com.clipsync.pairing.QRScannerActivity
import com.clipsync.service.ClipSyncForegroundService

class PairingActivity : ComponentActivity() {

    private val scanLauncher = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { res ->
        if (res.resultCode == Activity.RESULT_OK) {
            val raw = res.data?.getStringExtra(QRScannerActivity.EXTRA_RESULT)
            handleScanned(raw)
        } else {
            finish()
        }
    }

    private val cameraPermission = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) launchScanner() else {
            Toast.makeText(this, "Camera permission required", Toast.LENGTH_SHORT).show()
            finish()
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA)
            == PackageManager.PERMISSION_GRANTED
        ) {
            launchScanner()
        } else {
            cameraPermission.launch(Manifest.permission.CAMERA)
        }
    }

    private fun launchScanner() {
        scanLauncher.launch(Intent(this, QRScannerActivity::class.java))
    }

    private fun handleScanned(raw: String?) {
        val pairing = raw?.let { PairingStore.parseUri(it) }
        if (pairing == null) {
            Toast.makeText(this, "Invalid pairing code", Toast.LENGTH_LONG).show()
            finish()
            return
        }
        PairingStore(this).save(pairing)
        ClipSyncForegroundService.start(this)
        Toast.makeText(this, "Paired with ${pairing.peerName}", Toast.LENGTH_SHORT).show()
        finish()
    }
}
