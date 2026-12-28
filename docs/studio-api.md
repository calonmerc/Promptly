# Faster Qwen3-TTS Studio: API shapes Promptly relies on

Checked against the live `/openapi.json` (title "Faster Qwen3-TTS Studio", version 1.0) on 2026-12-27.
Default URL inside Docker: `http://faster-qwen3-tts-studio:7860`.

## Saved voices

`GET /tts/voice-profiles` returns `{"object": "list", "data": [profile, ...]}`. Fields Promptly uses:

| Field | Meaning |
|---|---|
| `id` | Stable profile id (32 hex chars). Stored as the voice id. |
| `name` | Display name (e.g. `Marlowe`) |
| `description`, `language`, `profile_type` | Shown in the cast step |
| `audio_url` | Sample audio path, e.g. `/studio/voices/{id}/audio` (WAV) |

## Speech

`POST /v1/audio/speech` (OpenAI-style). Required: `model`, `input` (1-4096 chars), `voice`.
Used: `model: "auto"`, `voice` (a profile `name`; unknown names give HTTP 400 with `{"error": {"message": ...}}`),
`instructions` (null or up to 2000 chars), `response_format: "wav"`, `seed` (0..4294967295), `language` (default `English`).
The response body is the audio (`audio/wav`).

Findings:

- `voice` accepts the saved profile **name**. Promptly sends the profile name it resolved from the saved `id`.
- `/v1/models` lists `instructions` support per model as `experimental` or `supported`. The saved voices here are
  `design` profiles, so delivery notes are sent as `instructions` and can be turned off per voice in Promptly.
- `GET /tts/status` reports `queue_depth` and a single worker, so Promptly sends one request at a time.
- `GET /v1/audio/voices` lists the built-in Qwen speakers, not saved profiles. Promptly does not use it.

## Not yet confirmed

- The exact body of an HTTP 429 and its `Retry-After` header (not triggered).
- The exact out-of-memory error body. Promptly treats any 5xx body containing "out of memory" or "CUDA" as OOM.
- Whether `instructions` audibly changes delivery for a saved design voice. It is accepted without error.
