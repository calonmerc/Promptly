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
