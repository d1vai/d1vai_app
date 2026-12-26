package ai.d1v.android.terminal

import ai.d1v.android.data.Project
import ai.d1v.android.demo.Demo
import ai.d1v.android.demo.terminalDemo
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class TerminalPickerTest {
    @Test fun archivedProjectsAreNotOffered() {
        val projects = listOf(
            Project("a", "Atlas", "", "active"),
            Project("b", "Old", "", "Archived"),
            Project("c", "Notes", "", ""),
        )
        assertEquals(listOf("a", "c"), terminalProjects(projects).map { it.id })
    }

    @Test fun projectListParsesTheBackendShape() = runBlocking {
        val client = Demo().apply { terminalDemo() }.client()
        val projects = client.projects(null)
        assertEquals(listOf("demo-1", "demo-2", "demo-3", "demo-4"), projects.map { it.id })
        assertEquals("Bloom Florist", projects.first().name)
        assertEquals("Online shop for a neighborhood florist with same-day delivery slots.", projects.first().summary)
        assertEquals(listOf("demo-1", "demo-2", "demo-3"), terminalProjects(projects).map { it.id })
    }

    @Test fun missingNameFallsBackToTheIdAndMissingStatusStaysVisible() = runBlocking {
        val demo = Demo().apply { on("GET", "/api/projects") { """{"projects":[{"id":"p9"}]}""" } }
        val projects = demo.client().projects(null)
        assertEquals("p9", projects.single().name)
        assertEquals("", projects.single().summary)
        assertEquals(listOf("p9"), terminalProjects(projects).map { it.id })
    }
}
