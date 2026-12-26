package ai.d1v.android.update

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

@RunWith(AndroidJUnit4::class)
class UpdateCenterTest {
    private lateinit var updates: Updates
    @Before fun clean() { updates = Updates(); updates.folder.deleteRecursively(); updates.prefs.edit().clear().commit() }
    private fun files() = updates.folder.listFiles().orEmpty().map { it.name }.toSet()

    @Test fun aNewerVersionDownloadsByItself() {
        val center = updates.center().apply { foreground() }
        assertEquals(UpdatePhase.Ready, center.phase)
        assertEquals(1193L, center.offer?.code)
        assertFalse(center.required)
        assertEquals(setOf("1193.apk"), files())
    }

    @Test fun theSameOrAnOlderOrNoVersionIsNotOffered() {
        listOf(feed(code = 1100), feed(code = 1099), null).forEach { body ->
            updates.prefs.edit().clear().commit()
            updates.source.body = body
            File(updates.folder.apply { mkdirs() }, "1.apk").writeText("old")
            val center = updates.center().apply { check() }
            assertNull(center.release)
            assertTrue(center.upToDate)
            assertTrue(files().isEmpty())
        }
        assertTrue(updates.source.downloads.isEmpty())
    }

    @Test fun asksAtMostEveryFourHoursUnlessTold() {
        val center = updates.center()
        center.foreground(); center.foreground()
        updates.time += 4 * 60 * 60 * 1000 - 1; center.foreground()
        assertEquals(1, updates.source.asked)
        updates.time += 1; center.foreground()
        assertEquals(2, updates.source.asked)
        center.check()
        assertEquals(3, updates.source.asked)
    }

    @Test fun aVerifiedFileIsReusedByTheNextProcess() {
        updates.center().foreground()
        updates.source.offline = true
        val next = updates.center()
        next.foreground()
        assertEquals(UpdatePhase.Ready, next.phase)
        assertEquals(1, updates.source.downloads.size)
    }

    @Test fun backgroundFailuresAreQuietAndAskedOnesAreSaid() {
        updates.source.offline = true
        val center = updates.center().apply { foreground() }
        assertFalse(center.checkFailed)
        center.foreground()
        assertEquals("Retried, as nothing answered", 2, updates.source.asked)
        center.check()
        assertTrue(center.checkFailed)
        assertFalse(center.upToDate)
    }

    @Test fun aWrongFileIsDeleted() {
        updates.source.bytes = "not the same".toByteArray()
        val center = updates.center().apply { foreground() }
        assertEquals(UpdatePhase.Failed, center.phase)
        assertNull(center.offer)
        assertTrue(files().isEmpty())
        // The same size, another hash.
        updates.source.bytes = APK.copyOf().also { it[0]++ }
        center.check()
        assertTrue(center.checkFailed)
        assertTrue(files().isEmpty())
    }

    @Test fun anotherSignerPackageOrVersionIsRejected() {
        val good = updates.packages.file!!
        listOf(good.copy(signers = setOf("theirs")), good.copy(signers = setOf("ours", "theirs")), good.copy(signers = emptySet()),
            good.copy(name = "evil.app"), good.copy(code = 1192), null).forEach { wrong ->
            updates.packages.file = wrong
            val center = updates.center().apply { check() }
            assertEquals("$wrong", UpdatePhase.Failed, center.phase)
            assertTrue(files().isEmpty())
        }
    }

    @Test fun theMirrorIsUsedWhenTheFirstPlaceFails() {
        val stored = "https://storage.d1v.ai/public/files/6f1b2c3d-1111-2222-3333-444455556666"
        val release = Release.parse(feed())
        updates.source.body = feed(apk = { put("url", stored).put("github", release.urls.first()) })
        val flaky = object : UpdateSource by updates.source {
            override suspend fun download(url: String, into: File, size: Long, progress: (Float) -> Unit) {
                if (url == stored) throw java.io.IOException("gone")
                updates.source.download(url, into, size, progress)
            }
        }
        val center = UpdateCenter(flaky, updates.folder, updates.packages, updates.prefs, kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.Dispatchers.Unconfined),
            "2.2.0", false, emptyMap(), { NOW }, kotlinx.coroutines.Dispatchers.Unconfined)
        center.foreground()
        assertEquals(UpdatePhase.Ready, center.phase)
    }

    @Test fun laterIsRememberedForThatVersionOnly() {
        val center = updates.center().apply { foreground() }
        center.putOff()
        assertNull(center.offer)
        val next = updates.center().apply { foreground() }
        assertNull(next.offer)
        assertEquals("Still ready in About", UpdatePhase.Ready, next.phase)
        updates.source.body = feed(code = 1194)
        updates.packages.file = updates.packages.file!!.copy(code = 1194)
        next.check()
        assertEquals(1194L, next.offer?.code)
    }

    @Test fun aRequiredVersionStillBlocksOffline() {
        updates.source.body = feed(required = 1150)
        assertTrue(updates.center().apply { foreground() }.required)
        updates.source.offline = true
        updates.folder.deleteRecursively()
        val next = updates.center()
        assertTrue("Known before any request", next.required)
        next.foreground()
        assertEquals(UpdatePhase.Failed, next.phase)
        updates.source.offline = false
        next.check()
        assertEquals(UpdatePhase.Ready, next.phase)
        assertNull("No Later for a required one", next.offer)
    }

    @Test fun theRequirementEndsWithTheUpdateOrWhenWithdrawn() {
        updates.source.body = feed(required = 1150)
        updates.center().foreground()
        updates.packages.own = updates.packages.own.copy(code = 1150)
        assertFalse(updates.center().required)
        updates.packages.own = updates.packages.own.copy(code = 1100)
        updates.source.body = null
        assertFalse(updates.center().apply { check() }.required)
        assertFalse(updates.center().required)
    }

    @Test fun anUntrustedFeedChangesNothing() {
        updates.source.body = feed(required = 1150)
        val center = updates.center().apply { foreground() }
        updates.source.body = feed { put("product", "other") }
        center.check()
        assertTrue(center.checkFailed)
        assertTrue(center.required)
        assertEquals(UpdatePhase.Ready, center.phase)
    }

    @Test fun installingChecksTheFileAgain() {
        val center = updates.center().apply { foreground() }
        center.install(allowed = true)
        assertEquals("1193.apk", center.installer?.name)
        center.installerOpened(true)
        assertNull(center.installer)
        File(updates.folder, "1193.apk").writeText("swapped")
        center.install(allowed = true)
        assertNull(center.installer)
        assertTrue(center.installFailed)
        assertEquals(UpdatePhase.Failed, center.phase)
        assertTrue(files().isEmpty())
    }

    @Test fun thePermissionRoundTripGoesOnByItself() {
        val center = updates.center().apply { foreground() }
        center.install(allowed = false)
        assertTrue(center.needsPermission)
        assertNull(center.installer)
        center.permissionResult(allowed = false)
        assertFalse(center.needsPermission)
        assertNull(center.installer)
        center.install(allowed = false)
        center.permissionResult(allowed = true)
        assertNotNull(center.installer)
    }

    @Test fun aFreshInstallOnlyRecordsTheVersion() {
        assertFalse(updates.center().whatsNewPending)
        val after = Updates(versionName = "2.3.0", updatedInPlace = true)
        assertTrue(after.center().whatsNewPending)
        after.center().sawWhatsNew()
        assertFalse(after.center().whatsNewPending)
    }

    @Test fun anUpdateFromBeforeVersionsWereRecordedShowsWhatsNew() {
        assertTrue(Updates(updatedInPlace = true).center().whatsNewPending)
    }
}
