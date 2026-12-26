package ai.d1v.android.terminal

import ai.d1v.android.data.ProjectsCatalog
import ai.d1v.android.demo.Demo
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test

class TerminalPickerTest {
    @Test fun archivedProjectsAreNotOffered() = runBlocking {
        val demo = Demo().apply {
            on("GET", "/api/projects") { """{"projects":[{"id":"a","project_name":"Atlas","status":"active"},{"id":"b","status":"Archived"},{"id":"c"}]}""" }
        }
        val projects = terminalProjects(ProjectsCatalog(demo.client()).projects(null))
        assertEquals(listOf("Atlas", "c"), projects.map { it.name })
    }
}
