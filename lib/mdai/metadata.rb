module Mdai
  # Document provenance carried from pipeline to renderer.
  Metadata = Struct.new(
    :title, :source, :duration_s, :generated_at, :agent, :model,
    :frame_count, :transcript_source,
    keyword_init: true
  )
end
