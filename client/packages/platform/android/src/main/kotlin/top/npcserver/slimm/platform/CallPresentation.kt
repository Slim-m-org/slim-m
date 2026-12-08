// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm.platform

/**
 * What the ongoing-call notification shows: the call as Dart last described it.
 *
 * Held in memory only. The service reads it each time it draws, so a repeat or a late update
 * never has to restart the foreground service.
 */
object CallPresentation {
    @Volatile
    private var current: Snapshot? = null

    data class Snapshot(
        val title: String,
        val startedAtMs: Long?,
        val muted: Boolean,
        val speakerOn: Boolean,
        val canSpeaker: Boolean,
        val canLeave: Boolean,
    )

    fun snapshot(): Snapshot? = current

    fun set(args: Map<*, *>) {
        current = Snapshot(
            title = (args["title"] as? String).orEmpty(),
            startedAtMs = (args["startedAtMs"] as? Number)?.toLong(),
            muted = args["muted"] as? Boolean ?: false,
            speakerOn = args["speakerOn"] as? Boolean ?: false,
            canSpeaker = args["canSpeaker"] as? Boolean ?: false,
            canLeave = args["canLeave"] as? Boolean ?: true,
        )
    }

    fun clear() {
        current = null
    }
}
