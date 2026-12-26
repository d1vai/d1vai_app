package ai.d1v.android.ui

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Build
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.*
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import ai.d1v.android.R
import ai.d1v.android.data.AccountCompany
import ai.d1v.android.data.AccountUser
import ai.d1v.android.data.BillingPlan
import ai.d1v.android.data.company
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import kotlin.math.roundToInt

private const val AVATAR_SIZE = 768
internal const val PASSWORD_MINIMUM = 8
/** Typed to delete the account. Not translated, so it reads the same in every language. */
internal const val DELETE_WORD = "DELETE"

internal fun emailLooksValid(email: String) = email.trim().let { '@' in it && '.' in it.substringAfter('@') && ' ' !in it }
internal fun passwordValid(password: String, again: String) = password.length >= PASSWORD_MINIMUM && password == again
internal fun canDeleteAccount(codeSent: Boolean, code: String, word: String) =
    codeSent && code.trim().length >= 4 && word.trim().equals(DELETE_WORD, ignoreCase = true)

/** Scales a picked photo down and re-encodes it as JPEG. Null when it cannot be read. */
private fun avatarJpeg(context: Context, uri: Uri): ByteArray? = runCatching {
    val source = if (Build.VERSION.SDK_INT >= 28) ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val scale = minOf(1f, AVATAR_SIZE.toFloat() / maxOf(info.size.width, info.size.height))
        decoder.setTargetSize((info.size.width * scale).roundToInt().coerceAtLeast(1), (info.size.height * scale).roundToInt().coerceAtLeast(1))
    } else {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        var sample = 1
        while (maxOf(bounds.outWidth, bounds.outHeight) / sample > AVATAR_SIZE * 2) sample *= 2
        val decoded = context.contentResolver.openInputStream(uri)!!.use {
            BitmapFactory.decodeStream(it, null, BitmapFactory.Options().apply { inSampleSize = sample })!!
        }
        val scale = minOf(1f, AVATAR_SIZE.toFloat() / maxOf(decoded.width, decoded.height))
        Bitmap.createScaledBitmap(decoded, (decoded.width * scale).roundToInt().coerceAtLeast(1), (decoded.height * scale).roundToInt().coerceAtLeast(1), true)
    }
    // JPEG has no transparency: put the picture on white.
    val flat = Bitmap.createBitmap(source.width, source.height, Bitmap.Config.ARGB_8888)
    Canvas(flat).apply { drawColor(android.graphics.Color.WHITE); drawBitmap(source, 0f, 0f, null) }
    ByteArrayOutputStream().also { flat.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
}.getOrNull()

private enum class ProfileSheet { Email, Password }

@Composable internal fun ProfileScreen() {
    val shell = LocalShell.current
    val service = accountService()
    val context = LocalContext.current
    val data = rememberLoadable("user") { service.user() }
    val save = rememberAccountAction("save")
    val photo = rememberAccountAction("photo")
    var sheet by rememberKept("sheet") { mutableStateOf<ProfileSheet?>(null) }
    var name by rememberSaveable { mutableStateOf<String?>(null) }
    var website by rememberSaveable { mutableStateOf<String?>(null) }
    var industry by rememberSaveable { mutableStateOf<String?>(null) }
    val saved = stringResource(R.string.account_saved)
    var unreadable by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(PickVisualMedia()) { uri ->
        if (uri != null) photo.run {
            unreadable = false
            val jpeg = withContext(Dispatchers.IO) { avatarJpeg(context.applicationContext, uri) }
            if (jpeg == null) unreadable = true
            else {
                val url = service.setPicture(jpeg)
                data.value = data.value?.copy(picture = url)
                shell.nav.changed()
            }
        }
    }
    Page(stringResource(R.string.account_profile), { shell.nav.pop() }) {
        Refreshable(data) { user ->
            val draft = AccountCompany(name ?: user.companyName, website ?: user.companyWebsite, industry ?: user.industry)
            val changed = draft != user.company
            AccountColumn {
                Identity(user, photo.busy) { picker.launch(PickVisualMediaRequest(PickVisualMedia.ImageOnly)) }
                photo.problem?.let { Banner(it.message(), Tone.Danger) }
                if (unreadable) Banner(stringResource(R.string.account_photo_unreadable), Tone.Danger)
                val hasEmail = user.email.isNotEmpty()
                Section(stringResource(R.string.account_signin_section),
                    stringResource(if (hasEmail) R.string.account_password_hint else R.string.account_add_email_for_password)) {
                    Card {
                        ListRow(stringResource(R.string.account_email), subtitle = user.email.ifEmpty { "—" }, subtitleLines = 1, icon = Icons.Outlined.Email,
                            value = null)
                        RowDivider(IconRowInset)
                        ListRow(stringResource(if (hasEmail) R.string.account_change_email else R.string.account_add_email),
                            icon = Icons.Outlined.AlternateEmail) { sheet = ProfileSheet.Email }
                        RowDivider(IconRowInset)
                        ListRow(stringResource(R.string.account_set_password), icon = Icons.Outlined.Lock, enabled = hasEmail) { sheet = ProfileSheet.Password }
                    }
                }
                Section(stringResource(R.string.account_company)) {
                    Card {
                        Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                            Field(draft.name, { name = it }, stringResource(R.string.account_company_name), enabled = !save.busy,
                                keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Words))
                            Field(draft.website, { website = it }, stringResource(R.string.account_website), enabled = !save.busy,
                                keyboard = KeyboardOptions(keyboardType = KeyboardType.Uri, autoCorrectEnabled = false))
                            Field(draft.industry, { industry = it }, stringResource(R.string.account_industry), enabled = !save.busy)
                        }
                    }
                    save.problem?.let { Banner(it.message(), Tone.Danger) }
                    PrimaryButton(stringResource(R.string.ui_save), enabled = changed, busy = save.busy) {
                        save.run {
                            service.saveCompany(user.company, draft)
                            data.value = data.value?.copy(companyName = draft.name, companyWebsite = draft.website, industry = draft.industry)
                            name = null; website = null; industry = null
                            shell.say(saved)
                        }
                    }
                }
                Section(footer = stringResource(R.string.account_delete_footer)) {
                    Spacer(Modifier.height(Space.s))
                    Card { ListRow(stringResource(R.string.account_delete_row), danger = true) { shell.nav.push("account/delete") } }
                }
            }
        }
    }
    val user = data.value ?: return
    when (sheet) {
        ProfileSheet.Email -> EmailSheet(user.email.isNotEmpty(), { sheet = null }) { email ->
            data.value = data.value?.copy(email = email)
            shell.nav.changed()
            sheet = null
            shell.say(saved)
        }
        ProfileSheet.Password -> PasswordSheet { sheet = null }
        null -> Unit
    }
}

@Composable private fun Identity(user: AccountUser, busy: Boolean, change: () -> Unit) {
    Card {
        Row(Modifier.fillMaxWidth().padding(Space.l), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
            Box(contentAlignment = Alignment.Center) {
                Avatar(user.picture, user.profileName, 72.dp)
                if (busy) CircularProgressIndicator(Modifier.size(72.dp), strokeWidth = 3.dp)
            }
            Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
                Text(user.profileName, style = MaterialTheme.typography.titleMedium)
                SmallButton(stringResource(R.string.account_change_photo), busy = busy, icon = Icons.Outlined.PhotoCamera, onClick = change)
            }
        }
    }
}

@Composable private fun SheetBody(content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(start = Space.xl, end = Space.xl, bottom = Space.xxl), verticalArrangement = Arrangement.spacedBy(Space.m), content = content)

@Composable private fun EmailSheet(hasEmail: Boolean, close: () -> Unit, done: (String) -> Unit) {
    val service = accountService()
    val action = rememberAccountAction("email")
    var email by rememberSaveable { mutableStateOf("") }
    var code by remember { mutableStateOf("") }
    var sentTo by rememberSaveable { mutableStateOf<String?>(null) }
    Sheet(stringResource(if (hasEmail) R.string.account_change_email_title else R.string.account_add_email_title),
        { action.problem = null; close() }, dismissible = !action.busy) {
        SheetBody {
            val target = sentTo
            Field(email, { email = it }, stringResource(R.string.account_new_email), enabled = target == null && !action.busy,
                hint = target?.let { stringResource(R.string.account_code_sent, it) },
                keyboard = KeyboardOptions(keyboardType = KeyboardType.Email, autoCorrectEnabled = false))
            if (target != null) Field(code, { code = it }, stringResource(R.string.account_code), enabled = !action.busy,
                keyboard = KeyboardOptions(keyboardType = KeyboardType.Number))
            action.problem?.let { Banner(it.message(), Tone.Danger) }
            if (target == null) PrimaryButton(stringResource(R.string.account_send_code), enabled = emailLooksValid(email), busy = action.busy) {
                val address = email.trim()
                action.run { service.sendEmailCode(address, hasEmail); sentTo = address }
            } else {
                PrimaryButton(stringResource(R.string.account_confirm), enabled = code.trim().length >= 4, busy = action.busy) {
                    action.run { service.confirmEmail(target, code.trim(), hasEmail); done(target) }
                }
                SecondaryButton(stringResource(R.string.account_other_address), enabled = !action.busy) { sentTo = null; code = ""; action.problem = null }
            }
        }
    }
}

@Composable private fun PasswordSheet(close: () -> Unit) {
    val shell = LocalShell.current
    val service = accountService()
    val action = rememberAccountAction("password")
    var password by remember { mutableStateOf("") }
    var again by remember { mutableStateOf("") }
    val done = stringResource(R.string.account_password_saved)
    Sheet(stringResource(R.string.account_set_password_title), { action.problem = null; close() }, dismissible = !action.busy) {
        SheetBody {
            val keyboard = KeyboardOptions(keyboardType = KeyboardType.Password, autoCorrectEnabled = false)
            Field(password, { password = it }, stringResource(R.string.account_new_password), enabled = !action.busy,
                keyboard = keyboard, visual = PasswordVisualTransformation())
            Field(again, { again = it }, stringResource(R.string.account_confirm_password), enabled = !action.busy,
                keyboard = keyboard, visual = PasswordVisualTransformation(),
                hint = stringResource(R.string.account_password_min, PASSWORD_MINIMUM),
                error = if (again.isNotEmpty() && password != again) stringResource(R.string.account_password_mismatch) else null)
            action.problem?.let { Banner(it.message(), Tone.Danger) }
            PrimaryButton(stringResource(R.string.ui_save), enabled = passwordValid(password, again), busy = action.busy) {
                action.run { service.setPassword(password); shell.say(done); close() }
            }
        }
    }
}

// ---- Deleting the account ------------------------------------------------------------------

/** An emailed code, a typed word, then one more question. */
@Composable internal fun DeleteAccountScreen() {
    val shell = LocalShell.current
    val service = accountService()
    val billing = billingService()
    val data = rememberLoadable("user") { service.user() }
    val plan = rememberLoadable("plan") { billing.membership() }
    val send = rememberAccountAction("send")
    val delete = rememberAccountAction("delete")
    var codeSent by rememberSaveable { mutableStateOf(false) }
    var code by remember { mutableStateOf("") }
    var word by remember { mutableStateOf("") }
    var asking by rememberKept("asking") { mutableStateOf(false) }
    val busy = send.busy || delete.busy
    BackHandler(delete.busy) {}
    Page(stringResource(R.string.account_delete_title), { if (!delete.busy) shell.nav.pop() }) {
        Refreshable(data) { user ->
            AccountColumn {
                Banner(stringResource(R.string.account_delete_warning), Tone.Danger, icon = Icons.Rounded.WarningAmber)
                val current = plan.value
                if (current != null && current.plan != BillingPlan.Free && current.source == "subscription")
                    Banner(stringResource(R.string.account_delete_subscription), Tone.Warning, icon = Icons.Outlined.CreditCard)
                if (user.email.isEmpty()) {
                    Footnote(stringResource(R.string.account_delete_needs_email))
                } else {
                    Section(footer = if (codeSent) stringResource(R.string.account_code_sent, user.email) else null) {
                        SecondaryButton(stringResource(if (codeSent) R.string.account_delete_new_code else R.string.account_delete_email_code),
                            enabled = !busy, busy = send.busy, icon = Icons.Outlined.Email) {
                            send.run { service.sendDeleteCode(); codeSent = true }
                        }
                    }
                    send.problem?.let { Banner(it.message(), Tone.Danger) }
                    if (codeSent) {
                        Card {
                            Column(Modifier.padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.m)) {
                                Field(code, { code = it }, stringResource(R.string.account_delete_code), enabled = !busy,
                                    keyboard = KeyboardOptions(keyboardType = KeyboardType.Number))
                                Field(word, { word = it }, stringResource(R.string.account_delete_type, DELETE_WORD), placeholder = DELETE_WORD,
                                    enabled = !busy, keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrectEnabled = false))
                            }
                        }
                        delete.problem?.let { Banner(it.message(), Tone.Danger) }
                        PrimaryButton(stringResource(R.string.account_delete_permanently), danger = true,
                            enabled = !send.busy && canDeleteAccount(codeSent, code, word), busy = delete.busy) { asking = true }
                    }
                }
            }
        }
    }
    if (asking) Confirm(stringResource(R.string.account_delete_ask), stringResource(R.string.account_delete_ask_message),
        stringResource(R.string.account_delete_action), danger = true, close = { asking = false }) {
        asking = false
        delete.run {
            service.deleteAccount(code.trim())
            shell.signOut()
        }
    }
}
