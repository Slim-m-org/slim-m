// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm.platform

/**
 * Who waits for which start of the call service. Android takes a start long before the service runs, so
 * each start carries a number and is answered once: by the service itself, or with false after [later]
 * runs what it was given. For the main thread only.
 */
class ServiceStartAnswers(private val later: (() -> Unit) -> Unit) {
    private val waiting = HashMap<Int, (Boolean) -> Unit>()
    private var last = 0

    /** Notes [answer] and returns the number its start carries; never 0, which stands for nobody waiting. */
    fun expect(answer: (Boolean) -> Unit): Int {
        val number = ++last
        waiting[number] = answer
        later { settle(number, false) }
        return number
    }

    fun settle(number: Int, ready: Boolean) {
        waiting.remove(number)?.invoke(ready)
    }
}
