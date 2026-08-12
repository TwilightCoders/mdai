[![Gem Version](https://img.shields.io/gem/v/mdai.svg)](https://rubygems.org/gems/mdai)
[![Build Status](https://github.com/TwilightCoders/mdai/workflows/CI/badge.svg)](https://github.com/TwilightCoders/mdai/actions)

# mdai — Markdown for AI

Turn a movie into one dense, agent-friendly markdown brief.

**mdai** takes a movie (URL or local video file), pulls the transcript and timestamped
frames, packages them into timeline chunks, feeds them through a vision-capable AI agent,
and emits a single comprehensive markdown document — structured for consumption by
*another* AI agent rather than a human reader.

## Installation

```bash
gem install mdai
```

### System dependencies

| Dependency | Required for | Install |
|---|---|---|
| `ffmpeg` / `ffprobe` | frame extraction, subtitle probing (always) | `brew install ffmpeg` |
| `yt-dlp` | URL sources and their captions | `brew install yt-dlp` |
| `claude` CLI | the default `claude-cli` agent | https://claude.com/claude-code |
| `ANTHROPIC_API_KEY` | the `anthropic` agent | https://console.anthropic.com |
| [transcriptor](https://github.com/TwilightCoders/transcriptor) | whisper transcription fallback (optional) | path/git dependency |

Run the doctor to see what's available:

```bash
mdai deps
```

## Quick start

```bash
# Local file, default agent (claude CLI), output ./<slug>.md
mdai movie.mp4

# URL source with the Anthropic API agent
mdai https://example.com/watch?v=xyz --agent anthropic --model claude-sonnet-4-6 -o brief.md

# Frames-only (skip transcript entirely)
mdai movie.mp4 --frames-only

# Tighter budget: fewer frames
mdai movie.mp4 --max-frames 60
```

## How it works

```
source ──> acquire ──> transcript ──> frames ──> chunk ──> describe ──> synthesize ──> render
            (probe)    (tiered)      (ffmpeg)   (pure)     (map: agent   (reduce: one    (markdown)
                                                            per chunk)    final pass)
```

Every stage is idempotent against a cached workspace (`~/.cache/mdai/<id>/` by default) —
re-running skips completed stages, `--force` redoes them. Agent calls are the expensive
part; the cache means you never pay for the same chunk twice.

### Transcript sources (tiered)

1. **embedded** — subtitle track inside the file (ffprobe/ffmpeg)
2. **ytdlp** — subtitles or auto-captions for URL sources (yt-dlp)
3. **whisper** — local transcription via the optional [transcriptor](https://github.com/TwilightCoders/transcriptor) gem
4. **none** — degrades to a frames-only document with an explicit warning section

`--transcript auto` (default) tries them in order; an explicit value forces one source.

### Agents

Adapters are thin: `complete(prompt:, images:) -> String`. Prompts live outside the
adapters, so adding OpenAI/ollama later is a one-file change.

- `claude-cli` (default) — shells out to the `claude` CLI in headless mode; vision via
  image file paths. Zero API-key setup; respects your CLI's configured model.
- `anthropic` — Anthropic Messages API over `net/http` (no SDK dependency); base64 image
  blocks; retries on 429/5xx. Default model `claude-sonnet-4-6`.

## Flags

| Flag | Default | Purpose |
|---|---|---|
| `-o, --output PATH` | `./<slug>.md` | final markdown path |
| `--agent NAME` | `claude-cli` | `claude-cli` or `anthropic` |
| `--model NAME` | adapter default | passed through to the agent |
| `--transcript MODE` | `auto` | `auto`, `embedded`, `ytdlp`, `whisper` |
| `--frames-only` | off | skip transcript entirely |
| `--frame-strategy MODE` | `auto` | `auto` (scene-detect/interval) or `transcript` (two-pass) |
| `--scene-threshold T` | `0.4` | ffmpeg scene-change sensitivity |
| `--interval N` | off | force one frame every N seconds instead of scene-detect |
| `--max-frames N` | `150` | hard cap (uniform downsample beyond it) |
| `--chunk-frames N` | `20` | max frames per agent call (lower = faster, cheaper calls) |
| `--chunk-window N` | `600` | max seconds of timeline per chunk |
| `--prepare-only` | off | stop before agent calls; write prompts + chunk plan for review |
| `--workdir PATH` | `~/.cache/mdai/<id>` | workspace/cache override |
| `--agent-timeout N` | `900` | seconds before a hung agent call is killed |
| `--whisper-model NAME` | `small` | whisper model for the transcriptor backend |
| `--force` | off | redo all cached stages |
| `--verbose` / `--quiet` | — | more / less progress output |

The output file is written atomically and **overwrites** an existing file at the
same path (default `./<slug>.md`). Changing content-affecting flags
(`--max-frames`, `--model`, `--transcript`, ...) automatically invalidates and
re-runs just the affected pipeline stages — `--force` is only needed to redo
everything from scratch.

## Output document

```markdown
---
title: ...
source: ...
duration: HH:MM:SS
generated: <ISO8601>
agent: claude-cli
model: ...
frames: 142
transcript_source: embedded
---

# Title

## Overview
## Characters & Speakers
## Timeline
### [00:00:00–00:09:58] Scene label
**Visual:** ...
**Dialogue:** ...

## Full Transcript   (collapsible appendix)
```

## Debugging & tuning

Every intermediate artifact is kept in the workspace (default
`~/.cache/mdai/<id>_<slug>/`):

```
meta.json            duration/title/video path
video.*              the downloaded video (URL sources)
transcript.json      normalized transcript + which source produced it
frames/              every extracted jpeg + index.json (timestamps)
chunks.json          the chunk plan (windows, frame/segment counts)
prompts/             the EXACT prompt sent to the agent, per call
summaries/           the agent's per-chunk descriptions
synthesis.md         the reduce-step output
config/              per-stage configs (drive cache invalidation)
```

Two tools for working with them:

```bash
# Stage status table + chunk plan for a source's workspace
mdai inspect movie.mp4

# Run everything UP TO the agent calls, dump all prompts, and stop -
# review prompts/ and frames/, tune flags, then run for real (the
# prepared stages are all cached)
mdai movie.mp4 --prepare-only
```

### Two-pass frame selection (`--frame-strategy transcript`)

For narrated content, the best frames are where the speaker *points at
something* — "as you can see here", "this chart shows". With
`--frame-strategy transcript`, a cheap text-only agent pass reads the
transcript and nominates timestamps (saved to `frame_plan.json` with its
reasoning), then ffmpeg seeks exactly those moments for the vision pass.
Falls back to `auto` when there's no transcript or the plan comes up empty.

```bash
mdai talk.mp4 --frame-strategy transcript --chunk-frames 8
```

Tuning rules of thumb:

- **Visually repetitive content** (simulations, screencasts, lectures): scene
  detection finds no cuts and falls back to interval sampling. Cut the spend —
  `--max-frames 30 --chunk-frames 8` — and let the transcript carry the load,
  or better, use `--frame-strategy transcript` so the narration picks the frames.
- **The claude-cli agent reads images one per turn**, so a 20-frame chunk is a
  multi-minute call (heartbeat lines show progress). The `anthropic` agent
  sends all of a chunk's frames in a single request — much faster for
  frame-heavy runs.
- **Fast cuts / action**: raise `--max-frames`, lower `--scene-threshold`
  (e.g. 0.3) so more cuts survive.

## Development

```bash
bundle install
bundle exec rake          # specs
bundle exec rubocop       # lint
MDAI_INTEGRATION=1 bundle exec rspec --tag integration   # opt-in ffmpeg integration specs
```

## License

MIT. See [LICENSE.txt](LICENSE.txt).
