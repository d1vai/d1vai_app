package ai.d1v.android.screens

import androidx.compose.ui.test.*
import org.junit.Test

class FilesShots : Shots() {
    private fun files() = open("files", "demo-1", "Bloom Florist")
    private fun expand() {
        compose.onNodeWithText("app").performClick(); settle(200)
        compose.onNodeWithText("checkout").performClick(); settle(200)
        compose.onNodeWithText("lib").performClick(); settle(200)
    }
    private fun tree(look: Look, name: String) { look(look); files(); expand(); shot(name); assertNothingMissing() }
    @Test fun light() = tree(Look.Light, "files")
    @Test fun dark() = tree(Look.Dark, "files-dark")
    @Test fun chinese() = tree(Look.Chinese, "files-zh")
    @Test fun small() = tree(Look.Small, "files-ja-small")

    @Test fun search() {
        look(Look.Light); files()
        compose.onNodeWithContentDescription("Search files").performTextInput("slot"); settle()
        shot("files-search")
    }

    @Test fun tablet() {
        look(Look.Tablet); files(); shot("files-tablet-nothing")
        expand()
        compose.onNodeWithText("slots.ts").performClick(); settle(1200)
        shot("files-tablet")
        compose.onNodeWithContentDescription("Edit").performClick(); settle()
        compose.onNodeWithContentDescription("File contents").performTextInput("// changed\n"); settle()
        compose.onNodeWithText("CheckoutForm.tsx").performClick(); settle()
        compose.onNodeWithText("Discard your changes?").assertExists()
        shot("files-tablet-discard")
        assertNothingMissing()
    }

    private fun view(look: Look, path: String, name: String) { look(look); open("files/view", "demo-1", path); settle(900); shot(name); assertNothingMissing() }
    @Test fun code() = view(Look.Light, "lib/slots.ts", "file-code")
    @Test fun codeDark() = view(Look.Dark, "app/checkout/SlotPicker.tsx", "file-code-dark")
    @Test fun codeChinese() = view(Look.Chinese, "schema.sql", "file-sql-zh")
    @Test fun codeSmall() = view(Look.Small, "app/api/slots/route.ts", "file-code-ja-small")
    @Test fun image() = view(Look.Light, "public/logo.png", "file-image")

    @Test fun editAndSave() {
        look(Look.Light); open("files/view", "demo-1", "package.json"); settle(900)
        compose.onNodeWithContentDescription("Edit").performClick(); settle()
        compose.onNodeWithContentDescription("Save").assertIsNotEnabled()
        compose.onNodeWithContentDescription("File contents").performTextReplacement("{\n  \"name\": \"bloom\"\n}\n"); settle()
        shot("file-edit")
        compose.onNodeWithContentDescription("Save").performClick(); settle(1200)
        compose.onNodeWithContentDescription("Edit").assertExists()
        shot("file-saved")
        compose.onNodeWithContentDescription("More").performClick(); settle()
        shot("file-menu")
        assertNothingMissing()
    }

    @Test fun binary() {
        demo.on("GET", "/api/projects/storage/{id}/files/{p}") { """{"content":"","is_binary":true,"size":90000}""" }
        look(Look.Light); open("files/view", "demo-1", "app.zip"); settle(900); shot("file-binary")
    }

    @Test fun readOnly() {
        demo.on("GET", "/api/projects/storage/{id}/files/{p}") { """{"content":"id,name\n1,Peony\n2,Tulip\n","size":2400000}""" }
        look(Look.Light); open("files/view", "demo-1", "stock.csv"); settle(900); shot("file-read-only")
        compose.onNodeWithContentDescription("Edit").assertDoesNotExist()
    }

    @Test fun unreadable() {
        demo.on("GET", "/api/projects/storage/{id}/files/{p}") { "broken{" }
        look(Look.Light); open("files/view", "demo-1", "README.md"); settle(900); shot("file-failed")
    }

    @Test fun empty() {
        demo.on("GET", "/api/projects/storage/{id}/structure") { """{"name":"x","is_directory":true,"children":[]}""" }
        look(Look.Light); files(); shot("files-empty")
    }

    @Test fun failed() {
        demo.on("GET", "/api/projects/storage/{id}/structure") { "broken{" }
        look(Look.Dark); files(); shot("files-failed")
    }
}
