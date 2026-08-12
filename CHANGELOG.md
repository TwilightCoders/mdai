# Changelog

All notable changes to this project will be documented in this file.

## [0.1.0] - 2026-06-05

### Added

- Initial release: movie -> transcript + scene frames -> vision agent -> single dense markdown brief.
- Tiered transcript sources: embedded subtitles, yt-dlp captions, optional whisper via transcriptor.
- Pluggable vision agents: claude CLI (default) and Anthropic Messages API.
- Idempotent cached pipeline with scene-change frame extraction and map/reduce summarization.
- Stage-config cache invalidation: changing content-affecting flags re-runs exactly the affected stages.
- Two-pass transcript-guided frame selection (`--frame-strategy transcript`): an agent reads the
  transcript and nominates the timestamps worth seeing; ffmpeg seeks exactly those.
- Debug tooling: `mdai inspect` (workspace status + chunk plan), `--prepare-only` (everything up to
  the agent calls, with exact prompts dumped for review), per-call prompt persistence, and
  heartbeat progress during long agent calls.
- Per-call agent timeout (`--agent-timeout`) so a hung CLI can never stall the pipeline.
- CLI: default run, `version`, and `deps` dependency doctor.
