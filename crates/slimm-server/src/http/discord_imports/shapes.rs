// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! What the routes of a copy take and answer.

use serde::{Deserialize, Serialize};
use slimm_discord::ids::Snowflake;

use crate::discord::import::{
    Check, Choice, ExportStatus, Gone, HostMove, Options, PART_MAX, Progress, Removal, Removed,
    Report, Status,
};
use crate::http::AppState;
use crate::http::error::ApiError;

#[derive(Serialize)]
pub(super) struct OverviewDto {
    /// Whether people from Discord appear under their own names and pictures.
    pub names_shown: bool,
    /// The copy going on, or the last one.
    pub import: Option<ImportDto>,
    /// The last copy with a report, or else with messages, whose server is still here.
    pub last_copy: Option<ImportDto>,
    /// Members whose roles from Discord have power over others, which an administrator gives.
    pub held_back: Vec<HeldBackDto>,
    /// Taking a copy out again: the one going on, or the last one.
    pub removal: Option<RemovalDto>,
    /// Channels Discord has nothing of any more, for the owner to decide about.
    pub gone: Vec<GoneDto>,
    /// The server that a removal takes out, whose name it asks for.
    pub copied: Option<CopiedDto>,
    /// Optimized files are videos too, which are made smaller after the copy.
    pub has_video_transcoder: bool,
    /// How the move stands on the page of whoever hosts this Space, if somebody does and says so.
    pub host_move: Option<HostMove>,
}

#[derive(Serialize)]
pub(super) struct CopiedDto {
    /// Where it was copied from: discord or slack.
    pub origin: String,
    pub guild_id: String,
    pub guild_name: String,
    /// People without an account here are left, whom `names_shown` is about.
    pub has_people: bool,
}

impl CopiedDto {
    /// The last server of which something is here, whatever became of a newer import.
    pub async fn find(state: &AppState) -> anyhow::Result<Option<Self>> {
        let Some((id, guild_name, origin)) = state.store.copied_discord_server().await? else {
            return Ok(None);
        };
        Ok(Some(Self {
            origin,
            guild_id: (id as u64).to_string(),
            guild_name,
            has_people: state.store.has_imported_people().await?,
        }))
    }
}

#[derive(Serialize)]
pub(super) struct GoneDto {
    pub channel_id: String,
    /// Goes back with the answer.
    pub question: i64,
    pub name: String,
    /// Deleted on Discord, and not only empty there.
    pub is_deleted: bool,
    pub messages: i64,
    /// It was decided that they go, and that is going on.
    pub is_deleting: bool,
}

impl From<Gone> for GoneDto {
    fn from(gone: Gone) -> Self {
        Self {
            channel_id: gone.channel.to_string(),
            question: gone.question,
            name: gone.name,
            is_deleted: gone.is_deleted,
            messages: gone.messages,
            is_deleting: gone.is_going,
        }
    }
}

#[derive(Serialize)]
pub(super) struct RemovalDto {
    pub guild_name: String,
    pub started_at: i64,
    pub finished_at: Option<i64>,
    /// What is gone so far, and what stays because members use it.
    #[serde(flatten)]
    pub done: Removed,
}

impl From<Removal> for RemovalDto {
    fn from(removal: Removal) -> Self {
        Self {
            guild_name: removal.guild_name,
            started_at: removal.started_at,
            finished_at: removal.finished_at,
            done: removal.done,
        }
    }
}

#[derive(Serialize)]
pub(super) struct HeldBackDto {
    pub user_id: String,
    pub role_ids: Vec<String>,
}

#[derive(Serialize)]
pub(in crate::http) struct ImportDto {
    pub id: String,
    /// Where it copies from: discord or slack.
    pub origin: &'static str,
    /// The file of a copy from Slack, until that is over.
    pub export: Option<ExportDto>,
    /// waiting, ready, running, paused, done, cancelled or failed.
    pub state: &'static str,
    /// agreement, structure, people, history or finishing.
    pub phase: &'static str,
    pub bot_name: String,
    /// The bot of whoever hosts this server, whose token the owner never had.
    pub bot_of_host: bool,
    pub guild_id: Option<String>,
    pub guild_name: Option<String>,
    /// The address the owner is shown as the one that receives everything.
    pub space: String,
    /// Whether whoever runs the server has set that address, not just the request that began it.
    pub space_confirmed: bool,
    pub code: Option<String>,
    pub code_seconds_left: Option<u64>,
    pub options: OptionsDto,
    pub problem: Option<String>,
    /// Why it waits or ended, as one of the words in schema/openapi.yaml.
    pub problem_code: Option<String>,
    /// Where the owner of the Discord server lets the bot in, while a token is here.
    pub invite_url: Option<String>,
    pub progress: Progress,
    /// How many private threads of the server fit, with those that are here already.
    pub private_threads_fit: i64,
    pub report: Option<Report>,
    pub created_at: i64,
    pub finished_at: Option<i64>,
}

#[derive(Serialize)]
pub(in crate::http) struct ExportDto {
    pub file_name: String,
    pub size: u64,
    /// How much of it arrived; the next part begins there.
    pub received: u64,
    /// The largest part one request takes.
    pub part_max_bytes: u64,
    /// While it is being read: the share that is done, from 0 to 1.
    pub read: Option<f64>,
    /// What it holds, once it was read.
    pub preview: Option<serde_json::Value>,
}

impl From<ExportStatus> for ExportDto {
    fn from(export: ExportStatus) -> Self {
        Self {
            file_name: export.file_name,
            size: export.size,
            received: export.received,
            part_max_bytes: PART_MAX,
            read: export.read,
            preview: export.summary.map(|summary| summary.to_json()),
        }
    }
}

#[derive(Serialize, Deserialize)]
#[serde(default)]
pub(in crate::http) struct OptionsDto {
    pub channels: Option<Vec<String>>,
    pub identity: bool,
    pub private_threads: bool,
    pub files: bool,
    pub optimize_files: bool,
    pub avatars: bool,
    pub everyone_rights: bool,
    pub check: Check,
}

impl Default for OptionsDto {
    fn default() -> Self {
        Options::default().into()
    }
}

impl From<Options> for OptionsDto {
    fn from(options: Options) -> Self {
        Self {
            channels: options
                .channels
                .map(|ids| ids.iter().map(|id| id.0.to_string()).collect()),
            identity: options.identity,
            private_threads: options.private_threads,
            files: options.files,
            optimize_files: options.optimize_files,
            avatars: options.avatars,
            everyone_rights: options.everyone_rights,
            check: options.check,
        }
    }
}

impl TryFrom<OptionsDto> for Options {
    type Error = ApiError;

    fn try_from(dto: OptionsDto) -> Result<Self, ApiError> {
        let channels = dto
            .channels
            .map(|ids| ids.iter().map(|id| snowflake(id)).collect());
        Ok(Self {
            channels: channels.transpose()?,
            identity: dto.identity,
            private_threads: dto.private_threads,
            files: dto.files,
            files_that_fit: false,
            optimize_files: dto.optimize_files,
            hosted: false,
            avatars: dto.avatars,
            everyone_rights: dto.everyone_rights,
            check: dto.check,
        })
    }
}

impl From<Status> for ImportDto {
    fn from(status: Status) -> Self {
        let (guild_id, guild_name) = status
            .guild
            .map(|(id, name)| (id.0.to_string(), name))
            .unzip();
        let (code, code_seconds_left) = status.code.unzip();
        Self {
            id: status.id.to_string(),
            origin: status.origin,
            export: status.export.map(Into::into),
            state: status.state,
            phase: status.phase,
            bot_name: status.bot_name,
            bot_of_host: status.bot_of_host,
            guild_id,
            guild_name,
            space: status.space,
            space_confirmed: status.is_settled,
            code,
            code_seconds_left,
            options: status.options.into(),
            problem: status.problem,
            problem_code: status.problem_code,
            invite_url: status.invite,
            private_threads_fit: status.private_places,
            progress: status.progress,
            report: status.report,
            created_at: status.created_at,
            finished_at: status.finished_at,
        }
    }
}

#[derive(Serialize)]
pub(super) struct ChannelDto {
    pub id: String,
    pub name: String,
    /// text, voice or forum.
    pub kind: &'static str,
    pub category: Option<String>,
    /// How many messages Discord counts; absent while it does not say.
    pub messages: Option<u64>,
    /// Absent for channels that cannot have any, and while it is not known.
    pub private_threads: Option<u64>,
    /// Somebody sees it on Discord but not its history, and will not see the copy.
    pub history_hidden: bool,
    /// One of the counts is still being made, so asking again gives more.
    pub counting: bool,
    /// It was not on Discord when something was copied from there before.
    pub is_new: bool,
}

impl From<Choice> for ChannelDto {
    fn from(choice: Choice) -> Self {
        Self {
            id: choice.id.0.to_string(),
            name: choice.name,
            kind: choice.kind,
            category: choice.category,
            messages: choice.messages,
            private_threads: choice.private_threads,
            history_hidden: choice.hides_history,
            counting: choice.is_counting,
            is_new: choice.is_new,
        }
    }
}

pub(in crate::http) fn snowflake(raw: &str) -> Result<Snowflake, ApiError> {
    Snowflake::parse(raw).ok_or(ApiError::BadRequest("that is not a Discord id"))
}
