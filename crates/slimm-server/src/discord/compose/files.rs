// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Request bodies: JSON, a form of either kind with `payload_json`, and the files inside one.
//!
//! A file goes straight on to the native upload route while it arrives, so it
//! is never held in memory and meets the same checks as anybody's upload.

use std::task::Poll;

use axum::body::{Body, Bytes};
use axum::extract::Request;
use axum::http::header::{CONTENT_TYPE, HeaderMap};
use futures_util::{Stream, StreamExt};
use multer::{Constraints, SizeLimit};
use serde::Deserialize;
use serde::de::DeserializeOwned;
use slimm_discord::attachment::AttachmentRequest;
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::Snowflake;
use uuid::Uuid;

use super::line_ends::LineEnds;
use crate::arrange::Arrange as _;
use crate::discord::Discord;
use crate::discord::cdn::file_id;
use crate::discord::extras::Extras;
use crate::discord::fault::{Answer, Fault};
use crate::discord::native::dto::Attachment;
use crate::discord::native::{Native, segment};
use crate::ids::ChannelId;
use crate::ratelimit::Class;

/// Far above any body the native routes would take.
const JSON_MAX: usize = 1024 * 1024;
/// An avatar and a banner of the largest size taken, in the third more room that base64 needs.
const PICTURES_MAX: usize = 9 * 1024 * 1024;
const BODY_FIELD: &str = "payload_json";
/// Room for the JSON and the lines between the parts, beside the files themselves.
const FORM_EXTRA: u64 = 2 * 1024 * 1024;
/// RFC 2046, 5.1.1.
const BOUNDARY_MAX: usize = 70;
const SPOILER: &str = "SPOILER_";
/// From here on a number is that of a file on a message, and below it a part of the form.
const A_FILE_BEFORE: u64 = 1 << 32;

/// Discord's own limit for the files of one message.
pub(crate) const FILES_MAX: usize = 10;

/// A file an edit leaves on the message, with its new description if it gets one.
#[derive(Debug, Clone)]
pub(crate) struct Kept {
    pub(crate) id: Snowflake,
    pub(crate) description: Option<String>,
}

/// A stored file, and the part of the form it came in.
#[derive(Debug, Clone)]
pub(crate) struct Uploaded {
    /// The number in `files[n]`, which the body's `attachments` refers to.
    index: u64,
    spoiler: bool,
    pub(crate) stored: Attachment,
}

/// The ids the native send takes, or only those behind a spoiler. The same bytes sent twice are
/// one file there.
pub(crate) fn native_ids(files: &[Uploaded], spoilers: bool) -> Vec<&str> {
    let mut seen = std::collections::HashSet::new();
    let wanted = files.iter().filter(|file| !spoilers || file.spoiler);
    let ids = wanted.map(|file| file.stored.id.as_str());
    ids.filter(|id| seen.insert(*id)).collect()
}

/// A file of the message at hand, as a bot may name it.
pub(crate) struct OwnFile {
    pub(super) name: String,
    pub(super) hash: String,
    /// Its number on a message that was sent already, which its address holds.
    number: Option<Snowflake>,
}

impl OwnFile {
    /// Its name asks for a cover wherever it is shown.
    pub(super) fn is_spoiler(&self) -> bool {
        self.name.starts_with(SPOILER)
    }
}

/// The files a layout can show at a place of its own.
#[derive(Default)]
pub(crate) struct OwnFiles(Vec<OwnFile>);

impl OwnFiles {
    pub(super) fn uploaded(files: &[Uploaded]) -> Self {
        let own = |file: &Uploaded| OwnFile {
            name: as_sent(&file.stored.filename, file.spoiler),
            hash: file.stored.id.clone(),
            number: None,
        };
        Self(files.iter().map(own).collect())
    }

    /// `files` are the hash, name and spoiler mark of each file of `message`.
    pub(crate) fn of_sent<'a>(
        message: Uuid,
        files: impl Iterator<Item = (&'a str, &'a str, bool)>,
    ) -> Self {
        let own = |(hash, name, spoiler): (&str, &str, bool)| OwnFile {
            name: as_sent(name, spoiler),
            hash: hash.to_owned(),
            number: Some(file_id(message, hash)),
        };
        Self(files.map(own).collect())
    }

    pub(super) fn and(mut self, others: Self) -> Self {
        self.0.extend(others.0);
        self
    }

    /// The file at `address`: `attachment://` and its name, or the link a bot read for it.
    pub(super) fn find(&self, address: &str) -> Option<&OwnFile> {
        if let Some(name) = address.strip_prefix("attachment://") {
            let bare = name.strip_prefix(SPOILER).unwrap_or(name);
            let named = |file: &&OwnFile| {
                file.name == name || file.name.strip_prefix(SPOILER).unwrap_or(&file.name) == bare
            };
            return self.0.iter().find(named);
        }
        let parts: Vec<&str> = address.split('/').collect();
        let same = |file: &&OwnFile| {
            let number = file.number.map(|number| number.to_string());
            number.is_some_and(|number| parts.contains(&number.as_str()))
        };
        self.0.iter().find(same)
    }

    pub(super) fn ids(&self) -> Vec<String> {
        self.0.iter().map(|file| file.hash.clone()).collect()
    }
}

fn as_sent(name: &str, spoiler: bool) -> String {
    match spoiler {
        true => format!("{SPOILER}{name}"),
        false => name.to_owned(),
    }
}

/// What parts the form, or `None` when the body is no form.
fn boundary(headers: &HeaderMap) -> Answer<Option<String>> {
    let kind = headers
        .get(CONTENT_TYPE)
        .and_then(|kind| kind.to_str().ok());
    match kind.and_then(|kind| multer::parse_boundary(kind).ok()) {
        Some(long) if long.len() > BOUNDARY_MAX => Err(broken_form(multer::Error::NoBoundary)),
        boundary => Ok(boundary),
    }
}

fn is_urlencoded(headers: &HeaderMap) -> bool {
    let kind = headers
        .get(CONTENT_TYPE)
        .and_then(|kind| kind.to_str().ok());
    let kind = kind.and_then(|kind| kind.split(';').next());
    kind.is_some_and(|kind| {
        kind.trim()
            .eq_ignore_ascii_case("application/x-www-form-urlencoded")
    })
}

/// The body of a form, which can have one only.
fn take_body<T: DeserializeOwned>(body: &mut Option<T>, field: &[u8]) -> Answer<()> {
    if body.is_some() {
        let said = "This field can be sent once.";
        return Err(FieldErrors::one(BODY_FIELD, "FORM_TYPE_INVALID", said).into());
    }
    *body = Some(parse(field)?);
    Ok(())
}

/// The body as `T`, whichever of the ways it was sent, and its files.
pub(crate) async fn read<T: DeserializeOwned + Default>(
    request: Request,
    (discord, native): (&Discord, &Native),
    channel: ChannelId,
) -> Answer<(T, Vec<Uploaded>)> {
    let Some(boundary) = boundary(request.headers())? else {
        return Ok((read_plain(request).await?, Vec::new()));
    };
    // Every file is held to its own limit by the native upload; this bounds the form around them.
    let files = (FILES_MAX as u64).saturating_mul(discord.app.media.max_attachment_bytes());
    let limits = SizeLimit::new()
        .whole_stream(files.saturating_add(FORM_EXTRA))
        .for_field(BODY_FIELD, JSON_MAX as u64);
    let stream = pieces(request.into_body(), &boundary);
    let limits = Constraints::new().size_limit(limits);
    let mut form = multer::Multipart::with_constraints(stream, boundary, limits);
    let (mut body, mut files, mut paid) = (None, Vec::new(), 0);
    let mut announced = 1;
    while let Some(part) = form.next_field().await.map_err(broken_form)? {
        let name = part.name().unwrap_or_default().to_owned();
        if name == BODY_FIELD {
            let field = part.bytes().await.map_err(broken_form)?;
            take_body(&mut body, &field)?;
            announced = Announced::read(&field).count();
            continue;
        }
        let Some(filename) = part.file_name().map(str::to_owned) else {
            continue;
        };
        if files.len() == FILES_MAX {
            let said = "Must be 10 or fewer in length.";
            return Err(FieldErrors::one("files", "BASE_TYPE_MAX_LENGTH", said).into());
        }
        let digits: String = name.chars().filter(char::is_ascii_digit).collect();
        let index = digits.parse().unwrap_or(files.len() as u64);
        if files.len() == paid {
            let more = announced.saturating_sub(paid).max(1);
            pay(discord, native, (paid, more))?;
            paid += more;
        }
        files.push(upload(part, (index, filename), &native.lookup(), channel).await?);
    }
    files.arrange_by_key(|file: &Uploaded| file.index);
    Ok((body.unwrap_or_default(), files))
}

/// Pays for `more` files of a form in which `paid` are paid for. A library sends all of them again
/// after a refusal, so the wait is long enough for them all: for a form that did not say how many
/// it has, twice as many as were seen, up to the most there can be.
fn pay(discord: &Discord, native: &Native, (paid, more): (usize, usize)) -> Answer<()> {
    let refused = native.charge_many(discord, Class::Upload, more);
    refused.map_err(|refused| match refused {
        Fault::Limited { retry_after } if paid > 0 => {
            let again = (2 * (paid + more)).min(FILES_MAX);
            let left = (again - more) as f64;
            let retry_after = retry_after + left / Class::Upload.budget().1;
            Fault::Limited { retry_after }
        }
        refused => refused,
    })
}

/// The files a body says will follow it; an answer to an interaction says so one level down.
#[derive(Default, Deserialize)]
#[serde(default)]
struct Announced {
    attachments: Option<Vec<AttachmentRequest>>,
    data: Option<Box<Announced>>,
}

impl Announced {
    /// What is wrong with the body is for whoever reads it whole to say.
    fn read(body: &[u8]) -> Self {
        serde_json::from_slice(body).unwrap_or_default()
    }

    /// At least one, for this is asked when a file is there.
    fn count(&self) -> usize {
        let of = |files: &Option<Vec<AttachmentRequest>>| {
            let numbers = files.iter().flatten().filter_map(AttachmentRequest::number);
            numbers.filter(|number| *number < A_FILE_BEFORE).count()
        };
        let below = self.data.as_ref().map_or(0, |data| of(&data.attachments));
        (of(&self.attachments) + below).clamp(1, FILES_MAX)
    }
}

/// The body alone; whatever files came with it are read past.
pub(crate) async fn read_body<T: DeserializeOwned + Default>(request: Request) -> Answer<T> {
    let Some(boundary) = boundary(request.headers())? else {
        return read_plain(request).await;
    };
    let limits = SizeLimit::new().whole_stream(FORM_EXTRA);
    let limits = Constraints::new().size_limit(limits);
    let stream = pieces(request.into_body(), &boundary);
    let mut form = multer::Multipart::with_constraints(stream, boundary, limits);
    while let Some(part) = form.next_field().await.map_err(broken_form)? {
        if part.name() == Some(BODY_FIELD) {
            return parse(&part.bytes().await.map_err(broken_form)?);
        }
    }
    Ok(T::default())
}

/// A form as its reader takes it.
fn pieces(
    body: Body,
    boundary: &str,
) -> impl Stream<Item = std::io::Result<Bytes>> + Send + 'static {
    let mut ends = LineEnds::new(boundary);
    one_at_a_time(body).map(move |piece| {
        let piece = piece.map_err(std::io::Error::other)?;
        let too_much = |_| std::io::ErrorKind::InvalidData.into();
        ends.pass(&piece).map_err(too_much)
    })
}

/// The form's reader takes whatever is ready before it looks at any of it, so a fast sender
/// would get everything held in memory; this has never more than one piece ready.
fn one_at_a_time(body: Body) -> impl Stream<Item = Result<Bytes, axum::Error>> + Send + 'static {
    let mut pieces = body.into_data_stream();
    let mut is_next = true;
    futures_util::stream::poll_fn(move |cx| {
        if !std::mem::replace(&mut is_next, true) {
            cx.waker().wake_by_ref();
            return Poll::Pending;
        }
        let piece = pieces.poll_next_unpin(cx);
        is_next = piece.is_pending();
        piece
    })
}

/// A body that has no files: JSON, or the kind of form a library sends when it has none to add.
async fn read_plain<T: DeserializeOwned + Default>(request: Request) -> Answer<T> {
    if !is_urlencoded(request.headers()) {
        return read_json(request).await;
    }
    let form = whole(request, FORM_EXTRA as usize).await?;
    let mut body = None;
    for (name, field) in url::form_urlencoded::parse(&form) {
        if name != BODY_FIELD {
            continue;
        }
        if field.len() > JSON_MAX {
            return Err(error::FILE_TOO_LARGE.into());
        }
        take_body(&mut body, field.as_bytes())?;
    }
    Ok(body.unwrap_or_default())
}

async fn whole(request: Request, most: usize) -> Answer<Bytes> {
    let body = axum::body::to_bytes(request.into_body(), most).await;
    body.map_err(|_| Fault::Code(error::FILE_TOO_LARGE))
}

/// A body that can only be JSON. An empty one reads as all fields left out.
pub(crate) async fn read_json<T: DeserializeOwned + Default>(request: Request) -> Answer<T> {
    read_up_to(request, JSON_MAX).await
}

/// The same for one that may hold pictures, whose own limits are for whoever takes them.
pub(crate) async fn read_pictures<T: DeserializeOwned + Default>(request: Request) -> Answer<T> {
    read_up_to(request, PICTURES_MAX).await
}

async fn read_up_to<T: DeserializeOwned + Default>(request: Request, most: usize) -> Answer<T> {
    let body = whole(request, most).await?;
    match body.is_empty() {
        true => Ok(T::default()),
        false => parse(&body),
    }
}

fn parse<T: DeserializeOwned>(body: &[u8]) -> Answer<T> {
    serde_json::from_slice(body).map_err(|wrong| match wrong.is_data() {
        true => FieldErrors::unreadable("", &wrong).into(),
        false => error::INVALID_JSON.into(),
    })
}

fn broken_form(error: multer::Error) -> Fault {
    use multer::Error::{FieldSizeExceeded, StreamSizeExceeded};
    match error {
        FieldSizeExceeded { .. } | StreamSizeExceeded { .. } => error::FILE_TOO_LARGE.into(),
        _ => FieldErrors::one("", "FORM_TYPE_INVALID", "The form could not be read").into(),
    }
}

async fn upload(
    mut part: multer::Field<'static>,
    (index, filename): (u64, String),
    native: &Native,
    channel: ChannelId,
) -> Answer<Uploaded> {
    let shown = filename.strip_prefix(SPOILER).unwrap_or(&filename);
    let path = format!(
        "/attachments?channel_id={channel}&filename={}",
        segment(shown)
    );
    // A form's part cannot be sent on by itself, so its pieces go through a channel.
    let (pieces, mut waiting) = tokio::sync::mpsc::channel::<std::io::Result<Bytes>>(2);
    let body = futures_util::stream::poll_fn(move |cx| waiting.poll_recv(cx));
    let request = Request::post(path).body(Body::from_stream(body));
    let request = request.map_err(|error| Fault::Broken(error.into()))?;
    let feed = async move {
        loop {
            match part.chunk().await {
                Ok(Some(piece)) => {
                    if pieces.send(Ok(piece)).await.is_err() {
                        return Ok(());
                    }
                }
                Ok(None) => return Ok(()),
                Err(broken) => {
                    let _ = pieces
                        .send(Err(std::io::ErrorKind::InvalidData.into()))
                        .await;
                    return Err(broken_form(broken));
                }
            }
        }
    };
    let (reply, fed) = tokio::join!(native.raw(request), feed);
    // What is wrong with the form says more than what the upload made of the rest.
    fed?;
    let stored = serde_json::from_slice(&reply?).map_err(|error| Fault::Broken(error.into()))?;
    Ok(Uploaded {
        index,
        spoiler: filename.starts_with(SPOILER),
        stored,
    })
}

/// Keeps the files' descriptions, and returns the older files a request names, if it names any.
pub(super) fn describe(
    extras: &mut Extras,
    files: &[Uploaded],
    named: Option<&[AttachmentRequest]>,
) -> Option<Vec<Kept>> {
    let mut old = Vec::new();
    for one in named? {
        let Some(number) = one.number() else {
            continue;
        };
        match files.iter().find(|file| file.index == number) {
            Some(file) => {
                let text = one.description.clone().filter(|text| !text.is_empty());
                extras
                    .descriptions
                    .extend(text.map(|text| (file.stored.id.clone(), text)));
            }
            None => old.push(Kept {
                id: Snowflake(number),
                description: one.description.clone(),
            }),
        }
    }
    Some(old)
}
