package ai.d1v.android.data

import org.json.JSONObject

/** Editable fields from Apple's UserProfile (excludes avatar and security settings). */
data class EditableProfile(
    val companyName: String = "",
    val companyWebsite: String = "",
    val industry: String = "",
    /** Keep this opaque ownership fingerprint when copy() is used for draft changes. */
    val accountKey: String? = null,
)

/** Numeric server facts; missing values are unknown, never free/zero/unlimited by assumption. */
data class PlanUsage(
    val plan: String?,
    val projects: Long?,
    val maxProjects: Long?,
    val workspaceSeconds: Long?,
    val workspaceSecondsPerMonth: Long?,
    val workspaceUnlimited: Boolean,
    val workspaceProfile: String?,
    val workspaceStorageGib: Long?,
    val periodStart: String?,
    val periodEnd: String?,
    val enforced: Boolean?,
)

interface AccountProfileApi {
    suspend fun profile(): EditableProfile
    suspend fun updateProfile(before: EditableProfile, after: EditableProfile)
    suspend fun usage(): PlanUsage?
}

internal object AccountProfileWire {
    fun profile(obj: JSONObject, owner: String): EditableProfile =
        EditableProfile(obj.string("company_name").orEmpty(), obj.string("company_website").orEmpty(),
            obj.string("industry").orEmpty(), owner)

    /** The server overwrites every supplied field. No unrelated fields or credentials are sent. */
    fun changes(before: EditableProfile, after: EditableProfile): JSONObject = JSONObject().apply {
        if (before.companyName != after.companyName) put("company_name", after.companyName)
        if (before.companyWebsite != after.companyWebsite) put("company_website", after.companyWebsite)
        if (before.industry != after.industry) put("industry", after.industry)
    }

    fun usage(obj: JSONObject): PlanUsage? {
        val limits = obj.optJSONObject("limits")
        val usage = obj.optJSONObject("usage")
        if (limits == null && usage == null) return null
        val secondsKey = "workspace_seconds_per_month"
        return PlanUsage(
            plan = obj.string("plan"),
            projects = usage?.count("projects"),
            maxProjects = limits?.count("max_projects"),
            workspaceSeconds = usage?.count("workspace_seconds"),
            workspaceSecondsPerMonth = limits?.count(secondsKey),
            // Apple's Membership documents null as unlimited. A missing or invalid limit is unknown.
            workspaceUnlimited = limits?.has(secondsKey) == true && limits.isNull(secondsKey),
            workspaceProfile = limits?.string("workspace_profile"),
            workspaceStorageGib = limits?.count("workspace_storage_gib"),
            periodStart = usage?.string("period_start"),
            periodEnd = usage?.string("period_end"),
            enforced = when (val value = obj.opt("enforced")) {
                is Boolean -> value
                is String -> value.toBooleanStrictOrNull()
                else -> null
            },
        )
    }

    private fun JSONObject.count(key: String): Long? =
        opt(key)?.takeIf { it is String || it is Number }?.toString()?.toLongOrNull()?.takeIf { it >= 0 }
}
