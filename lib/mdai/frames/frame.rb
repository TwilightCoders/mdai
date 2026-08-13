module Mdai
  module Frames
    # One extracted frame: where it lives, when it occurs, and why it was
    # selected (carried into the prompts and the final document so the
    # reading agent knows what it is looking at).
    Frame = Struct.new(:path, :seconds, :provenance, keyword_init: true)
  end
end
