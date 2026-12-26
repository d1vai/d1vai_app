package ai.d1v.android.ui

import ai.d1v.android.R
import ai.d1v.android.data.ApiFailure
import java.io.IOException
import kotlinx.coroutines.CancellationException

internal fun failure(e: Exception): Int = when (e) {
    is CancellationException -> throw e
    is ApiFailure -> when (e.status) {
        401 -> R.string.ui_error_auth
        403 -> R.string.ui_error_access
        429 -> R.string.ui_error_throttle
        else -> R.string.ui_error_request
    }
    is IOException -> R.string.ui_error_network
    else -> R.string.ui_error_request
}
