module SamsungTvMatter
  class TvConfig
    include YAML::Serializable
    include YAML::Serializable::Strict

    # What's added to a TV's name for its grouped controls
    CONTROLS_SUFFIX = " Controls"

    # A Matter NodeLabel holds 32 bytes, and the controls' one has the suffix
    MAX_NAME_BYTES = 32 - CONTROLS_SUFFIX.bytesize

    # Lower case letters, digits, '_' and '-'
    ID_FORMAT = /\A[a-z0-9_-]{1,32}\z/

    # Six pairs of hex digits separated by ':' or '-'
    MAC_FORMAT = /\A[0-9A-Fa-f]{2}([:-][0-9A-Fa-f]{2}){5}\z/

    # The TV's Allow prompt and its list of devices show this
    DEFAULT_CLIENT_NAME   = "Matter Bridge"
    MAX_CLIENT_NAME_BYTES = 32
    DEFAULT_POLL_INTERVAL =  5

    # What identifies the TV to Matter and names its pairing token. It is never
    # shown, so the name and the address can change without home apps seeing a
    # new TV.
    getter id : String
    getter name : String
    getter host : String
    # For Wake-on-LAN. Learned from the TV while it's on when left out.
    getter mac : String?
    getter client_name : String = DEFAULT_CLIENT_NAME
    # Seconds between reads of the TV's power state
    getter poll_interval : Int32 = DEFAULT_POLL_INTERVAL

    # The TV as a video player
    def unique_id : String
      Digest::SHA256.hexdigest(@id)[0, 32]
    end

    # The TV's grouped controls, a second device
    def controls_unique_id : String
      Digest::SHA256.hexdigest("#{@id}/controls")[0, 32]
    end

    def controls_name : String
      "#{@name}#{CONTROLS_SUFFIX}"
    end

    def description : String
      "#{@id} #{@name.inspect}"
    end

    def validate(index : Int32) : Nil
      path = "tv[#{index}]"
      unless ID_FORMAT.matches?(@id)
        raise ArgumentError.new("#{path}.id must be 1 to 32 lower case letters, digits, '_' or '-'")
      end
      if @name.strip.empty? || @name.bytesize > MAX_NAME_BYTES
        raise ArgumentError.new("#{path}.name must be nonempty and at most #{MAX_NAME_BYTES} bytes")
      end
      if @host.empty? || @host.matches?(/[\s\/]/)
        raise ArgumentError.new("#{path}.host must be the TV's IP address or host name")
      end
      if (mac = @mac) && !MAC_FORMAT.matches?(mac)
        raise ArgumentError.new("#{path}.mac must be a MAC address like AA:BB:CC:DD:EE:FF")
      end
      if @client_name.strip.empty? || @client_name.bytesize > MAX_CLIENT_NAME_BYTES
        raise ArgumentError.new("#{path}.client_name must be nonempty and at most #{MAX_CLIENT_NAME_BYTES} bytes")
      end
      unless (1..300).includes?(@poll_interval)
        raise ArgumentError.new("#{path}.poll_interval must be between 1 and 300 seconds")
      end
    end
  end

  class Config
    include YAML::Serializable
    include YAML::Serializable::Strict

    @[YAML::Field(key: "tv")]
    getter tvs : Array(TvConfig)

    def self.parse(yaml : String) : Config
      config = from_yaml(yaml)
      config.validate
      config
    rescue error : YAML::ParseException
      raise ArgumentError.new("Invalid configuration: #{error.message}")
    end

    def validate : Nil
      raise ArgumentError.new("tv must list at least one TV") if @tvs.empty?

      ids = Set(String).new
      hosts = Set(String).new
      @tvs.each_with_index do |entry, index|
        entry.validate(index)
        raise ArgumentError.new("tv[#{index}].id #{entry.id.inspect} is already configured") unless ids.add?(entry.id)
        raise ArgumentError.new("tv[#{index}].host #{entry.host.inspect} is already configured") unless hosts.add?(entry.host.downcase)
      end
    end
  end
end
