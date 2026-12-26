package ai.d1v.android.remote

/**
 * The plan in an agent's reply while its session plans: the lines between `<proposed_plan>` and
 * `</proposed_plan>`, each tag on a line of its own. `before` and `after` are what the reply says
 * around it, empty when nothing.
 */
internal data class ProposedPlan(val before: String, val plan: String, val after: String) {
    companion object {
        private const val OPEN = "<proposed_plan>"
        private const val CLOSE = "</proposed_plan>"

        /** Null for a reply without a complete plan. */
        fun parse(text: String): ProposedPlan? {
            if (CLOSE !in text) return null
            val lines = text.split('\n')
            val last = lines.indexOfLast { it.trim() == CLOSE }
            if (last < 0) return null
            val first = lines.subList(0, last).indexOfFirst { it.trim() == OPEN }
            if (first < 0) return null
            fun joined(from: Int, to: Int) = lines.subList(from, to).joinToString("\n").trim()
            val plan = joined(first + 1, last).ifEmpty { return null }
            return ProposedPlan(joined(0, first), plan, joined(last + 1, lines.size))
        }

        /** The text without the tag lines, also while the plan is still being written. */
        fun plain(text: String): String =
            if ("proposed_plan>" !in text) text
            else text.split('\n').filterNot { it.trim() == OPEN || it.trim() == CLOSE }.joinToString("\n")
    }
}

/** The plan this row proposes; a subagent's text is never one. */
internal val Entry.proposedPlan: ProposedPlan?
    get() = if (kind == Kind.ASSISTANT && agent == "main") ProposedPlan.parse(text) else null

/** The row with the plan that waits for the user's answer: nothing was said to the agent since. */
internal fun openPlanSeq(rows: Collection<Entry>): Long? {
    for (row in rows.reversed()) {
        if (row.agent != "main") continue
        if (row.said) return null
        if (row.proposedPlan != null) return row.seq
    }
    return null
}

/** The permission mode an approved plan is carried out with: a session that may only read asks from then on. */
internal fun presetAfterPlan(preset: String) = if (preset == "read_only") "ask" else preset
