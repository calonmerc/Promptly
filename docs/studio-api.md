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
Used: `model: "auto"`, `voice`, `instructions` (null or up to 2000 chars), `response_format: "wav"`,
`seed` (0..4294967295). Optional: `language` (default `English`), `speed`, `temperature` and others (not used).
The response body is the audio (`audio/wav`, 24 kHz; the seed used comes back in the `x-qwen-seed` header).
`Promptly.TTS.Studio` sends one request at a time with a 10 minute receive timeout and no automatic retries.

Findings (checked by hand against the live Studio on 2026-12-27):

- `voice` accepts the saved profile **id** (32 hex chars) as well as the **name**. With the same seed, id and name
  gave byte-identical audio. Promptly sends the id. Unknown values give HTTP 400
  `{"error": {"message": "Unknown voice 'x'. Choose a Qwen speaker or a saved profile.", ...}}`.
  Names can contain spaces and punctuation (`Operator - maybe?`), which is another reason to use the id.
- `input` over 4096 characters gives an error (`string_too_long`); Promptly rejects it before sending and splits
  longer text with `Promptly.TTS.Chunker`.
- A fixed `seed` is deterministic: the same voice, text and seed gave identical bytes twice.
- `instructions` is accepted for saved `design` voices and **does change the output** (different bytes and a
  different duration for the same text and seed: 2.16 s with "Whispering, very sad and slow." vs 2.08 s without).
  How much it changes the delivery was not judged by ear. `/v1/models` marks instructions support per model as
  `experimental`, so Promptly lets Kyle switch it off per voice.
- `GET /tts/status` returns `state`, `queue_depth` and `queue` (`workers: 1`, `capacity: 8`), so Promptly sends one
  request at a time. Promptly uses it as the connectivity check.
- `GET /v1/audio/voices` lists the built-in Qwen speakers, not saved profiles. Promptly does not use it.
- `audio_url` on a profile is a path on the Studio (`/studio/voices/{id}/audio`); a browser on Kyle's devices cannot
  resolve the Docker hostname, so Promptly does not link to it.

## Error handling in `Promptly.TTS.Studio`

| Response | Result |
|---|---|
| HTTP 429 | `{:error, {:rate_limited, seconds}}` from `Retry-After` (5 when missing or not a number) |
| Any error body containing "out of memory" or "CUDA" | `{:error, {:out_of_memory, message}}` |
| Other non-200 | `{:error, {:http, status, body}}` |
| Network failure | `{:error, {:transport, reason}}` |
| Input over 4096 characters, empty input or no voice | `{:error, {:http, 422, message}}`, nothing sent |

## Not yet confirmed

- The exact body of an HTTP 429 and its `Retry-After` header (not triggered; the 429 and out-of-memory handling is
  only covered by stubbed tests).
- The exact out-of-memory error body.
- Whether `instructions` audibly improves delivery for a saved design voice (it changes the audio; nobody has listened).
