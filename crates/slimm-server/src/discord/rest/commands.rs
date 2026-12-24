// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
//! Registering slash and context menu commands, for the server or everywhere.

use axum::extract::Request;
use axum::http::StatusCode;
use axum::routing::get;
use axum::{Json, Router};
use serde_json::{Value, json};
use slimm_discord::command::{CHAT, Command, CommandBody, read, validate};
use slimm_discord::error::{self, FieldErrors};
use slimm_discord::ids::{Kind, Snowflake};

use super::caller::{At, Caller};
use crate::discord::Discord;
use crate::discord::commands::{body_of, most_of, wire};
use crate::discord::compose::read_json;
use crate::discord::fault::{Answer, OrUnknown};
use crate::ratelimit::Class;
use crate::store::{NewCommand, StoredCommand};

pub(super) fn routes() -> Router<Discord> {
    let list = get(global::list).post(global::create).put(global::replace);
    let one = get(global::one).patch(global::edit).delete(global::delete);
    let guild_list = get(guild::list).post(guild::create).put(guild::replace);
    let guild_one = get(guild::one).patch(guild::edit).delete(guild::delete);
    Router::new()
        .route("/applications/{app}/commands", list)
        .route("/applications/{app}/commands/{command}", one)
        .route("/applications/{app}/guilds/{guild}/commands", guild_list)
        .route(
            "/applications/{app}/guilds/{guild}/commands/permissions",
            get(all_permissions),
        )
        .route(
            "/applications/{app}/guilds/{guild}/commands/{command}",
            guild_one,
        )
        .route(
            "/applications/{app}/guilds/{guild}/commands/{command}/permissions",
            get(permissions),
        )
}

/// The bot's list of commands in one scope.
struct Shelf {
    caller: Caller,
    in_guild: bool,
}

impl Shelf {
    async fn open(
        caller: Caller,
        app: Snowflake,
        guild: Option<Snowflake>,
        cost: Class,
    ) -> Answer<Self> {
        caller.charge(cost)?;
        if caller.view.ids().user(caller.view.bot()).await? != app {
            return Err(error::MISSING_ACCESS.into());
        }
        if let Some(guild) = guild {
            caller.guild(guild).await?;
        }
        Ok(Self {
            in_guild: guild.is_some(),
            caller,
        })
    }

    async fn all(&self) -> Answer<Vec<StoredCommand>> {
        let store = self.caller.view.store();
        Ok(store
            .discord_commands_of(self.caller.view.bot(), self.in_guild)
            .await?)
    }

    async fn find(&self, id: Snowflake) -> Answer<StoredCommand> {
        let found = self.caller.view.ids().find(Kind::Command, id).await?;
        let all = self.all().await?;
        let found = all.into_iter().find(|command| Some(command.id) == found);
        found.or_unknown(error::UNKNOWN_COMMAND)
    }

    async fn shown(&self, stored: &StoredCommand) -> Answer<Json<Command>> {
        Ok(Json(wire(self.caller.view.ids(), stored).await?))
    }

    async fn list(&self) -> Answer<Json<Vec<Command>>> {
        self.show_all(&self.all().await?).await
    }

    async fn show_all(&self, stored: &[StoredCommand]) -> Answer<Json<Vec<Command>>> {
        let mut shown = Vec::with_capacity(stored.len());
        for command in stored {
            shown.push(wire(self.caller.view.ids(), command).await?);
        }
        Ok(Json(shown))
    }

    async fn create(&self, request: Request) -> Answer<(StatusCode, Json<Command>)> {
        let body = one_body(request).await?.loosened();
        let mut wrong = FieldErrors::default();
        validate(&body, "", &mut wrong);
        wrong.done()?;
        let new = stored_form(&body)?;
        let mut names: Vec<_> = self
            .all()
            .await?
            .into_iter()
            .map(|c| (c.kind, c.name))
            .collect();
        names.retain(|known| *known != (new.kind, new.name.clone()));
        names.push((new.kind, new.name.clone()));
        room_for(&names)?;
        let store = self.caller.view.store();
        let put = store.put_discord_command(self.caller.view.bot(), self.in_guild, &new);
        let (stored, fresh) = put.await?;
        let status = if fresh {
            StatusCode::CREATED
        } else {
            StatusCode::OK
        };
        Ok((status, self.shown(&stored).await?))
    }

    async fn replace(&self, request: Request) -> Answer<Json<Vec<Command>>> {
        let sent: Vec<Value> = read_json(request).await?;
        let mut wrong = FieldErrors::default();
        let mut bodies = Vec::with_capacity(sent.len());
        for (at, sent) in sent.into_iter().enumerate() {
            let read = read(sent, &at.to_string(), &mut wrong);
            bodies.extend(read.map(CommandBody::loosened));
        }
        // Without one of them the others would be checked at a wrong place.
        std::mem::take(&mut wrong).done()?;
        let mut names = Vec::new();
        for (at, body) in bodies.iter().enumerate() {
            validate(body, &at.to_string(), &mut wrong);
            let name = (
                i64::from(body.kind.unwrap_or(CHAT)),
                body.name.clone().unwrap_or_default(),
            );
            if names.contains(&name) {
                let said = "Application command names must be unique";
                let code = "APPLICATION_COMMANDS_DUPLICATE_NAME";
                wrong.add(&format!("{at}.name"), code, said);
            }
            names.push(name);
        }
        wrong.done()?;
        room_for(&names)?;
        let new = bodies.iter().map(stored_form).collect::<Answer<Vec<_>>>()?;
        let store = self.caller.view.store();
        let put = store.replace_discord_commands(self.caller.view.bot(), self.in_guild, &new);
        self.show_all(&put.await?).await
    }

    async fn edit(&self, id: Snowflake, request: Request) -> Answer<Json<Command>> {
        let before = self.find(id).await?;
        let change = one_body(request).await?;
        let body = merged(&body_of(&before), &change)?.loosened();
        let mut wrong = FieldErrors::default();
        validate(&body, "", &mut wrong);
        wrong.done()?;
        let store = self.caller.view.store();
        if !store
            .edit_discord_command(before.id, &stored_form(&body)?)
            .await?
        {
            let said = "Application command names must be unique";
            let code = "APPLICATION_COMMANDS_DUPLICATE_NAME";
            return Err(FieldErrors::one("name", code, said).into());
        }
        let after = store.discord_command(before.id).await?;
        self.shown(&after.or_unknown(error::UNKNOWN_COMMAND)?).await
    }

    async fn delete(&self, id: Snowflake) -> Answer<StatusCode> {
        let found = self.find(id).await?;
        self.caller
            .view
            .store()
            .delete_discord_command(found.id)
            .await?;
        Ok(StatusCode::NO_CONTENT)
    }
}

async fn one_body(request: Request) -> Answer<CommandBody> {
    let mut wrong = FieldErrors::default();
    let body = read(read_json(request).await?, "", &mut wrong);
    wrong.done()?;
    Ok(body.unwrap_or_default())
}

fn stored_form(body: &CommandBody) -> Answer<NewCommand> {
    // The number belongs to the row and the library may send any.
    let body = CommandBody {
        id: None,
        ..body.clone()
    };
    Ok(NewCommand {
        kind: i64::from(body.kind.unwrap_or(CHAT)),
        name: body.name.clone().unwrap_or_default(),
        body: serde_json::to_string(&body).map_err(anyhow::Error::from)?,
    })
}

/// `change` over `before`: what an edit leaves out stays, and the kind always does.
fn merged(before: &CommandBody, change: &CommandBody) -> Answer<CommandBody> {
    let read = |body: &CommandBody| serde_json::to_value(body).map_err(anyhow::Error::from);
    let mut all = read(before)?;
    if let (Value::Object(all), Value::Object(change)) = (&mut all, read(change)?) {
        all.extend(change.into_iter().filter(|(name, _)| name != "type"));
    }
    Ok(serde_json::from_value(all).map_err(anyhow::Error::from)?)
}

fn room_for(names: &[(i64, String)]) -> Answer<()> {
    let count = |kind: i64| names.iter().filter(|(of, _)| *of == kind).count();
    match [1, 2, 3]
        .into_iter()
        .find(|kind| count(*kind) > most_of(*kind))
    {
        Some(_) => Err(error::TOO_MANY_COMMANDS.into()),
        None => Ok(()),
    }
}

mod global {
    use super::{Answer, At, Caller, Class, Command, Json, Request, Shelf, Snowflake, StatusCode};

    type App = At<Snowflake>;
    type One = At<(Snowflake, Snowflake)>;

    async fn open(caller: Caller, app: Snowflake, cost: Class) -> Answer<Shelf> {
        Shelf::open(caller, app, None, cost).await
    }

    pub(super) async fn list(caller: Caller, At(app): App) -> Answer<Json<Vec<Command>>> {
        open(caller, app, Class::AuthedRead).await?.list().await
    }

    pub(super) async fn create(
        caller: Caller,
        At(app): App,
        request: Request,
    ) -> Answer<(StatusCode, Json<Command>)> {
        open(caller, app, Class::Write).await?.create(request).await
    }

    pub(super) async fn replace(
        caller: Caller,
        At(app): App,
        request: Request,
    ) -> Answer<Json<Vec<Command>>> {
        open(caller, app, Class::Write)
            .await?
            .replace(request)
            .await
    }

    pub(super) async fn one(caller: Caller, At((app, id)): One) -> Answer<Json<Command>> {
        let shelf = open(caller, app, Class::AuthedRead).await?;
        shelf.shown(&shelf.find(id).await?).await
    }

    pub(super) async fn edit(
        caller: Caller,
        At((app, id)): One,
        request: Request,
    ) -> Answer<Json<Command>> {
        open(caller, app, Class::Write)
            .await?
            .edit(id, request)
            .await
    }

    pub(super) async fn delete(caller: Caller, At((app, id)): One) -> Answer<StatusCode> {
        open(caller, app, Class::Write).await?.delete(id).await
    }
}

mod guild {
    use super::{Answer, At, Caller, Class, Command, Json, Request, Shelf, Snowflake, StatusCode};

    type Place = At<(Snowflake, Snowflake)>;
    type One = At<(Snowflake, Snowflake, Snowflake)>;

    async fn open(
        caller: Caller,
        (app, guild): (Snowflake, Snowflake),
        cost: Class,
    ) -> Answer<Shelf> {
        Shelf::open(caller, app, Some(guild), cost).await
    }

    pub(super) async fn list(caller: Caller, At(place): Place) -> Answer<Json<Vec<Command>>> {
        open(caller, place, Class::AuthedRead).await?.list().await
    }

    pub(super) async fn create(
        caller: Caller,
        At(place): Place,
        request: Request,
    ) -> Answer<(StatusCode, Json<Command>)> {
        open(caller, place, Class::Write)
            .await?
            .create(request)
            .await
    }

    pub(super) async fn replace(
        caller: Caller,
        At(place): Place,
        request: Request,
    ) -> Answer<Json<Vec<Command>>> {
        open(caller, place, Class::Write)
            .await?
            .replace(request)
            .await
    }

    pub(super) async fn one(caller: Caller, At((app, at, id)): One) -> Answer<Json<Command>> {
        let shelf = open(caller, (app, at), Class::AuthedRead).await?;
        shelf.shown(&shelf.find(id).await?).await
    }

    pub(super) async fn edit(
        caller: Caller,
        At((app, at, id)): One,
        request: Request,
    ) -> Answer<Json<Command>> {
        open(caller, (app, at), Class::Write)
            .await?
            .edit(id, request)
            .await
    }

    pub(super) async fn delete(caller: Caller, At((app, at, id)): One) -> Answer<StatusCode> {
        open(caller, (app, at), Class::Write)
            .await?
            .delete(id)
            .await
    }
}

/// Nobody has narrowed a command here yet, so there is never anything to list.
async fn all_permissions(
    caller: Caller,
    At((app, guild)): At<(Snowflake, Snowflake)>,
) -> Answer<Json<Value>> {
    Shelf::open(caller, app, Some(guild), Class::AuthedRead).await?;
    Ok(Json(json!([])))
}

async fn permissions(
    caller: Caller,
    At((app, guild, id)): At<(Snowflake, Snowflake, Snowflake)>,
) -> Answer<Json<Value>> {
    let shelf = Shelf::open(caller, app, Some(guild), Class::AuthedRead).await?;
    if id != app && shelf.find(id).await.is_err() {
        // A global command may be asked about here too.
        let global = Shelf {
            in_guild: false,
            caller: shelf.caller,
        };
        global.find(id).await?;
    }
    Err(error::UNKNOWN_COMMAND_PERMISSIONS.into())
}
