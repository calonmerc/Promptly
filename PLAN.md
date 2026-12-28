# Promptly: build plan

> A podcast about anything, on demand.

Promptly turns a pasted script (nearly any format, usually AI-written, one voice or many) into a finished podcast episode using the local Faster Qwen3-TTS Studio.

Read `AGENTS.md` first. Work the phases in order without stopping for review. Stop only when blocked or when a decision is not covered here. Commit and push at the end of each phase.

## Decisions

| Area | Decision |
|---|---|
| App | Elixir, Phoenix LiveView, single container |
| Database | SQLite in the app's data folder |
| License | AGPL-3.0-only, public repo `calonmerc/promptly` |
| AI endpoint | Any OpenAI-compatible endpoint; base URL, key and model set in Settings |
| Wording | Speech cleanup only (numbers, acronyms, symbols, pronunciation) |
| Non-dialogue text (intros, descriptions) | Never spoken; used for voices and show notes |
| Voices | Only voices saved in Studio; picks are remembered |
| Review | Edit speaker, text, pause and delivery note; preview a voice; redo one line |
| Overlap | Allowed when an interjection calls for it |
| Pronunciation | One shared list, plus a list per show |
| Episodes | Belong to a show, or are one-offs |
| Music and SFX | Uploaded clips now; AI generation later |
| Output | MP3 with title, show notes and cover |
| Cover art | Generated from a text template |
| Versions | Each finished MP3, with the script and AI responses that made it |
| Publishing | RSS per published show, plus one shared one-offs feed; S3-compatible storage |
| Publish trigger | Only when Kyle clicks Publish; unpublish is possible |
| Private shows | No feed |
| Access | Tailnet only, no login |
| Deployment | GitHub Actions builds to GHCR; runs in the Unraid `ai` stack |

## Defaults picked for Kyle (veto before starting)

1. Commits go straight to `main`.
2. Background jobs use Oban with its SQLite (Lite) engine.
3. The agent adds the service to the `ai` compose file but does not start or restart the stack.
4. Host port `4747`.
5. Review also lets Kyle add, delete and reorder lines.
6. Overlap is at most 600 ms, and only between different speakers.
7. Only the current recording of each line is kept; replaced ones are deleted.
8. Final audio: MP3, 44.1 kHz stereo, 128 kbps, -16 LUFS, true peak at most -1 dBTP.
9. Shows number their episodes automatically.
10. The page footer links to the source repo.

## User flow

1. **New episode:** paste a script, choose a show or "one-off".
2. **Analyze:** the AI returns a title, summary, show notes, characters and ordered lines.
3. **Cast:** for each character, show the AI's description and its sound-only voice description, and ask which saved voice to use. Preview on a real line from the script. Preselect remembered picks. Characters can be edited here, and the voice descriptions rewritten. Two voices that sound alike are flagged before any audio is made.
4. **Review:** edit lines, pauses, delivery notes and cues. Highlight every line where the spoken text differs from the source.
5. **Generate:** record line by line with live progress, then stitch.
6. **Listen:** redo any line and re-stitch. Each finished MP3 is a new version.
7. **Publish:** for publishable shows and one-offs.

**Replace script:** at any point before publishing, the script can be replaced (cast page or `PUT /episodes/{id}/script`) and is analyzed again from scratch. Lines, line edits, recordings, title, summary and show notes are replaced. Versions and publications are kept. Characters with the same name keep their voice pick; characters edited by hand keep all their edits. A failed analysis changes nothing.

## Architecture

Contexts: `Settings`, `Analysis`, `Voices`, `Episodes`, `Rendering`, `Library`, `Shows`, `Publishing`.

Put each outside service behind a behaviour so tests can mock it: AI endpoint, TTS, audio source (uploads now, AI generation later), object storage. `ffmpeg` does all audio work.

Everything persistent lives under `DATA_DIR` (`/data` in the container): database, recordings, versions, clips, covers.

### Data model

- `settings`: AI endpoint, Studio, S3, one-offs feed details
- `shows`: name, slug, description, author, owner email, category, language, explicit flag, publishable flag, cover style, intro clip, outro clip
- `cast_memory`: character name, show (optional), voice id. A show's pick beats the shared one.
- `pronunciations`: show (optional), term, spoken form. A show's entry beats the shared one.
- `clips`: name, kind (intro, outro, sfx, music), file, duration, cue names
- `episodes`: show (optional), number, title, summary, show notes, source script
- `ai_responses`: episode, model, request, raw response, parsed result
- `characters`: episode, name, description, personality, sound-only voice description, four voice traits (age, pitch, tone, pace), voice id, edited flag
- `lines`: episode, position, kind (speech or cue), character, source text, spoken text, delivery note, gap in ms, clip
- `recordings`: the current audio for a line, with voice, text, delivery note and seed
- `versions`: episode, number, MP3, cover, immutable snapshot (script, AI responses, lines, cast)
- `publications`: episode, published version, stable GUID, object keys, date

## AI analysis

Ask for structured JSON: `title`, `summary`, `show_notes`, `characters[]` (name, description, personality) and `lines[]` (kind, character, source_text, spoken_text, delivery, gap_ms).

Rules for the system prompt:

- `source_text` is copied exactly from the script.
- `spoken_text` may only expand or respell things for speech. Never add, drop, reorder or paraphrase words. Keep fillers such as "uh".
- Speaker labels are never spoken. Stage directions become delivery notes or cues.
- Text that is not dialogue is context only.
- `gap_ms` is the pause before a line: usually 150 to 500, up to 3000. Negative (down to -600) means this speaker cuts in.
- A single-speaker script is split at natural paragraph or sentence breaks.

Do not trust the model to follow these. Check in code:

- Every `source_text` appears in the script, in order.
- Report any script text that no line covers, so a dropped line is visible in review.
- Show a word diff wherever `spoken_text` differs from `source_text`.
- Validate the JSON, and retry once with the errors.

Use `json_schema` response format when the endpoint supports it, then fall back to `json_object`, then to extracting JSON from text. If a long script gets truncated, split it on speaker turns and carry the character list forward.

### Voice descriptions

A second AI request, after the characters are known, writes a sound-only voice description for every speaking character, all in one request so the model sees the whole cast. Each character gets four traits from fixed lists (age, pitch, tone, pace) plus one or two sentences about how the voice sounds, with nothing about looks, role or story.

Do not trust the model to keep voices apart. Check in code:

- Every pair of speakers must differ on at least three of the four traits (any different value counts).
- If a pair does not, send the problems back to the model once.
- Pairs still too alike after that are warnings on the episode, not errors. Two characters whose traits were both set by hand are warnings only.
- Characters edited by hand are sent as fixed and never changed. If this step fails, the analysis still succeeds, with a warning.

The cast page repeats the check live while a trait is edited, warns when two speakers have the same saved voice picked, and has a button to rewrite all voice descriptions.

Settings has a "Test connection" button and lists models from `GET /models`.

## Speech generation (Faster Qwen3-TTS Studio)

Default URL inside Docker: `http://faster-qwen3-tts-studio:7860`. From Kyle's devices it is `tower:7860`. The live `/openapi.json` is the source of truth; confirm everything below against it.

- Saved voices: `GET /tts/voice-profiles`
- Speech: `POST /v1/audio/speech` with `model`, `voice` (saved voice id), `input`, `instructions` (delivery note), `response_format: "wav"`, `seed`
- `input` is limited to 4096 characters; split longer lines at sentence ends.
- `instructions` is experimental with saved voices. Test it, and let it be switched off per voice.
- Optional bearer key (`QWEN_STUDIO_API_KEY` on the Studio side).
- One request at a time. On HTTP 429, honor `Retry-After`. Use generous timeouts.
- GPU memory is tight and may be shared with llama-swap. Show out-of-memory errors plainly and let the job resume where it stopped.

Apply the pronunciation lists only to the text sent to TTS, never to the stored script or show notes.

## Stitching

- Each line starts at the previous line's end plus `gap_ms`; negative values mix the two.
- Add the intro, outro and cue clips. A cue is matched to a clip by name; unmatched cues appear in review to be assigned or dropped, and the choice is remembered.
- Normalize loudness in two passes.
- Embed ID3 title, show, author, episode number, show notes and cover.
- Must handle at least 300 lines without hitting command-line length limits.

## Cover art

3000 x 3000 JPEG, RGB, no alpha. Draw the episode title and show name over the show's background style. Use only openly licensed fonts, included in the image.

## Publishing

Settings: S3 endpoint, region, bucket, access key, secret key, public base URL, key prefix. It must work with any S3-compatible service. The public URL must serve objects anonymously and support HEAD and byte-range requests.

- One RSS 2.0 feed with iTunes tags per publishable show, plus one shared one-offs feed with its own title, description, author, category and cover.
- Channel: title, description, language, `itunes:image`, `itunes:category`, `itunes:explicit`, author and owner.
- Item: title, description, `pubDate`, `itunes:duration`, a GUID that never changes, and `enclosure` with URL, length and type.
- Every published version gets a new enclosure URL, and changed artwork gets a new filename.
- A new version does not replace the published one until Kyle publishes it.
- Unpublish removes the item, rewrites the feed and deletes the objects.
- Warn in the UI that the owner email is visible in a public feed.
- Check the current Apple Podcasts requirements before implementing.

Submitting feeds to podcast directories is out of scope.

## API (added by Kyle after phase 9 was planned)

A REST API under `/api/v1`, described by an OpenAPI 3 document generated from code (`open_api_spex`): spec at `/api/openapi.json`, Swagger UI at `/api/docs`. Same trust model as the UI: no login, private network only.

- `PUT /episodes/{id}/script` replaces the script and analyzes it again in the background (`409` while the episode is being processed). The pipeline then carries on as for a new episode.
- `POST /episodes` sends a script (show by slug or id, or a one-off). With `auto_render` (default true) it runs the whole flow in the background: analyze, cast from remembered voices, review, render. `auto_publish` (default false) also publishes the rendered version.
- It stops, with `pipeline: "waiting"` and a plain note, when a character has no remembered voice or a cue has no clip (unless `drop_unmatched_cues`). `POST /episodes/{id}/continue` resumes it.
- `GET /episodes` (all, or filtered by show, one-off, status, pipeline), `GET /episodes/{id}`, `GET /shows` (with remembered casts).
- `POST` and `DELETE /episodes/{id}/publish` publish and unpublish. Publishing is still only ever done on request.

## Deployment

- Image: `ghcr.io/calonmerc/promptly`, tagged `latest` and the commit SHA.
- CI on pushes to `main`: format check, compile with warnings as errors, tests, then build and push.
- If the GHCR package is private after the first publish, ask Kyle to make it public.
- Add a `promptly` service to the `ai` stack in `/mnt/user/appdata/compose/ai`. Back up the file first and change nothing else. If you cannot reach it, ask Kyle to mount it.
- Bind mount `/mnt/user/appdata/promptly` to `/data`. No named volumes.
- Network `dockernet`, restart `unless-stopped`, health check, `TZ=America/Chicago`, run as `99:100`.
- Environment: `PHX_HOST=tower`, `PORT`, `STUDIO_URL`, `DATA_DIR`, optional `CHECK_ORIGIN`. LiveView must accept `http://tower:4747`.
- If `SECRET_KEY_BASE` is unset, generate it on first start and save it in `/data`.
- Run migrations on start.
- API and S3 keys are entered in Settings, stored in the database and never shown again in full.

## Phases

| Phase | Work | Done when |
|---|---|---|
| 0. Preflight | Check Elixir, ffmpeg, SSH push, Studio `/openapi.json`, at least one saved voice. Note the real API shapes in `docs/studio-api.md`. | Everything passes, or Kyle has a list of what to add |
| 1. Skeleton | Phoenix app, SQLite, Settings page, Dockerfile, CI | Image builds in CI and the health check answers |
| 2. Analysis | Paste, AI call, validation, coverage check, stored responses | The fixture below produces correct lines |
| 3. Casting | Saved voices, preview, remembered picks | A voice can be previewed and assigned |
| 4. Review | Line editor, diff, cues | Edits persist and survive a reload |
| 5. Rendering | Job queue, recordings, stitching with overlap, versions, redo a line | A playable MP3; redoing one line records only that line |
| 6. Shows and polish | Shows, pronunciation, clip library, cover, ID3 | An episode in a show gets its intro, outro, voices and cover |
| 7. Publishing | S3, feeds, publish and unpublish | Feeds pass XML and tag tests against mocked storage |
| 8. Deploy | Compose service, README setup docs | Kyle can start it and open `tower:4747` |
| 9. Final check | Run the whole flow against the real Studio and AI endpoint | Report what was verified and what was not |

The real AI endpoint needs a key that Kyle enters in Settings. Publishing needs a bucket from Kyle; if there is none yet, finish with mocks and say so.

## Test fixture

```
Mara and Theo host a show about backyard astronomy. This one covers choosing first binoculars.
Mara: Okay, confession. I bought the telescope first.
Theo: (laughing) Of course you did.
Mara: It's been in the closet for 8 months.
Theo: Right.
Mara: So what should I have done?
Theo: Binoculars. 10x50s. Under $100, and you'll actually use them.
[music]
Mara: Uh... what does 10x50 even mean?
Theo: Ten times magnification, fifty millimeter lenses.
```

Expected: the first sentence is not spoken; "(laughing)" becomes a delivery note; `[music]` becomes a cue; "8", "10x50s" and "$100" are written out in `spoken_text` only.
