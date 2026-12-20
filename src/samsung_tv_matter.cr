require "log"
require "yaml"
require "digest/sha256"
require "matter"
require "samsung_tv"

module SamsungTvMatter
  Log = ::Log.for("samsung_tv")

  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}

  # Matter's SoftwareVersion: 1.4.2 is 1_004_002, so every release increases it
  SOFTWARE_VERSION = VERSION.split('.').first(3).map(&.to_u32).reduce(0_u32) { |total, part| total * 1000 + part }
end

require "./samsung_tv_matter/config"
require "./samsung_tv_matter/controller"
require "./samsung_tv_matter/tv"
require "./samsung_tv_matter/bridge"
