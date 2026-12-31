# Adding one of our bots

slim-m comes with ready-made bots, such as Greeter, Starboard and Feeds.
You run them yourself with Docker, and the app writes the file for it.

## What you need

- The right to manage the Space (MANAGE_SERVER).
- A computer that stays on and has Docker.
  A bot answers only while it runs, and it needs no open port.
- A Space with an https address.
  A bot sends its token over https only, also when it runs on the same machine as the Space, and `localhost` inside a container is the container itself.

## Step by step

1. Open Space settings, Modules and bots, Bots, press "Create bot", and choose the bot under "Ready-made".
   Its name and permissions are filled in, and you can change both.
2. Fill in what the bot asks for, if anything, and press Create bot.
   The address of a service on the same machine is that machine's address in your network, not `localhost`.
3. Press "Copy compose file" or "Save", and put the file into a new folder as `compose.yaml`.
4. Run `docker compose up -d` in that folder.
5. Do what the last line of the card says, for example type `!welcome here`.

The file is shown once, because the server keeps only a hash of the token.
If you lose it, use "Re-issue token" on the bot and choose which bot it is; the old token stops working.

## The file

```yaml
services:
  greeter:
    image: ghcr.io/slim-m-org/slim-bots/greeter:0.32
    restart: unless-stopped
    environment:
      SLIMM_URL: "https://your.space"
      SLIMM_BOT_TOKEN: "slimbot_..."
    volumes: ["greeter:/data"]
    read_only: true
    tmpfs: ["/tmp"]
    cap_drop: [ALL]
    security_opt: ["no-new-privileges:true"]
volumes:
  greeter:
```

The image is built and signed by the release workflow of slim-bots, whose [readme](https://github.com/Slim-m-org/slim-bots#add-one-of-these-bots) shows how to check the signature.
The bot runs as an ordinary user, can write only to `/data` and `/tmp`, and keeps what it remembers in the volume.
**The file holds the token, so treat it like a password**: keep it out of a public repository and off a shared drive.
Give each bot its own folder, or put several services into one file.
More settings are in the bot's own readme in [slim-bots](https://github.com/Slim-m-org/slim-bots/tree/main/bots); add them under `environment`.
Write `$$` where a value has a `$`, because compose reads a single one as a variable.

## Looking after it

| To | Run in the folder |
| --- | --- |
| see what it says | `docker compose logs -f` |
| see whether it is connected | `docker compose ps`, which says `healthy` |
| update it | `docker compose pull && docker compose up -d` |
| stop it | `docker compose down`; adding `-v` also deletes what it remembers |

## When it does not answer

- The log says "token rejected": the token was revoked or re-issued, so the file needs the new one.
- The bot is online and silent in one channel: it cannot see that channel.
  A private channel needs the bot added to it, like any member.
- The bot refuses to start and names a setting: add it under `environment` and run `docker compose up -d` again.

## Your own program

For a bot you write, choose "Your own" and take the token or the `.env` lines.
[building-bots.md](building-bots.md) explains the rest.
To run it in a container, build a small image instead of installing the libraries at every start:

```dockerfile
FROM python:3.12-slim
RUN useradd --uid 10001 --no-create-home bot && install -d -o bot -g bot /data
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY bot.py .
ENV PYTHONUNBUFFERED=1 SLIMM_DB_PATH=/data/bot.db
USER bot
CMD ["python", "bot.py"]
```

`USER` keeps the program from running as root, and without `PYTHONUNBUFFERED` its messages can stay out of `docker compose logs`.
Use the file above with `build: .` in place of `image:`.

## A bot you already have on Discord

Existing Discord bots also work here with a changed address: choose "Your own" and give the bot the "Discord token" and the "Discord API" address.
[discord-compat/guide.md](../discord-compat/guide.md#what-your-bots-need) has the details.
