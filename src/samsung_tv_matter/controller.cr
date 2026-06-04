class SamsungTvMatter::Controller
  Log = ::Log.for("samsung_tv_matter.controller")

  # The minimal control surface the Matter device drives. Specs implement this
  # with a fake so cluster-to-action wiring can be tested without a TV.
  module Control
    abstract def connect : Nil
    abstract def close : Nil
    abstract def power_on? : Bool
    abstract def power(target_on : Bool) : Nil
    abstract def mute : Nil
    abstract def play : Nil
    abstract def pause : Nil
    abstract def volume_up : Nil
    abstract def volume_down : Nil
    abstract def art_mode : Nil
  end

  include Control

  @client : SamsungTV::Client

  def initialize(host : String, *, token_file : String? = nil,
                 name : String = "MatterBridge", mac : String? = nil,
                 timeout : Time::Span = 8.seconds)
    if token_file
      directory = File.dirname(token_file)
      FileUtils.mkdir_p(directory) unless directory.empty?
    end

    @client = SamsungTV::Client.new(
      host,
      token_file: token_file,
      name: name,
      mac: mac,
      timeout: timeout,
    )
  end

  # Opens the remote-control websocket. The very first connection makes the TV
  # show an "Allow / Deny" prompt that must be accepted on screen.
  def connect : Nil
    @client.connect
  rescue ex : SamsungTV::UnauthorizedError
    Log.warn { "TV refused the remote — accept the Allow/Deny prompt on the TV screen, then it will retry" }
    raise ex
  end

  def close : Nil
    @client.close
  end

  def power_on? : Bool
    @client.power_state.on?
  end

  # NOTE: turning the TV off holds the power key (a stream of Press frames) and
  # blocks for ~4s, which is why the Matter handlers run controller actions in
  # their own fibers.
  def power(target_on : Bool) : Nil
    target_on ? @client.power_on : @client.power_off
  end

  # The TV only exposes a mute *toggle* (KEY_MUTE) with no state read-back.
  def mute : Nil
    @client.mute
  end

  def play : Nil
    @client.play
  end

  def pause : Nil
    @client.pause
  end

  def volume_up : Nil
    @client.volume_up
  end

  def volume_down : Nil
    @client.volume_down
  end

  # Switch into art mode. From On this is a single key press; from standby the
  # TV is woken first and the toggle sent once it is ready, so this can take
  # tens of seconds. Assumes the TV is not already showing art (art mode is not
  # locally readable).
  def art_mode : Nil
    @client.art_mode
  end
end
