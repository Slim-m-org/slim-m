// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
package top.npcserver.slimm

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test
import top.npcserver.slimm.platform.ServiceStartAnswers

class ServiceStartAnswersTest {
    private val deadlines = mutableListOf<() -> Unit>()
    private val answers = ServiceStartAnswers { deadlines += it }
    private val heard = mutableListOf<String>()

    @Test
    fun aStartIsAnsweredOnlyOnceTheServiceRuns() {
        val number = answers.expect { heard += "first $it" }
        assertNotEquals(0, number)
        assertEquals(emptyList<String>(), heard)
        answers.settle(number, true)
        assertEquals(listOf("first true"), heard)
    }

    @Test
    fun aStartThatNeverRunsIsAnsweredAtTheDeadline() {
        answers.expect { heard += "first $it" }
        deadlines.single()()
        assertEquals(listOf("first false"), heard)
    }

    @Test
    fun aLateServiceOrDeadlineAnswersNobodyTwice() {
        val first = answers.expect { heard += "first $it" }
        val second = answers.expect { heard += "second $it" }
        deadlines[0]()
        answers.settle(first, true)
        answers.settle(second, true)
        deadlines[1]()
        assertEquals(listOf("first false", "second true"), heard)
    }

    @Test
    fun aStartNobodyWaitsForIsIgnored() {
        answers.expect { heard += "first $it" }
        answers.settle(0, true)
        assertEquals(emptyList<String>(), heard)
    }
}
