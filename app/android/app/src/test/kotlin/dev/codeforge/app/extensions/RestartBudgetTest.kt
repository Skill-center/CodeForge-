package dev.codeforge.app.extensions

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RestartBudgetTest {
    @Test
    fun theBudgetAllowsItsMaximumInAWindowThenRefusesUntilTheWindowPasses() {
        var now = 0L
        val budget = RestartBudget(windowMs = 1_000, max = 2, clock = { now })

        assertTrue(budget.allow())
        assertTrue(budget.allow())
        assertFalse(budget.allow())
        assertEquals(2, budget.count())

        now = 999
        assertFalse(budget.allow())

        now = 1_000
        assertEquals(0, budget.count())
        assertTrue(budget.allow())
    }

    @Test
    fun aRefusedRestartIsNotRecorded() {
        var now = 0L
        val budget = RestartBudget(windowMs = 100, max = 1, clock = { now })
        assertTrue(budget.allow())
        assertFalse(budget.allow())
        assertFalse(budget.allow())
        now = 100
        assertTrue(budget.allow())
    }
}
