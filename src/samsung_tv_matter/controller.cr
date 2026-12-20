module SamsungTvMatter
  # A Samsung TV on the local network
  class Controller
    # How long the TV has to answer a request
    TIMEOUT = 8.seconds

    # What the TV says of itself. A TV in standby still answers, one that's
    # fully off doesn't and counts as off.
    struct Status
      getter? reachable : Bool
      getter? power_on : Bool

      def initialize(@reachable : Bool, @power_on : Bool)
      end
    end

    # What a TV's worker asks of it. Specs stand in for the TV with one.
    module Control
      # Opens the remote control connection. The first time, the TV shows an
      # Allow prompt and this raises until it's accepted.
      abstract def pair : Nil
      # Whether the TV has accepted the bridge as a remote control
      abstract def paired? : Bool
      abstract def close : Nil
      abstract def status : Status
      # Blocks for seconds: turning a Frame TV off holds its power key
      abstract def power(on : Bool) : Nil
      # Blocks for tens of seconds when the TV has to wake first
      abstract def art_mode : Nil
      # Presses a remote control key, like KEY_VOLUP
      abstract def key(code : String) : Nil
    end

    include Control

    def self.token_file(directory : String, config : TvConfig) : String
      File.join(directory, "#{config.id}.token")
    end

    @client : SamsungTV::Client

    def initialize(config : TvConfig, token_dir : String)
      Dir.mkdir_p(token_dir, mode: 0o700)
      @client = SamsungTV::Client.new(
        config.host,
        token_file: Controller.token_file(token_dir, config),
        name: config.client_name,
        mac: config.mac,
        timeout: TIMEOUT,
      )
    end

    def pair : Nil
      @client.connect
    end

    def paired? : Bool
      !@client.token.nil?
    end

    def close : Nil
      @client.close
    end

    def status : Status
      Status.new(true, @client.device_info(force: true).on?)
    rescue SamsungTV::ConnectionError
      Status.new(false, false)
    end

    def power(on : Bool) : Nil
      on ? @client.power_on : @client.power_off
    end

    def art_mode : Nil
      @client.art_mode
    end

    def key(code : String) : Nil
      @client.send_key(code)
    end
  end
end
