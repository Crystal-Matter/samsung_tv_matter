# Matter bridge for a Samsung Frame TV.
#
# Exposes the local-only `samsung_tv` client library as a Matter device with:
#   * a Power on/off switch (state synced from the TV),
#   * a Mute on/off switch (optimistic — the TV only exposes a mute *toggle*
#     with no state read-back), and
#   * momentary buttons for Play, Pause, Volume Up and Volume Down.
module SamsungTvMatter
  VERSION = "0.1.0"
end

require "matter"
require "samsung_tv"
require "goban"
require "option_parser"
require "log"
require "file_utils"

require "./samsung_tv_matter/controller"
require "./samsung_tv_matter/matter"
require "./samsung_tv_matter/cli"
