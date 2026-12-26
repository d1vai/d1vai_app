package ai.d1v.android.screens

import androidx.compose.ui.test.*
import org.junit.Test

/** The changes each screen can make, tapped through against the demo. */
class ProjectDataFlowShots : Shots() {
    private fun tap(text: String, last: Boolean = false) {
        val nodes = compose.onAllNodesWithText(text)
        (if (last) nodes.onLast() else nodes.onFirst()).performClick()
        settle()
    }
    private fun shows(text: String) = compose.onAllNodesWithText(text).onFirst().assertExists()
    private fun gone(text: String) = compose.onAllNodesWithText(text).assertCountEquals(0)

    @Test fun editThenDeleteARow() {
        look(Look.Light); open("data/table", "demo-1", "public", "products")
        tap("Sunflower Dozen")
        compose.onNodeWithText("Sunflower Dozen").performTextReplacement("Sunflower Bunch"); settle()
        tap("Save changes")
        // Nothing is sent before the confirmation.
        tap("Cancel"); shows("Edit Row")
        tap("Save changes"); tap("Save changes", last = true)
        shows("Sunflower Bunch"); gone("Edit Row")
        compose.onNodeWithText("Sunflower Bunch").performTouchInput { longClick() }; settle()
        tap("Delete Row"); tap("Delete Row", last = true)
        gone("Sunflower Bunch"); shows("Rows 1–3")
        assertNothingMissing()
    }

    @Test fun addARow() {
        look(Look.Light); open("data/table", "demo-1", "public", "products")
        compose.onNodeWithContentDescription("Add Row").performClick(); settle()
        compose.onNodeWithContentDescription("name  ·  text").performTextInput("Tulips"); settle()
        compose.onNodeWithContentDescription("price  ·  numeric").performTextInput("twelve"); settle()
        tap("Add Row", last = true)
        shows("The value for “price” doesn't fit its type (numeric).")
        compose.onNodeWithContentDescription("price  ·  numeric").performTextReplacement("12.50"); settle()
        tap("Add Row", last = true); tap("Add Row", last = true)
        shows("Tulips"); shows("Rows 1–5")
        assertNothingMissing()
    }

    @Test fun deleteAFile() {
        look(Look.Light); open("data/storage", "demo-1")
        tap("care-guide.pdf"); tap("Delete File"); tap("Delete File", last = true)
        gone("care-guide.pdf"); shows("peony-bundle.jpg")
        assertNothingMissing()
    }

    @Test fun turnThingsOn() {
        look(Look.Light); open("data/database", "demo-2"); tap("Set Up Database"); shows("customers"); assertNothingMissing()
    }
    @Test fun turnStorageOn() {
        look(Look.Light); open("data/storage", "demo-2"); tap("Set Up Storage"); shows("Recent Files"); assertNothingMissing()
    }
    @Test fun turnPaymentsOn() {
        look(Look.Light); open("data/payments", "demo-2"); tap("Set Up Payments"); shows("Revenue (30 Days)"); assertNothingMissing()
    }
    @Test fun turnAnalyticsOn() {
        look(Look.Light); open("data/analytics", "demo-2"); tap("Turn On Analytics"); shows("Online Now"); assertNothingMissing()
    }
    @Test fun aFailedChangeSaysSoAndCanBeSentAgain() {
        demo.on("POST", "/api/projects/{id}/integrations/activate-database") { throw java.io.IOException("offline") }
        look(Look.Light); open("data/database", "demo-2"); tap("Set Up Database")
        shows("Could not connect. Check your connection and try again.")
        compose.onNodeWithText("Set Up Database").assertIsEnabled()
    }

    @Test fun switchBranchAndEnvironment() {
        look(Look.Light); open("data/repository", "demo-1")
        tap("dev"); tap("main", last = true)
        gone("Add gift message field to checkout"); shows("Fix total rounding for mixed bouquets")
        tap("Fix total rounding for mixed bouquets"); shows("4 files changed")
        assertNothingMissing()
    }
}
