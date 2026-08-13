require_relative 'clock'

module Mdai
  # All prompt text lives here, outside the agent adapters, so transports
  # stay thin and prompts can evolve independently.
  module Prompts
    module_function

    # Map step: describe one timeline chunk from its frames + transcript.
    # Transport-agnostic: lists frame timestamps in order; the agent adapter
    # attaches the actual images (file paths or base64) in the same order.
    def describe_chunk(chunk, prior_summary: nil)
      window = "#{Clock.hhmmss(chunk.start_s)}-#{Clock.hhmmss(chunk.end_s)}"
      parts = []
      parts << <<~INTRO.strip
        You are analyzing a segment of a movie (window #{window}) to build a dense,
        factual scene description for consumption by another AI agent. Be specific
        and concrete; no hedging, no meta-commentary about the task.
      INTRO

      parts << "Story so far (from earlier segments):\n#{prior_summary}" if prior_summary && !prior_summary.empty?

      parts << frame_listing(chunk) unless chunk.frames.empty?

      transcript_text = chunk.transcript&.empty? == false ? chunk.transcript.to_prompt_text : nil
      parts << if transcript_text
                 "Transcript for this window:\n#{transcript_text}"
               else
                 'No transcript is available for this window; describe what the frames show.'
               end

      parts << <<~TASK.strip
        Respond in markdown with exactly these sections:
        ### [#{window}] <short scene label you choose>
        **Visual:** what is on screen - setting, characters, actions, notable shots or text.
        **Dialogue:** key lines or a tight paraphrase of what is said (omit if no transcript).
        **Events:** plot-relevant things that happen, in order.
        Then a final line:
        **Carry-forward:** one or two sentences summarizing this window for continuity.
      TASK

      parts.join("\n\n")
    end

    # Each frame is listed with why it was selected, so the vision agent
    # knows what it is meant to be looking for.
    def frame_listing(chunk)
      listing = chunk.frames.map do |frame|
        why = frame.provenance.to_s.empty? ? '' : " - selected because #{frame.provenance}"
        "- #{Clock.hhmmss(frame.seconds)}#{why}"
      end
      "You are given #{chunk.frames.size} frames from this window, in " \
        "chronological order:\n#{listing.join("\n")}"
    end

    # Frame-planning pass (cheap, text-only): read the transcript and pick
    # the timestamps where the picture most likely carries information the
    # words don't. The vision pass then gets exactly those frames.
    def plan_frames(transcript, duration_s, max_frames)
      <<~PROMPT.strip
        You are planning which video frames to extract for a scene-description
        pass. Below is the full timestamped transcript of a #{Clock.hhmmss(duration_s || 0)} video.

        Pick up to #{max_frames} timestamps (in seconds) where seeing the frame would add
        the most information beyond the words. Prioritize:
        - visual deixis: "as you can see here", "this chart/graph/screen shows", "look at"
        - demonstrations, reveals, and on-screen text or diagrams being discussed
        - topic or scene transitions
        - an establishing moment near the start and a closing moment near the end

        Respond with ONLY a JSON object, no prose, no code fences:
        {"timestamps": [{"seconds": <number>, "reason": "<short why>"}, ...]}

        Transcript:
        #{transcript.to_prompt_text}
      PROMPT
    end

    # Reduce step: synthesize the final document body from all chunk summaries.
    def synthesize(chunk_summaries, metadata)
      <<~PROMPT.strip
        You are writing the body of a comprehensive markdown brief describing a movie,
        for consumption by another AI agent (dense, factual, structured - not a review).

        Title: #{metadata.title}
        Duration: #{Clock.hhmmss(metadata.duration_s || 0)}
        Transcript source: #{metadata.transcript_source}

        Below are chronological segment descriptions produced from the movie's frames
        and transcript. Synthesize them into a single coherent document with exactly
        these markdown sections:

        ## Overview
        2-4 dense paragraphs: premise, setting, principal characters, narrative arc,
        tone, and resolution.

        ## Characters & Speakers
        A bullet list: **Name/label** - who they are and what they do in the film.
        Use speaker labels from the transcript when real names are not evident.

        ## Timeline
        Keep the per-segment "### [HH:MM:SS-HH:MM:SS] label" structure from the input,
        tightened and deduplicated: each segment keeps its **Visual:** and **Dialogue:**
        lines (drop the Events/Carry-forward scaffolding, folding anything important
        into Visual/Dialogue). Merge adjacent segments only when they cover one
        continuous scene.

        Output ONLY those three sections - no preamble, no frontmatter, no code fences.

        Segment descriptions:

        #{chunk_summaries.join("\n\n---\n\n")}
      PROMPT
    end
  end
end
