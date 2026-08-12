module Mdai
  # One timeline window: its frames plus the transcript slice that
  # overlaps it. The running prior-chunk summary is injected by the
  # pipeline at prompt time, not stored here.
  Chunk = Struct.new(:index, :start_s, :end_s, :frames, :transcript, keyword_init: true)
end
