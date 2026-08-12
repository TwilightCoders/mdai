module Mdai
  module Frames
    # One extracted frame: where it lives and when it occurs.
    Frame = Struct.new(:path, :seconds, keyword_init: true)
  end
end
