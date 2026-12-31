# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The accessible names this harness drives the app by.

Kept in one place because they are a contract with the UI, not incidental
strings: when a label changes, exactly one line here changes with it, and a
scenario that no longer matches says so rather than timing out on a name
nobody remembered was duplicated across three files.
"""
import re

# Not the hint text: it vanishes once typed, and goes bare for a thread/DM, once colliding with "Pinned/Search messages".
COMPOSER = "Message composer"
SEND = "Send message"
SKIP_SETUP = "Skip setup"
ATTACH = "Attach a file"
ADD_REACTION = "Add reaction"
REMOVE_ATTACHMENT = "Remove attachment"
# The cover a spoiler wears until tapped (message_spoiler.dart).
HIDDEN_SPOILER = "Hidden spoiler"

# Rail and navigation
SPACE_MENU = "Space menu"
SPACE_SETTINGS = "Space settings"
PERSONAL_SETTINGS = "Personal settings"

# Personal settings. Nav entries first: a control needs its own pane selected.
APPEARANCE_PANE = "Appearance"
CHANGE_AVATAR = "Change profile picture"
CROP_TITLE = "Crop your picture"
USE_PICTURE = "Use picture"
THEME_DARK = "Dark"

BACK_TO_CHANNELS = "Back to channels"

# AppAvatar's suffix while a speaking ring is lit; composed with a name.
SPEAKING = ", speaking"

# Presence lives on the rail footer now, not in settings.
CHANGE_STATUS = "Change your status"
DND = "Do not disturb"

# Space settings
JOINING = "Joining and invites"
NAME_AND_LOOK = "Name and look"
# The row on Joining; its accessible name goes on with the current value.
WHO_CAN_JOIN_ROW = "Who can join"
JOIN_OPEN = "Anyone with the address"
JOIN_INVITE = "People with an invite"
ROLES = "Roles and permissions"
NEW_ROLE = "Create role"
ROLE_NAME = "Role name"
CREATE_ROLE = "Create role"

# Account and security > Password (change_password_section.dart, change_password_sheet.dart)
ACCOUNT_PANE = "Account and security"
CHANGE_PASSWORD = "Change password"
CURRENT_PASSWORD = "Current password"
NEW_PASSWORD = "New password"
REPEAT_PASSWORD = "Repeat new password"
PASSWORD_CHANGED = "Password changed."
WRONG_PASSWORD = "That password is not correct."

# Creating a channel and its permission grid (create_channel_sheet.dart, channel_permissions_*.dart)
CREATE_CHANNEL_IN = "Create a channel in "
CHANNEL_NAME = "Channel name"
MAKE_PRIVATE = "Make this channel private"
CREATE_CHANNEL = "Create channel"
MANAGE_CHANNEL = "Manage "
CHANNEL_SETTINGS = "Channel settings"
# The grid's own add; "Who can see this" has an "Add role or member" that grants View at once (decision 0125).
ADD_TO_GRID = "Add a role or member to this grid"
VIEW_CHANNELS = "View channels"
FROM_THIS_GRID = " from this grid"
DISCARD = "Discard"

# The personal space every account has: the Notes button beside the rail's gear.
NOTES = "Notes"

# Group messages (new_group_dm_sheet.dart, group_dm_members_action.dart, group_dm_members_sheet.dart)
NEW_GROUP_MESSAGE = "New group message"
SEARCH_PEOPLE = "Search people"
START_GROUP_WITH = "Start group with "
GROUP_MEMBERS = "Group members"
LEAVE_GROUP = "Leave group"
GROUP_INTRO = "just between the people in this group"

# Account and security > Two-factor (totp_section.dart, totp_enrol_sheet.dart, totp_code_sheet.dart)
TOTP_TURN_ON = "Turn on two-factor authentication"
TOTP_TURN_OFF = "Turn off two-factor authentication"
TOTP_TURN_OFF_SUBMIT = "Turn off"
TOTP_COPY_KEY = "Copy"
TOTP_SETUP_FIELD = "Code from your authenticator app"
TOTP_CONFIRM = "Turn on"
TOTP_COPY_ALL = "Copy all"
TOTP_RECOVERY_LEFT = "Recovery codes, "
TOTP_CODE_FIELD = "Authentication code"
DONE = "Done"
SIGN_OUT = "Sign out"

# Signing in (welcome and sign-in screens)
CONNECT_TO_SPACE = "Connect to a Space"
SERVER_ADDRESS = "Server address"
CONTINUE = "Continue"
USERNAME = "Username"
PASSWORD = "Password"
SIGN_IN = "Sign in"

# The admin's reset code (reset_code_sheet.dart, reauth_sheet.dart)
RESET_CODE_ROW = "Password reset code..."
YOUR_PASSWORD = "Your password"
GENERATE_CODE = "Generate code"
RESET_CODE_SHOWN = "Shown once"
COPY_CODE = "Copy code"

# Space settings > Name and look > Space profile (invite_landing_section.dart)
DESCRIPTION_FIELD = "Description"
SAVE_CHANGES = "Save changes"

# The signed-out invite flow (onboarding_screen.dart, onboarding_dialogs.dart)
I_HAVE_AN_INVITE = "I have an invite"
INVITE_SERVER = "Server"
INVITE_CODE = "Invite code"
JOIN_TERMS = "By joining, you accept the terms of use for this Space."
CREATE_ACCOUNT = "Create account"
INVITE_CONTINUE = "Continue"

# Video quality (voice_call_controls.dart, share_options_menu.dart, video_quality_sections.dart, video_quality_labels.dart)
SHARE_OPTIONS = "Screen share options"
SHARE_RESOLUTION_HEADING = "Resolution"
SHARE_RESOLUTION_ROW = "Resolution"
RES_720P = "720p"
FPS_30 = "30 fps"
FPS_60 = "60 fps"
VOICE_PANE = "Voice and screen share"
TROUBLESHOOTING_PANE = "Troubleshooting"
LAST_CALL_AUDIO = "Last call audio"
COPY_CALL_DIAGNOSTICS = "Copy call diagnostics"

# Voice
SHARE_SCREEN = "Share a screen"
# The call header's "2 in call", never the idle page's timeline legend, which says "in call" alone.
IN_CALL = re.compile(r"\b\d+ in call\b")
# What the DM caller's header says while the ring is out, in place of the count.
CALLING = "Calling\u2026"
SHARING_NOTICE = "You are sharing your screen"
STOP_SHARING = "Stop sharing"
SHOW_PREVIEW = "Show preview"
MUTE = "Mute"
UNMUTE = "Unmute"
CANNOT_SPEAK = "You can't speak in this channel"
# A call tile's own words for an open microphone (call_participant_tiles.dart).
MIC_ON = "microphone on"
# The banner while the SDK repairs the call's transport (voice_reconnect_banner.dart).
RECONNECTING_CALL = "Reconnecting to the call"
LEAVE_CALL = "Leave call"
# Raised hands: the dock's button, then the header's chip and the list it opens (raised_hands_list.dart).
RAISE_HAND = "Raise hand"
LOWER_HAND = "Lower hand"
ONE_HAND_UP = "1 raised hand, show who"
HAND_ORDER = "raised hands, show the order"
LOWER_ALL_HANDS = "Lower all hands"
LOWERING_HAND = "Lowering your hand."
KEEP_HAND_UP = "Keep it up"
# A share hidden from its tile menu, and watched again from the person's menu (participant_stream_menu.dart).
HIDE_STREAM = "Hide stream"
SHOW_STREAM = "Watch stream"
# The button on a person's tile for a screen not yet watched (stream_watch_marks.dart).
STAGE_WATCH = re.compile(r"\bwatch [^\n]*'s screen\b")
# The mini-player's video, once you leave the call's channel (call_mini_player.dart).
RETURN_TO_CALL = "Return to the call"

# Calling in a DM
START_DM = "Message"
DM_CALL = "Call"
DM_CALL_BACK = "Back to messages"

# What the person who was called sees; see call_record_view.dart.
MISSED_CALL = "Missed call"

# Replies: only the rendered quote is reachable here, never "Reply" itself (see e2e_replies.py).
REPLY_UNAVAILABLE = "Message unavailable"
REPLY_UNAVAILABLE_QUOTE = "Reply to a message that is not available"
JUMP_FAILED = "Could not find that message."

# Threads: the reply-count affordance and the header's close tooltip, never the bar's own title (see e2e_threads.py).
THREAD_HEADER = "Close thread"
# The docked thread's own composer/send, distinct from COMPOSER/SEND because both are on screen at once (see e2e_threads.py).
THREAD_COMPOSER = "Thread composer"
THREAD_SEND = "Send reply"

# The message menu: reached with a right-click, see e2e_input.py.
REPLY_IN_THREAD = "Reply in thread"
MENU_OVERFLOW = "Message actions"
MENU_DELETE = "Delete"
MENU_EDIT = "Edit"
MENU_PIN = "Pin"
MENU_UNPIN = "Unpin"
PINNED_MESSAGES = "Pinned messages"
MENU_COPY_TEXT = "Copy text"
MENU_SELECT = "Select messages"
MENU_REPORT = "Report message"
MENU_BLOCK = "Block user"
QUICK_REACTIONS = ("Thumbs up", "Heart", "Laughing", "Celebrate", "Eyes")
MENU_VERBS = ("Copy text", "Copy message link", "Forward message", "Save message",
              "Pin")
MENU_TRAILING = (MENU_REPORT, MENU_BLOCK)

# Renaming a member from the member card
MEMBER_LIST = "Toggle member list"
MODERATE = "Moderate..."
MORE_FOR_PREFIX = "More for "
RENAME_MEMBER = "Rename..."
NICKNAME_FIELD = "Nickname"
SAVE_NAME = "Save name"

# Call dock: everything beyond mic, deafen, camera, share and leave lives under More
DOCK_MORE = "More"
SOUNDBOARD = "Soundboard"

# Canvas
OPEN_CANVAS = "Open canvas"
CLOSE_CANVAS = "Close canvas"
PEN_TOOL = "Pen"
NOTE_TOOL = "Note"
SHAPE_TOOL = "Shape"
ERASER_TOOL = "Eraser"
PAN_TOOL = "Pan"
UNDO = "Undo"
MEMBER_PANE_HEADER = "MEMBERS ·"
PEOPLE_HERE = "People here"
BRING_EVERYONE = "Bring everyone to me"
BRING_EVERYONE_CONFIRM = "Bring everyone"
SUMMON_ACCEPT = "Accept"
FIT_VIEW = "Fit view"
SHARED_VIEW_PILL = "Shared view"
PERSONAL_VIEW_PILL = "Personal view"
FOLLOW_PREFIX = "Follow "
MORE_CANVAS_ACTIONS = "More canvas actions"
SHOW_ACTIVITY_LOG = "Show activity log"
HIDE_ACTIVITY_LOG = "Hide activity log"
CLEAR_CANVAS = "Clear canvas"
BRING_TO_FRONT = "Bring to front"
SEND_TO_BACK = "Send to back"
NOTE_TEXT_FIELD = "What do you want to remember?"
ADD_NOTE = "Add note"

# The fixture channels the seed creates
TEXT_CHANNEL = "general"
VOICE_CHANNEL = "lounge"

# Messages the run sends, referred to again when reacting to or reporting them
FIRST_MESSAGE = "first message from alice"
REPLY_MESSAGE = "and a reply from bob"


def holds(text, label):
    """Whether a node's `text` holds `label`: as a substring, or a match of a compiled pattern."""
    if isinstance(label, re.Pattern):
        return label.search(text.lower()) is not None
    return label.lower() in text.lower()


def shown(label):
    """`label` as a person reads it, for a message or a file name."""
    return label.pattern if isinstance(label, re.Pattern) else label
