# Demo video credits and sources

`framecraft-demo.mp4`: 1920x1080, 30 fps, 69.0 s, H.264 + AAC (-16 LUFS).

## Music

"Medieval: Exploration" by RandomMind, licensed **CC0** (public domain dedication).
Source: https://opengameart.org/content/medieval-exploration (file `Exploration_0.mp3`).
Licence checked on the page on 19 Dec 2026: "License(s): CC0" linking to
https://creativecommons.org/publicdomain/zero/1.0/. No attribution is required; the video credits
the track anyway. The edit uses 0:00 to 1:09 of the track, cut to its 110 BPM bar grid (first
downbeat 1.16 s); the music's lift at bar 16 (36.1 s) is where the video switches to the game.

## Footage

- Studio: a real generation recorded on 19 Dec 2026 (DeepSeek v4.1 flash through LangChain and
  OpenRouter), prompt `A compact "Mining night" panel with my gold, bag space, Mithril Ore progress and a checklist for tonight.`
  Typing and the wait for the first token are sped up; the stream itself is shown at 1/5 speed.
  Every speed change is labelled on screen. The deploy result shot comes from a second deploy of
  the same library a few minutes later, because the first deploy's message was below the window.
- Game: Spencer's in-game screenshots in `docs/screenshots/in-game-2026-12-19/` (including
  `12-mining-night.png`, the Studio panel after /reload) and two combat recordings he made on
  19 Dec 2026: Target and party with Buffs and cooldowns against a Rock Elemental, and Seal watch
  against a wolf (real time, cropped, game sound removed). The /reload card is a drawn graphic.
- Captions quote the opening words of each panel's saved prompt, marked with an ellipsis.

## Rebuilding

`tools/capture.py` records Studio through a CDP screencast; `tools/render.py` composes the video
with Pillow and ffmpeg. Both expect the captured frames and the music in a scratch folder (paths
at the top of `render.py`), so they document the edit rather than run as-is.

## framecraft-for-players.mp4

A shorter cut for World of Warcraft players: 1920x1080, 30 fps, 41.6 s, about -16 LUFS. It uses the
same music, starting at the track's lift (0:36), and the same footage: the real Mining night Studio
take, then each panel's prompt typed on screen and the panel in game. The Seal watch, Buffs and
cooldowns and Raid cockpit prompts are shortened excerpts of the saved prompts, marked as such on
screen; every word shown is from the saved prompt. Built by `tools/render_players.py`, which imports
`tools/render.py`.
