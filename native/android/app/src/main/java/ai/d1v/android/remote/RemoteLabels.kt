package ai.d1v.android.remote

import ai.d1v.android.R
import androidx.compose.runtime.Composable
import androidx.compose.ui.res.stringResource

/** Only application-owned labels are localized; host-provided messages, folders and source stay intact. */
@Composable
internal fun tr(label: String): String {
    val resource = when (label) {
        "Sign in to see your computers." -> R.string.remote_sign_in
        "Back" -> R.string.remote_back
        "Computers" -> R.string.remote_computers
        "Reconnect" -> R.string.remote_reconnect
        "Refresh computers" -> R.string.remote_refresh
        "Online" -> R.string.remote_online
        "Offline" -> R.string.remote_offline
        "Connect" -> R.string.remote_connect
        "Compare the numbers on both devices. Approve on the computer only if they match." -> R.string.remote_code_help
        "Cancel pairing" -> R.string.remote_cancel_pair
        "Find a session" -> R.string.remote_find
        "New" -> R.string.remote_new
        "No sessions yet. Start one on this computer to make its project available here." -> R.string.remote_none
        "Untitled session" -> R.string.remote_untitled
        "New remote session" -> R.string.remote_new_session
        "Choose an existing project folder. The computer will ask before making changes." -> R.string.remote_choose_folder
        "Title (optional)" -> R.string.remote_title
        "Create" -> R.string.remote_create
        "Cancel" -> R.string.remote_cancel
        "This action must be reviewed on the computer." -> R.string.remote_local_only
        "Reject" -> R.string.remote_reject
        "Allow" -> R.string.remote_allow
        "Always allow" -> R.string.remote_always
        "Allow this rule for future requests?" -> R.string.remote_always_check
        "Review this request" -> R.string.remote_review
        "Confirm" -> R.string.remote_confirm
        "View only. Change access on the computer." -> R.string.remote_view_help
        "This session needs Full Control." -> R.string.remote_full_needed
        "Message this session" -> R.string.remote_compose
        "Send" -> R.string.remote_send
        "Interrupt" -> R.string.remote_interrupt
        "Model" -> R.string.remote_model
        "Permission mode" -> R.string.remote_modes
        "Choose model" -> R.string.remote_choose_model
        "Reasoning effort" -> R.string.remote_effort
        "Enable Bypass Permissions?" -> R.string.remote_full_confirm
        "Device lock required" -> R.string.remote_lock
        "Read Only" -> R.string.remote_readonly
        "Ask" -> R.string.remote_ask
        "Accept Edits" -> R.string.remote_edits
        "Bypass Permissions" -> R.string.remote_bypass
        "Confirm device owner" -> R.string.remote_auth_title
        "Enable Bypass Permissions on the paired computer." -> R.string.remote_auth_prompt
        "This session may edit files and run commands on your paired computer without asking. Enable only for the current session." -> R.string.remote_full_warning
        "Set a PIN, pattern or password before using this mode. Nothing has changed." -> R.string.remote_set_pin
        "Enable for this session" -> R.string.remote_enable
        "Loading computers…" -> R.string.remote_loading
        "No computers. Enable Cloud Computer on your desktop." -> R.string.remote_no_hosts
        "Choose a computer." -> R.string.remote_choose
        "Computers unavailable" -> R.string.remote_unavailable
        "Paused" -> R.string.remote_paused
        "Connecting…" -> R.string.remote_connecting
        "Reconnecting…" -> R.string.remote_reconnecting
        "Waiting for confirmation on the computer…" -> R.string.remote_waiting
        "Opening encrypted connection…" -> R.string.remote_opening
        "Connected" -> R.string.remote_connected
        "Disconnected" -> R.string.remote_disconnected
        "Your sign-in expired. Sign in again." -> R.string.remote_e_login
        "Computer access was removed. Pair again." -> R.string.remote_e_removed
        "The computer is offline." -> R.string.remote_e_offline
        "The computer's identity could not be verified." -> R.string.remote_e_key
        "Another connection replaced this device." -> R.string.remote_e_replaced
        "Update D1V on both devices." -> R.string.remote_e_update
        "The computer declined the request or the code expired." -> R.string.remote_e_declined
        "The secure remote connection could not be verified." -> R.string.remote_e_crypto
        "Unlock this device to access its pairing key." -> R.string.remote_e_unlock
        "The remote connection could not be established." -> R.string.remote_e_failed
        "view" -> R.string.remote_grant_view
        "control" -> R.string.remote_grant_control
        "full" -> R.string.remote_grant_full
        "Message" -> R.string.remote_message
        "Assistant" -> R.string.remote_assistant
        "Tool" -> R.string.remote_tool
        "Result" -> R.string.remote_result
        "Turn" -> R.string.remote_turn
        "Error" -> R.string.remote_error
        "read_only" -> R.string.remote_perm_read_only
        "ask" -> R.string.remote_perm_ask
        "accept_edits" -> R.string.remote_perm_accept_edits
        "full_access" -> R.string.remote_perm_full_access
        "running" -> R.string.remote_state_running
        "waiting" -> R.string.remote_state_waiting
        "idle" -> R.string.remote_state_idle
        "interrupted" -> R.string.remote_state_interrupted
        "archived" -> R.string.remote_state_archived
        "default" -> R.string.remote_effort_default
        "low" -> R.string.remote_effort_low
        "medium" -> R.string.remote_effort_medium
        "high" -> R.string.remote_effort_high
        "Load earlier messages" -> R.string.remote_older
        "First message" -> R.string.remote_first_message
        "Archive" -> R.string.remote_archive
        "Archive this session?" -> R.string.remote_archive_confirm
        "The session will no longer appear in the active list on your computer." -> R.string.remote_archive_note
        "Paired coding sessions" -> R.string.remote_subtitle
        "Retry session" -> R.string.remote_retry_session
        "Dismiss" -> R.string.remote_dismiss
        "Delivery is not confirmed. Check this conversation before sending again." -> R.string.remote_delivery_uncertain
        "Your computers" -> R.string.remote_your_computers
        "Refresh" -> R.string.remote_short_refresh
        "No computers found" -> R.string.remote_no_computers
        "Enable Cloud Computer on D1V for desktop. Only your registered computers appear here." -> R.string.remote_enable_desktop
        "Securing connection" -> R.string.remote_secure_connect
        "Connecting to computer" -> R.string.remote_connect_to
        "This connection must be verified before coding sessions are available." -> R.string.remote_verify_before
        "Keep D1V and Cloud Computer running on the desktop." -> R.string.remote_keep_running
        "Confirm this device" -> R.string.remote_confirm_device
        "Code copied" -> R.string.remote_code_copied
        "Copy code" -> R.string.remote_copy_code
        "Waiting for desktop approval" -> R.string.remote_wait_approval
        "Copying the code does not approve the pairing. Do not share it with anyone else." -> R.string.remote_copy_not_approve
        "All sessions" -> R.string.remote_all_sessions
        "In progress" -> R.string.remote_in_progress
        "No sessions" -> R.string.remote_no_sessions
        "No matching sessions" -> R.string.remote_no_matches
        "Clear the search or show all sessions." -> R.string.remote_clear_search
        "Connection unavailable. Drafts stay here; nothing is sent automatically." -> R.string.remote_draft_offline
        "Loading session history…" -> R.string.remote_load_history
        "Responding…" -> R.string.remote_responding
        "Loading earlier messages…" -> R.string.remote_load_earlier
        "Ready for your next message" -> R.string.remote_next_message
        "Messages are sent to this coding session on the paired computer." -> R.string.remote_send_paired
        "Latest" -> R.string.remote_latest
        "Approval required" -> R.string.remote_approval_required
        "Review pending requests" -> R.string.remote_pending_requests
        "No pending requests" -> R.string.remote_no_requests
        "Allow once" -> R.string.remote_allow_once
        "Close" -> R.string.remote_close
        "Reject this request?" -> R.string.remote_reject_request
        "Allow this request once?" -> R.string.remote_allow_request
        "Interrupt this run?" -> R.string.remote_interrupt_check
        "Ask the paired computer to stop the current run. Previous changes are not rolled back." -> R.string.remote_interrupt_note
        "Queue" -> R.string.remote_queue
        "Session settings" -> R.string.remote_settings
        "Sending message…" -> R.string.remote_sending
        "Requesting interruption…" -> R.string.remote_stopping
        "Archiving session…" -> R.string.remote_archiving
        "Submitting decision…" -> R.string.remote_submitting
        "Updating session…" -> R.string.remote_updating
        "Creating session…" -> R.string.remote_creating
        "Refresh to try again." -> R.string.remote_refresh_again
        else -> return label
    }
    return stringResource(resource)
}
