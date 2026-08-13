# Changelog

All notable changes to this project will be documented in this file.

## [0.1.0] - 2026-06-05

### Added

- Initial release: movie -> transcript + scene frames -> vision agent -> single dense markdown brief.
- Tiered transcript sources: embedded subtitles, yt-dlp captions, optional whisper via transcriptor.
- Pluggable vision agents: claude CLI (default) and Anthropic Messages API.
- Idempotent cached pipeline with scene-change frame extraction and map/reduce summarization.
- Stage-config cache invalidation: changing content-affecting flags re-runs exactly the affected stages.
- Fused frame planning (default): a whole-video visual delta curve is combined with transcript
  salience cues — snapped to settled frames, budgeted by information density, perceptually
  deduped, and coverage-guaranteed. Every frame carries its selection provenance into the
  prompts and the final document.
- `--concurrency N` to describe chunks in parallel.
- Transcript-only (`--frame-strategy transcript`) and legacy scene-detect (`scene`) strategies.
- Debug tooling: `mdai inspect` (workspace status + chunk plan), `--prepare-only` (everything up to
  the agent calls, with exact prompts dumped for review), per-call prompt persistence, and
  heartbeat progress during long agent calls.
- Per-call agent timeout (`--agent-timeout`) so a hung CLI can never stall the pipeline.
- CLI: default run, `version`, and `deps` dependency doctor.
