// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Hands mails to the operator's own mail server (`SLIMM_SMTP_HOST`). It sends the codes of
//! decision 0172 and nothing else, and no log line names an address or repeats what the mail
//! server answered, which may quote one.

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use anyhow::{Context, bail};
use base64::Engine as _;
use base64::engine::general_purpose::STANDARD as BASE64;
use lettre::address::Envelope;
use lettre::transport::smtp::authentication::Credentials;
use lettre::transport::smtp::client::{Tls, TlsParameters};
use lettre::{Address, AsyncSmtpTransport, AsyncTransport, Tokio1Executor};
use tokio::sync::Semaphore;

use crate::config::SmtpSettings;
use crate::store::MailAddress;

const TIMEOUT: Duration = Duration::from_secs(20);
const AT_ONCE: usize = 4;
/// Mails that wait for a place; past it one is dropped, and its person asks again.
const WAITING: usize = 100;
const LINE: usize = 76;

/// Layered on the router when a mail server is set.
#[derive(Clone)]
pub struct Mailer {
    transport: AsyncSmtpTransport<Tokio1Executor>,
    from: Address,
    places: Arc<Semaphore>,
    queue: Arc<Semaphore>,
    is_failing: Arc<AtomicBool>,
}

/// One mail in plain text.
pub struct Letter {
    /// ASCII, and never anything a stranger chose.
    pub subject: &'static str,
    pub body: String,
}

impl Mailer {
    /// `None` without `SLIMM_SMTP_HOST`; settings that cannot work are refused at the start.
    pub fn new(smtp: &SmtpSettings) -> anyhow::Result<Option<Self>> {
        let Some(host) = smtp.smtp_host.as_deref() else {
            return Ok(None);
        };
        let from = smtp
            .smtp_from
            .as_deref()
            .context("SLIMM_SMTP_FROM must be set with SLIMM_SMTP_HOST")?;
        let from: Address = from
            .parse()
            .context("SLIMM_SMTP_FROM must be a plain mail address")?;
        let login = match (&smtp.smtp_username, &smtp.smtp_password) {
            (Some(name), Some(password)) => Some(Credentials::new(name.clone(), password.clone())),
            (None, None) => None,
            _ => bail!("SLIMM_SMTP_USERNAME and SLIMM_SMTP_PASSWORD go together"),
        };
        let tls =
            || TlsParameters::new(host.to_owned()).context("preparing TLS for SLIMM_SMTP_HOST");
        let (tls, port) = match smtp.smtp_security.as_deref().unwrap_or("starttls") {
            "starttls" => (Tls::Required(tls()?), 587),
            "tls" => (Tls::Wrapper(tls()?), 465),
            "none" if login.is_some() => {
                bail!("SLIMM_SMTP_SECURITY=none would send the password in the clear")
            }
            "none" => (Tls::None, 25),
            _ => bail!("SLIMM_SMTP_SECURITY must be starttls, tls or none"),
        };
        let port = match smtp.smtp_port.as_deref() {
            Some(raw) => raw.parse().context("SLIMM_SMTP_PORT must be a port")?,
            None => port,
        };
        let mut transport = AsyncSmtpTransport::<Tokio1Executor>::builder_dangerous(host)
            .port(port)
            .tls(tls)
            .timeout(Some(TIMEOUT));
        if let Some(login) = login {
            transport = transport.credentials(login);
        }
        Ok(Some(Self {
            transport: transport.build(),
            from,
            places: Arc::new(Semaphore::new(AT_ONCE)),
            queue: Arc::new(Semaphore::new(WAITING)),
            is_failing: Arc::default(),
        }))
    }

    /// Whether the last mail could not be handed over.
    pub fn is_failing(&self) -> bool {
        self.is_failing.load(Ordering::Relaxed)
    }

    /// Sends in the background, so that no answer is slower or faster for a mail that goes out.
    pub fn send(&self, to: &MailAddress, letter: Letter) {
        let Ok(waiting) = self.queue.clone().try_acquire_owned() else {
            tracing::warn!("too many mails wait to be sent; one was dropped");
            return;
        };
        let mailer = self.clone();
        let to = to.to().to_owned();
        crate::sleep::work::spawn("mail", async move {
            let _waiting = waiting;
            let _place = mailer.places.acquire().await;
            let sent = mailer.hand_over(&to, &letter).await;
            mailer.is_failing.store(sent.is_err(), Ordering::Relaxed);
            if let Err(why) = sent {
                tracing::warn!(why, "a mail could not be handed to the mail server");
            }
        });
    }

    async fn hand_over(&self, to: &str, letter: &Letter) -> Result<(), &'static str> {
        let address: Address = to.parse().map_err(|_| "the address was refused")?;
        let envelope = Envelope::new(Some(self.from.clone()), vec![address])
            .map_err(|_| "the address was refused")?;
        let mail = self.written(to, letter);
        match self.transport.send_raw(&envelope, mail.as_bytes()).await {
            Ok(_) => Ok(()),
            Err(err) if err.is_permanent() => Err("the mail server refused it"),
            Err(err) if err.is_transient() => Err("the mail server put it off"),
            Err(err) if err.is_tls() => Err("no secure connection to the mail server"),
            Err(err) if err.is_timeout() => Err("the mail server did not answer in time"),
            Err(_) => Err("the mail server could not be reached or understood"),
        }
    }

    fn written(&self, to: &str, letter: &Letter) -> String {
        let date = jiff::Timestamp::now().strftime("%a, %d %b %Y %H:%M:%S +0000");
        let id = uuid::Uuid::now_v7().simple();
        let encoded = BASE64.encode(letter.body.replace('\n', "\r\n"));
        let mut body = String::with_capacity(encoded.len() + encoded.len() / LINE * 2);
        for (at, letter) in encoded.char_indices() {
            if at > 0 && at % LINE == 0 {
                body.push_str("\r\n");
            }
            body.push(letter);
        }
        format!(
            "From: <{from}>\r\nTo: <{to}>\r\nSubject: {subject}\r\nDate: {date}\r\n\
             Message-ID: <{id}@{domain}>\r\nAuto-Submitted: auto-generated\r\n\
             MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\
             Content-Transfer-Encoding: base64\r\n\r\n{body}\r\n",
            from = self.from,
            subject = letter.subject,
            domain = self.from.domain(),
        )
    }
}
