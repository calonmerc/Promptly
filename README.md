# Promptly

A podcast about anything, on demand.

Promptly turns a pasted script (nearly any format, usually AI-written, one voice or many) into a finished podcast episode, using a local [Faster Qwen3-TTS Studio](docs/studio-api.md) for the voices. It can also publish episodes to an RSS feed on any S3-compatible storage.

Design and build phases: [PLAN.md](PLAN.md). Rules for coding agents: [AGENTS.md](AGENTS.md).

## What it does

1. Paste a script and pick a show (or "one-off").
2. An AI endpoint of your choice splits it into characters and lines. Only speech cleanup is allowed (numbers, acronyms, symbols); intros and descriptions are never spoken.
3. Pick a saved Studio voice for each character and preview it on a real line.
4. Review and edit lines, pauses, delivery notes and cues. Changed wording is highlighted.
5. Generate: each line is recorded, then stitched with overlap, intro, outro and cues into an MP3 (44.1 kHz stereo, 128 kbps, -16 LUFS) with ID3 tags and a generated cover.
6. Redo any line and re-stitch. Every finished MP3 is a version.
7. Publish a version to the show's RSS feed (or the shared one-offs feed). Nothing is published until you click Publish.

Each episode has a **Details** page (click its title in the list) for its title, author, author email, explicit flag and cover style. Anything left blank is inherited: an episode in a show uses the show's value, and if the show doesn't set it either, the system defaults (the one-offs settings). One-offs use the system defaults directly. The resolved values feed the MP3 tags, the cover and the feed item.

There is no login. Run it on a private network (Tailscale) only.

## Running with Docker

The image is `ghcr.io/calonmerc/promptly` (built by GitHub Actions on every push to `main`, tagged `latest` and with the commit SHA). It needs:

- A writable folder on the host for `/data`. Everything persistent lives there: database, recordings, versions, clips, covers and the generated secret key. Use a bind mount.
- A reachable [Faster Qwen3-TTS Studio](docs/studio-api.md), set through `STUDIO_URL`.
- An OpenAI-compatible AI endpoint (entered in Settings, not as an environment variable).

Example `docker-compose.yml` service (adapt paths, user, network and ports to your setup):

```yaml
services:
  promptly:
    image: ghcr.io/calonmerc/promptly:latest
    restart: unless-stopped
    user: "1000:1000"            # any user that can write to the data folder
    ports:
      - "4747:4747"
    environment:
      - PHX_HOST=localhost       # the host name you use in the browser
      - PORT=4747
      - STUDIO_URL=http://studio-host:7860
      - DATA_DIR=/data
    volumes:
      - ./promptly-data:/data
    healthcheck:
      test: ["CMD", "curl", "-fsS", "http://localhost:4747/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 20s
```

Or with plain `docker run`:

```sh
docker run -d --name promptly --restart unless-stopped \
  --user 1000:1000 -p 4747:4747 \
  -e PHX_HOST=localhost -e STUDIO_URL=http://studio-host:7860 \
  -v "$PWD/promptly-data:/data" \
  ghcr.io/calonmerc/promptly:latest
```

Put Promptly on the same Docker network as the Studio if you want to use the Studio's container name in `STUDIO_URL`.

| Variable | Default | Meaning |
|---|---|---|
| `PORT` | `4747` | HTTP port inside the container |
| `PHX_HOST` | `localhost` | Host name browsers use. LiveView accepts `http://$PHX_HOST:$PORT` and `http://$PHX_HOST` |
| `CHECK_ORIGIN` | none | Extra allowed origins, comma separated (for example a reverse proxy name) |
| `STUDIO_URL` | `http://localhost:7860` | Where the Studio is, as seen from the container. Can also be changed in Settings |
| `DATA_DIR` | `/data` | Persistent folder |
| `SECRET_KEY_BASE` | generated | If unset, generated on first start and saved in `DATA_DIR` |

Migrations run on start. There is no login: run Promptly on a private network (a VPN such as Tailscale, or behind your own authentication), never directly on the internet.

Open `http://<PHX_HOST>:4747`, then go to **Settings** and fill in:

- **AI endpoint:** any OpenAI-compatible base URL, API key and model.
- **Studio:** URL and the optional API key.
- **S3 (only to publish):** endpoint, region, bucket, access key, secret key, public base URL and key prefix. Keys are stored in the database and are never shown again in full.

### Storage requirements for publishing

The public base URL must serve objects anonymously and support `HEAD` and byte-range requests. Promptly sends no ACLs, so the bucket (or the CDN in front of it) must allow public reads by itself. Only path-style S3 requests are used, and object keys use only `A-Z a-z 0-9 . _ - /`. The owner email you enter on a show is visible in its public feed.

## API

A JSON REST API drives the same pipeline as the UI. Base URL `/api/v1`, for example `http://localhost:4747/api/v1`.

- OpenAPI 3 spec (generated from the code): `/api/openapi.json`
- Swagger UI: `/api/docs` (Swagger UI is bundled in `priv/static/swagger-ui`, so it works without internet access)

**There is no authentication.** Same trust model as the UI: reach it only over a private network (Tailscale) or behind your own authentication. Never expose it to the internet.

| Method and path | What it does |
|---|---|
| `GET /shows` | Shows, episode counts and the voices remembered per character |
| `POST /episodes` | Send a script; the pipeline runs in the background (`202`) |
| `GET /episodes` | List episodes. Filters: `show` (slug or id), `one_off`, `status`, `pipeline`; paging: `limit` (default 50, max 200), `offset` |
| `GET /episodes/{id}` | One episode in full. `?include=lines` adds the lines |
| `PUT /episodes/{id}/script` | Replace the script and analyze it again from scratch in the background (`202`; `409` if the episode is being processed). Nothing changes if the analysis fails |
| `POST /episodes/{id}/continue` | Resume a `waiting` or `failed` pipeline (`202`; `409` if it is still running) |
| `POST /episodes/{id}/publish` | Publish the latest (or `{"version_id": n}`) version. Synchronous |
| `DELETE /episodes/{id}/publish` | Unpublish |

Errors always look like `{"error": {"code": "not_found", "message": "..."}}`. Statuses: `404` unknown show, episode or version; `409` conflict (already running, not published, nothing rendered yet); `422` invalid request, private show or S3 not configured; `502` the storage server failed.

### Send a script

Remembered voices are kept per show (and shared across shows). If every character of the script has a remembered voice, the episode goes through unattended; otherwise it stops and waits for you.

```sh
curl -sS http://localhost:4747/api/v1/shows
curl -sS -X POST http://localhost:4747/api/v1/episodes \
  -H 'content-type: application/json' \
  -d '{"script": "MARA: Welcome back!\nTHEO: Today: binoculars.", "show": "backyard-astronomy"}'
```

Body fields: `script` (required), `show` (slug or numeric id; leave out for a one-off), `auto_render` (default `true`), `auto_publish` (default `false`; implies rendering and needs a publishable show and S3 in Settings), `drop_unmatched_cues` (default `false`: a cue with no clip makes the pipeline wait).

**One call: send a script and publish it automatically**

```sh
curl -sS -X POST http://localhost:4747/api/v1/episodes \
  -H 'content-type: application/json' \
  -d '{"script": "MARA: Welcome back!\nTHEO: Today: binoculars.", "show": "backyard-astronomy", "auto_publish": true, "drop_unmatched_cues": true}'
```

### Follow it, list, continue, publish

```sh
# Poll one episode (watch "status" and "pipeline"; "pipeline_note" explains a wait or failure)
curl -sS http://localhost:4747/api/v1/episodes/12
curl -sS 'http://localhost:4747/api/v1/episodes/12?include=lines'

# List: newest first, optionally filtered
curl -sS 'http://localhost:4747/api/v1/episodes?show=backyard-astronomy&pipeline=waiting&limit=20'
curl -sS 'http://localhost:4747/api/v1/episodes?one_off=true&status=rendered'

# Replace the script and re-analyze (lines and recordings are replaced; versions and what is
# published stay; same-named characters keep their voice and any edits you made)
curl -sS -X PUT http://localhost:4747/api/v1/episodes/12/script \
  -H 'content-type: application/json' -d '{"script": "MARA: Welcome back!\nTHEO: Today: telescopes."}'

# Resume after assigning voices in the UI
curl -sS -X POST http://localhost:4747/api/v1/episodes/12/continue \
  -H 'content-type: application/json' -d '{"auto_publish": true}'

# Publish by hand (latest version, or a chosen one), and unpublish
curl -sS -X POST http://localhost:4747/api/v1/episodes/12/publish
curl -sS -X POST http://localhost:4747/api/v1/episodes/12/publish \
  -H 'content-type: application/json' -d '{"version_id": 7}'
curl -sS -X DELETE http://localhost:4747/api/v1/episodes/12/publish
```

### Statuses and pipeline states

`status` is the stage of the episode: `draft`, `analyzed` (characters and lines extracted), `cast` (voices chosen), `reviewed` (ready to render), `rendered` (has an MP3).

`pipeline` is the background worker:

| `pipeline` | Meaning |
|---|---|
| `running` | Working: analyzing, casting, rendering or publishing |
| `waiting` | A person is needed: a character has no remembered voice, or a cue has no clip. `pipeline_note` says which. Fix it in the UI, then call `continue` |
| `failed` | Something broke (`pipeline_note` says what). Call `continue` to retry |
| `done` | Finished: rendered, and published if asked |
| `null` | The episode is driven by hand in the UI |

## Development

Needs Elixir 1.19, Erlang/OTP 28 and ffmpeg.

```sh
mix setup
mix phx.server       # http://localhost:4000
mix test             # no network; outside services are mocked
```

Before every commit: `mix format`, `mix compile --warnings-as-errors`, `mix test`.

## License

[GNU Affero General Public License v3.0](LICENSE)
