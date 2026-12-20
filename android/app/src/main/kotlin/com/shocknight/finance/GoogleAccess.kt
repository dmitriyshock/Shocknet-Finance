package com.shocknight.finance

import android.accounts.Account
import android.accounts.AccountManager
import android.app.Activity
import android.content.Context
import androidx.activity.result.IntentSenderRequest
import androidx.activity.result.contract.ActivityResultContracts
import com.google.android.gms.auth.api.identity.AuthorizationRequest
import com.google.android.gms.auth.api.identity.AuthorizationResult
import com.google.android.gms.auth.api.identity.ClearTokenRequest
import com.google.android.gms.auth.api.identity.Identity
import com.google.android.gms.auth.api.identity.RevokeAccessRequest
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.Scope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Google Identity Services owns the session. A background engine never opens
 * an account chooser or a consent dialog. Access tokens live only in memory.
 */
internal class GoogleAccess(
    private val context: Context,
    private val activity: MainActivity? = null,
) {
    private companion object {
        const val gmail = "https://www.googleapis.com/auth/gmail.readonly"
        const val drive = "https://www.googleapis.com/auth/drive.appdata"
        const val google = "com.google"
    }

    private val client by lazy {
        if (activity != null) Identity.getAuthorizationClient(activity)
        else Identity.getAuthorizationClient(context)
    }

    private data class Pending(
        val result: MethodChannel.Result,
        val scope: String,
        val interactive: Boolean,
        var email: String? = null,
    )

    private var operation: Pending? = null

    private val accountPicker = activity?.registerForActivityResult(
        ActivityResultContracts.StartActivityForResult()
    ) { event ->
        val current = operation ?: return@registerForActivityResult
        val email = event.data?.getStringExtra(AccountManager.KEY_ACCOUNT_NAME)
        if (event.resultCode != Activity.RESULT_OK || email.isNullOrBlank() ||
            event.data?.getStringExtra(AccountManager.KEY_ACCOUNT_TYPE) != google) {
            fail(current, "cancel")
        } else {
            current.email = email
            authorize(current)
        }
    }

    private val consent = activity?.registerForActivityResult(
        ActivityResultContracts.StartIntentSenderForResult()
    ) { event ->
        val current = operation ?: return@registerForActivityResult
        if (event.resultCode != Activity.RESULT_OK || event.data == null) {
            fail(current, "cancel")
        } else {
            try {
                deliver(current, client.getAuthorizationResultFromIntent(event.data))
            } catch (e: Exception) {
                fail(current, reason(e))
            }
        }
    }

    private fun reason(error: Exception): String = when ((error as? ApiException)?.statusCode) {
        7, 14, 15 -> "network"
        10 -> "google_setup"
        16, 12501 -> "cancel"
        4, 6 -> "reauthorize"
        else -> "google_auth"
    }

    private fun fail(current: Pending, code: String) {
        if (operation !== current) return
        operation = null
        current.result.error(code, null, null)
    }

    private fun deliver(current: Pending, response: AuthorizationResult) {
        if (operation !== current) return
        val token = response.accessToken
        if (response.hasResolution() || token.isNullOrBlank() ||
            current.scope !in response.grantedScopes) {
            fail(current, "reauthorize")
            return
        }
        operation = null
        current.result.success(mapOf("email" to current.email, "token" to token))
    }

    private fun authorize(current: Pending) {
        try {
            val email = requireNotNull(current.email)
            require(email.length in 3..320 && email.contains('@'))
            val request = AuthorizationRequest.builder()
                .setAccount(Account(email, google))
                .setOptOutIncludingGrantedScopes(true)
                .setRequestedScopes(listOf(Scope(current.scope)))
                .build()
            client.authorize(request)
                .addOnSuccessListener { response ->
                    if (operation !== current) return@addOnSuccessListener
                    if (!response.hasResolution()) {
                        deliver(current, response)
                    } else if (!current.interactive || consent == null) {
                        fail(current, "reauthorize")
                    } else try {
                        consent.launch(IntentSenderRequest.Builder(requireNotNull(response.pendingIntent)).build())
                    } catch (e: Exception) {
                        fail(current, reason(e))
                    }
                }
                .addOnFailureListener { fail(current, reason(it)) }
                .addOnCanceledListener { fail(current, "cancel") }
        } catch (e: Exception) {
            fail(current, reason(e))
        }
    }

    fun attach(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.shocknight.finance/google").setMethodCallHandler { call, result ->
            if (operation != null) {
                result.error("busy", null, null)
                return@setMethodCallHandler
            }
            try {
                val scope = when (call.argument<String>("service")) {
                    "gmail" -> gmail
                    "drive" -> drive
                    else -> throw IllegalArgumentException()
                }
                val email = call.argument<String>("email")
                when (call.method) {
                    "grant" -> {
                        val interactive = activity != null && call.argument<Boolean>("interactive") == true
                        val current = Pending(result, scope, interactive, email)
                        operation = current
                        if (!email.isNullOrBlank()) {
                            authorize(current)
                        } else if (interactive && accountPicker != null) {
                            accountPicker.launch(AccountManager.newChooseAccountIntent(null, null,
                                arrayOf(google), null, null, null, null))
                        } else fail(current, "reauthorize")
                    }
                    "clear" -> {
                        val request = ClearTokenRequest.builder()
                            .setToken(requireNotNull(call.argument<String>("token"))).build()
                        client.clearToken(request)
                            .addOnSuccessListener { result.success(null) }
                            .addOnFailureListener { result.error(reason(it), null, null) }
                            .addOnCanceledListener { result.error("cancel", null, null) }
                    }
                    "revoke" -> {
                        require(activity != null)
                        // Google revokes all previously granted scopes for this account.
                        val request = RevokeAccessRequest.builder()
                            .setAccount(Account(requireNotNull(email), google))
                            .setScopes(listOf(Scope(scope))).build()
                        client.revokeAccess(request)
                            .addOnSuccessListener { result.success(null) }
                            .addOnFailureListener { result.error(reason(it), null, null) }
                            .addOnCanceledListener { result.error("cancel", null, null) }
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                operation = null
                result.error(reason(e), null, null)
            }
        }
    }
}
