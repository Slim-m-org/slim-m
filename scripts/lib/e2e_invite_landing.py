# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""The invite landing page, set by an admin, then used by someone signed out.

The admin fills the description, banner and icon in Space settings > Name and look.
A browser with its storage wiped then opens "I have an invite" with a fresh
code, and the form that follows must name the Space and let them join with it.
The server is asked what it holds at both ends, so a card that renders from
stale local state fails.
"""
import time

import e2e_labels as L
import e2e_session
from e2e_api import Api, wait_until


# Composed in the app from "Choose"/"Replace" and the row's name, so not in e2e_labels.
CHOOSE_BANNER = "Choose banner"
CHOOSE_PICTURE = "Choose Space picture"
REPLACE_BANNER = "Replace banner"
REPLACE_PICTURE = "Replace Space picture"


def _open_name_and_look(client):
    client.click(L.SPACE_MENU, settle=2)
    client.click(L.SPACE_SETTINGS, settle=3)
    client.click(L.NAME_AND_LOOK, settle=3)


def _set_pictures(client, picture):
    client.wait_for(CHOOSE_BANNER)
    client.attach_file(CHOOSE_BANNER, picture, settle=0.1)
    client.wait_for(REPLACE_BANNER)
    client.attach_file(CHOOSE_PICTURE, picture, settle=0.1)
    client.wait_for(L.CROP_TITLE)
    client.click(L.USE_PICTURE, settle=4)
    client.wait_for(REPLACE_PICTURE)


def admin_sets_the_landing_page(admin_client, admin_api, picture):
    """Returns the description saved, after the server confirms it and both pictures."""
    text = f"A small corner for e2e {int(time.time())}"
    _open_name_and_look(admin_client)
    # The Space profile card opens Name and look, so the field is already in view.
    admin_client.wait_for(L.DESCRIPTION_FIELD)
    admin_client.type_into(L.DESCRIPTION_FIELD, text)
    admin_client.click(L.SAVE_CHANGES, settle=3)
    wait_until(admin_api.space_settings,
               lambda s: s.get("description") == text,
               "the server did not store the description")
    _set_pictures(admin_client, picture)
    admin_client.shot("landing-page-set")

    settings = wait_until(
        admin_api.space_settings,
        lambda s: s.get("banner_updated_at") and s.get("icon_updated_at"),
        "the server did not store the banner and icon")
    print(f"  the server holds the description and both pictures: {text!r}")
    return text, settings


def _joins_with_the_form(client, server):
    """A new account through the form, then gone again: later scenarios count two members."""
    username, password = f"guest{int(time.time())}", "guest-password-1"
    client.type_into(L.USERNAME, username)
    client.type_into(L.PASSWORD, password)
    client.click(L.CREATE_ACCOUNT, settle=1)
    client.wait_url("#/channels")
    client.wait_for(L.COMPOSER)
    client.shot("invite-joined")

    api = Api(server)
    api.login(username, password, "e2e-invite")
    assert api.me()["username"] == username
    assert api.status("DELETE", "/account", {"password": password}) == 200
    print("  a new account joined with it and landed in a channel")


def signed_out_sees_the_card(client, sign_in, server, secret, admin_client,
                             admin_api, picture):
    text, _ = admin_sets_the_landing_page(admin_client, admin_api, picture)
    code = admin_api.call("POST", "/invites", {})["code"]
    members = len(admin_api.members())
    try:
        e2e_session.sign_out(client)
        client.click(L.I_HAVE_AN_INVITE, settle=2)
        client.type_into(L.INVITE_SERVER, server)
        client.type_into(L.INVITE_CODE, code)
        client.click(L.INVITE_CONTINUE, settle=4)
        client.wait_for(L.JOIN_TERMS)
        client.wait_for(f"{members} members")
        client.shot("invite-landing-card")
        print(f"  a signed-out browser saw {members} members above the form")

        check = Api(server).call("GET", f"/invites/{code}/check")
        community = check["community"]
        assert community["description"] == text, community
        assert community["member_count"] == members, community
        assert community["banner_updated_at"], community
        assert community["icon_updated_at"], community
        print("  and /invites/{code}/check carries what the admin set")
        _joins_with_the_form(client, server)
    finally:
        e2e_session.sign_back_in_as_bob(client, sign_in, server, secret)
        _clear_landing_page(admin_api)


def _clear_landing_page(admin_api):
    """Leaves the Space as the rest of the run found it."""
    admin_api.call("PATCH", "/space/settings", {"description": ""})
    for part in ("banner", "icon"):
        admin_api.status("DELETE", f"/space/{part}")
