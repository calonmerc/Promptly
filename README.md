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

## Setup on Unraid

Promptly runs as the `promptly` service in the existing `ai` compose stack. The image is `ghcr.io/calonmerc/promptly` (built by GitHub Actions on every push to `main`).

The service definition to add to `/mnt/user/appdata/compose/ai/docker-compose.yml`:

```yaml
  promptly:
    image: ghcr.io/calonmerc/promptly:latest
    container_name: promptly
    user: "99:100"
    restart: unless-stopped
    networks:
      - dockernet
    ports:
      - "4747:4747"
    environment:
      - TZ=America/Chicago
      - PHX_HOST=tower
      - PORT=4747
      - STUDIO_URL=http://faster-qwen3-tts-studio:7860
      - DATA_DIR=/data
      # - CHECK_ORIGIN=http://other-name:4747   # optional, extra allowed origins (comma separated)
      # - SECRET_KEY_BASE=...                  # optional; generated on first start and saved in /data
    volumes:
      - /mnt/user/appdata/promptly:/data
    healthcheck:
      test: ["CMD", "curl", "-fsS", "http://localhost:4747/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 20s
```

Open `http://tower:4747`, then go to **Settings** and fill in:

- **AI endpoint:** any OpenAI-compatible base URL, API key and model.
- **Studio:** URL (default `http://faster-qwen3-tts-studio:7860`) and the optional key.
- **S3:** endpoint, region, bucket, access key, secret key, public base URL and key prefix. Keys are stored in the database and are never shown again in full.

Everything persistent (database, recordings, versions, clips, covers, the generated secret key) lives in `/data`, bind mounted from `/mnt/user/appdata/promptly`.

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
