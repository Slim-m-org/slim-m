// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! The two ways on from a page, the same everywhere: "Open in app" first and
//! "Open in web" beside it. Neither ever stands in for the other.
//!
//! Under them "Nothing opened?" keeps its room, so nothing moves when it comes
//! up. `open_app.js` decides when; `deploy/site/home/open-app.js` is a copy of
//! it. `open_web.js` learns whether there is a web client to open.
//! `scripts/lib/test_open_app.py` tests both and holds the copy to the first.

use super::get_app::{System, Visitor};
use super::system_logos::APP_STORE_URL;

/// What helps somebody whose app did not open.
#[derive(Clone, Copy)]
pub(super) enum Help {
    /// The app for their system.
    GetApp(Visitor),
    /// The code on the same page, for a page that finishes something in the app.
    PasteCode,
}

/// What a page with [`open_buttons`] ends with.
pub(super) fn open_script() -> String {
    format!(
        "<script>{}</script><script>{}</script>",
        include_str!("open_web.js"),
        include_str!("open_app.js")
    )
}

/// `app` is the `slimm://` link, missing where the page does not know its own address, and `web`
/// the place in the web client. Both are escaped by the caller. The line above them is for somebody
/// who came for the web client, where there is none.
pub(super) fn open_buttons(app: Option<&str>, web: &str, help: Help) -> String {
    // `#web` on the address skips a page whose only purpose is this choice.
    let id = match help {
        Help::GetApp(_) => " id=\"web\" data-skips",
        Help::PasteCode => " id=\"web\"",
    };
    let web_link = |class: &str, id: &str| format!("<a{class}{id} href=\"{web}\">Open in web</a>");
    let Some(app) = app else {
        let button = web_link(" class=\"btn primary\"", id);
        return format!("<div class=\"open\">{button}</div>");
    };
    format!(
        "<p class=\"muted only-app\" role=\"status\">This Space only opens in the app.</p>\
         <div class=\"open\"><a class=\"btn primary\" id=\"app\" href=\"{app}\">Open in app</a>{button}</div>\
         <div class=\"nothing muted\" role=\"status\"><p>Nothing opened? {help}\
         <span class=\"if-web\"> or {link}</span></p></div>",
        button = web_link(" class=\"btn\"", id),
        help = help.words(),
        link = web_link("", ""),
    )
}

impl Help {
    fn words(self) -> String {
        let file = |system: System, class: &str| {
            format!("<a{class} href=\"/get/{}\">Get the app</a>", system.slug())
        };
        let store =
            |class: &str| format!("<a{class} href=\"{APP_STORE_URL}\">Get it on the App Store</a>");
        match self {
            Help::GetApp(Visitor::Desktop(system)) => file(system, ""),
            Help::GetApp(Visitor::Ios) => store(""),
            Help::GetApp(Visitor::MacOrIpad) => {
                file(System::Mac, " class=\"on-mouse\"") + &store(" class=\"on-touch\"")
            }
            Help::GetApp(Visitor::Unknown) => "Get the app below".to_owned(),
            Help::PasteCode => "Use the code".to_owned(),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const APP: &str = "slimm://join?server=x";

    fn on(visitor: Visitor) -> String {
        open_buttons(Some(APP), "/app/#/join", Help::GetApp(visitor))
    }

    #[test]
    fn the_app_is_the_main_button_and_the_web_stands_beside_it() {
        let html = on(Visitor::Desktop(System::Linux));
        assert!(html.contains(
            "<div class=\"open\"><a class=\"btn primary\" id=\"app\" href=\"slimm://join?server=x\">Open in app</a>\
             <a class=\"btn\" id=\"web\" data-skips href=\"/app/#/join\">Open in web</a></div>"
        ));
        assert_eq!(html.matches("btn primary").count(), 1);
    }

    #[test]
    fn whatever_says_app_never_leads_to_the_web_client() {
        for visitor in [
            Visitor::Desktop(System::Windows),
            Visitor::Desktop(System::Android),
            Visitor::Ios,
            Visitor::MacOrIpad,
            Visitor::Unknown,
        ] {
            let html = on(visitor);
            let links: Vec<_> = html.split("<a").skip(1).collect();
            let to_web = links.iter().filter(|link| link.contains("href=\"/app/"));
            assert!(to_web.clone().all(|link| link.contains(">Open in web</a>")));
            assert_eq!(to_web.count(), 2, "the button and the words");
        }
    }

    #[test]
    fn the_question_has_the_download_for_the_system() {
        for system in System::ALL {
            let file = format!("Nothing opened? <a href=\"/get/{}\">", system.slug());
            assert!(on(Visitor::Desktop(system)).contains(&file));
        }
        let store =
            format!("Nothing opened? <a href=\"{APP_STORE_URL}\">Get it on the App Store</a>");
        assert!(on(Visitor::Ios).contains(&store));
        assert!(!on(Visitor::Ios).contains("/get/"));
        let mac = on(Visitor::MacOrIpad);
        assert!(mac.contains("class=\"on-mouse\" href=\"/get/macos\""));
        assert!(mac.contains(&format!("class=\"on-touch\" href=\"{APP_STORE_URL}\"")));
    }

    #[test]
    fn who_came_for_a_web_client_that_is_not_there_is_told_above_the_button() {
        let html = on(Visitor::Ios);
        let why = html.find("This Space only opens in the app.").expect("why");
        assert!(why < html.find("Open in app</a>").expect("the app"));
    }

    #[test]
    fn a_page_without_an_address_has_only_the_web() {
        let html = open_buttons(None, "/app/", Help::GetApp(Visitor::Ios));
        assert!(html.contains("class=\"btn primary\" id=\"web\""));
        assert!(!html.contains("Open in app") && !html.contains("Nothing opened?"));
    }
}
