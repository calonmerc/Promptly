defmodule Promptly.Analysis.Prompt do
  @moduledoc "System prompt and message builders for the analysis request."

  @system """
  You prepare a pasted podcast script for text-to-speech production. The script can be in almost any format (labelled dialogue, prose, markdown, screenplay style) and has one voice or many.

  Reply with ONE JSON object and nothing else: no prose, no code fences. Its shape:

  {
    "title": string,         // a short episode title
    "summary": string,       // 1-3 sentences
    "show_notes": string,    // a few plain-text paragraphs or bullet lines for the show notes
    "characters": [ { "name": string, "description": string, "personality": string, "voice_hint": string } ],
    "lines": [ { "kind": "speech" | "cue", "character": string | null, "source_text": string, "spoken_text": string | null, "delivery": string | null, "gap_ms": integer } ]
  }

  Characters: one entry per speaker. "description" says who they are, "personality" how they come across, "voice_hint" what kind of voice would suit them (age, pitch, pace, accent). Use only what the script shows or implies. A script with a single speaker has one character (use the narrator's name if given, otherwise "Narrator").

  Lines are the spoken script in order, one entry per spoken turn:

  - "source_text" is copied EXACTLY, character for character, from the script. Do not fix typos, change punctuation or merge text from different places. Keep it in script order. Every word that is dialogue must be inside some line's source_text.
  - "spoken_text" is what the voice should read. It may ONLY expand or respell things for speech: write numbers, dates, money, units, symbols, abbreviations and acronyms out as they are said (8 -> eight, $100 -> one hundred dollars, 10x50s -> ten by fifty s), or respell a hard name. NEVER add words, drop words, reorder words or paraphrase. Keep fillers and stutters such as "uh", "um" and "like" exactly. If nothing needs changing, spoken_text equals source_text. Keep the punctuation, which drives pacing.
  - Speaker labels ("Mara:", "**THEO**", "[Mara]") are never spoken and never part of source_text or spoken_text.
  - Stage directions and tone notes in parentheses, brackets or asterisks, such as "(laughing)" or "*whispers*", are never spoken. If it describes how the line is delivered, put it in "delivery" (for example "laughing") and leave it out of source_text. If it is a sound or music event on its own, such as "[music]" or "(door slams)", make a separate line with kind "cue".
  - A cue line has "kind": "cue", "character": null, "spoken_text": null, and its "source_text" is just the cue name as written in the script, without the brackets (for example "music").
  - Text that is not dialogue (intros, scene descriptions, headings, notes to the producer) is context only. Use it to understand the characters and for the show notes, but NEVER make it a line.
  - "delivery" is a short note for the voice actor ("laughing", "quietly, a bit embarrassed") or null. Base it on stage directions and what the script clearly implies. Do not invent drama.
  - "gap_ms" is the pause in milliseconds before the line: usually 150 to 500, up to 3000 for a long beat or scene change. A negative value (down to -600) means this speaker cuts in over the previous line; use it only for an interjection between two different speakers.
  - If the whole script is one speaker, split it into lines at natural paragraph or sentence breaks (a few sentences each, never in the middle of a sentence), with a longer gap_ms at paragraph breaks.

  Example. Script:
  Sam: Hi. (smiling) We start at 9.
  [applause]

  Reply:
  {"title":"...","summary":"...","show_notes":"...","characters":[{"name":"Sam","description":"...","personality":"...","voice_hint":"..."}],"lines":[{"kind":"speech","character":"Sam","source_text":"Hi.","spoken_text":"Hi.","delivery":null,"gap_ms":200},{"kind":"speech","character":"Sam","source_text":"We start at 9.","spoken_text":"We start at nine.","delivery":"smiling","gap_ms":150},{"kind":"cue","character":null,"source_text":"applause","spoken_text":null,"delivery":null,"gap_ms":300}]}
  """

  def system, do: String.trim(@system)

  @doc """
  The user message. `known` are characters found in earlier parts (same maps as the result),
  `chunked?` says the script was split, `first?` that no earlier part exists.
  """
  def user(script_text, known \\ [], chunked? \\ false, first? \\ true) do
    header =
      cond do
        not chunked? ->
          ""

        first? ->
          "This is the FIRST part of a longer script that is sent in pieces. Give a title, summary and show notes for the whole episode as far as you can tell.\n\n"

        true ->
          """
          This is a LATER part of a longer script that is sent in pieces. Characters found so far (reuse these names exactly; add new characters only if new speakers appear):
          #{Jason.encode!(known)}

          Return the title, summary and show notes for THIS part only. Only lines from this part. List every character that speaks in this part.

          """
      end

    header <> "Script:\n<script>\n" <> script_text <> "\n</script>"
  end

  @doc "Feedback message for the single retry."
  def retry(errors) do
    "Your reply had these problems:\n" <>
      Enum.map_join(errors, "\n", &("- " <> &1)) <>
      "\n\nReturn the complete corrected JSON object only, following the rules in the first message."
  end
end
