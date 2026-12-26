package ai.d1v.android.data

import org.json.JSONObject

internal fun JSONObject.lenientLong(key: String): Long? = when (val v = opt(key)) {
    is Number -> v.toLong()
    is String -> v.trim().toLongOrNull() ?: v.trim().toDoubleOrNull()?.toLong()
    else -> null
}
internal fun JSONObject.lenientDouble(key: String): Double? = when (val v = opt(key)) {
    is Number -> v.toDouble()
    is String -> v.trim().toDoubleOrNull()
    else -> null
}?.takeIf { it.isFinite() }
internal fun JSONObject.lenientBool(key: String): Boolean? = when (val v = opt(key)) {
    is Boolean -> v
    is Number -> v.toInt() != 0
    is String -> v.toBooleanStrictOrNull()
    else -> null
}
private fun JSONObject.text(key: String) = string(key).orEmpty()

data class AccountUser(
    val id: String, val slug: String, val nickname: String, val email: String, val picture: String,
    val inviteCode: String, val referralCode: String,
    val companyName: String, val companyWebsite: String, val industry: String,
) {
    val displayName: String get() = slug.ifEmpty { email.ifEmpty { "#$id" } }
    val profileName: String get() = nickname.trim().ifEmpty { displayName }
    /** False while the account is not attached to anyone's invitation. */
    val hasReferralCode: Boolean get() = referralCode.trim().let { it.isNotEmpty() && it != "-" }

    companion object {
        fun parse(o: JSONObject) = AccountUser(
            o.text("id"), o.text("slug"), o.text("nickname"), o.text("email"), o.text("picture"),
            o.text("invite_code"), o.text("referral_code"),
            o.text("company_name"), o.text("company_website"), o.text("industry"),
        )
    }
}

/** The editable company fields. The server overwrites every field it receives. */
data class AccountCompany(val name: String = "", val website: String = "", val industry: String = "") {
    fun changes(from: AccountCompany): JSONObject = JSONObject().apply {
        if (name != from.name) put("company_name", name)
        if (website != from.website) put("company_website", website)
        if (industry != from.industry) put("industry", industry)
    }
}
val AccountUser.company get() = AccountCompany(companyName, companyWebsite, industry)

data class AccountApiKey(
    val id: Long, val name: String, val prefix: String, val createdAt: String, val lastUsedAt: String,
    val revoked: Boolean, val originApp: String,
) {
    companion object {
        fun parse(o: JSONObject): AccountApiKey? = o.lenientLong("id")?.let {
            AccountApiKey(it, o.text("name"), o.text("key_prefix"), o.text("created_at"), o.text("last_used_at"),
                o.text("revoked_at").isNotEmpty(), o.text("origin_app_name"))
        }
    }
}

/** Holds the only copy of a new secret; keep it in memory and never print it. */
class AccountNewKey(val secret: String, val name: String) {
    override fun toString() = "AccountNewKey($name)"
}

enum class AccountGitHubState { Connected, NeedsReconnect, NotConnected }

data class AccountGitHub(val configured: Boolean, val connected: Boolean, val tokenValid: Boolean, val login: String, val avatar: String) {
    val state: AccountGitHubState get() = when {
        connected && tokenValid -> AccountGitHubState.Connected
        connected -> AccountGitHubState.NeedsReconnect
        else -> AccountGitHubState.NotConnected
    }
    companion object {
        fun parse(o: JSONObject) = AccountGitHub(o.lenientBool("configured") ?: false, o.lenientBool("connected") ?: false,
            o.lenientBool("token_valid") ?: false, o.text("github_login"), o.text("github_avatar_url"))
    }
}
