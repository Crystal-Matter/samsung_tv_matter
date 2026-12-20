module SamsungTvMatter
  # Samsung TVs on the local network. Each TV is two bridged Matter devices: a
  # video player, and a device whose endpoints are switches for the TV's
  # controls, which a home app shows together.
  class Bridge < Matter::Device
    AGGREGATOR_ENDPOINT = 1_u16
    FIRST_TV_ENDPOINT   = AGGREGATOR_ENDPOINT + 1
    STORAGE_COLLECTION  = "samsung_tv"
    VENDOR_NAME         = "Samsung"

    # Bump when a release changes a template's device types, clusters, features
    # or fixed attributes, so controllers read the bridge again
    STRUCTURE_REVISION = 2

    # The template of each of a TV's grouped controls with the name it's
    # labelled with, in the order they're added
    CONTROLS = {
      power:       "Power",
      mute:        "Mute",
      play:        "Play",
      pause:       "Pause",
      volume_up:   "Volume Up",
      volume_down: "Volume Down",
      art_mode:    "Art Mode",
    }

    # Where each control sits on a remote, as tags of Matter's Common Position
    # namespace: left 0, right 1, top 2, bottom 3 and middle 4. An app that
    # reads them, like matter-manager, lays the controls out this way:
    #
    #     Power                    Art Mode
    #     Volume Down    Mute     Volume Up
    #     Play                        Pause
    POSITIONS = {
      power:       [2, 0],
      mute:        [4],
      play:        [3, 0],
      pause:       [3, 1],
      volume_up:   [1],
      volume_down: [0],
      art_mode:    [2, 1],
    }
    POSITION_NAMESPACE = 8_u8

    # Matter::Device has a Log of its own, which this class would otherwise use
    private Log = SamsungTvMatter::Log

    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private alias OnOff = Matter::Cluster::OnOff
    private alias MediaPlayback = Matter::Cluster::MediaPlayback
    private alias KeypadInput = Matter::Cluster::KeypadInput
    private alias Identify = Matter::Cluster::Identify
    private alias FixedLabel = Matter::Cluster::FixedLabel
    private alias Label = Matter::Cluster::LabelStruct
    private alias Tag = Matter::Cluster::Descriptor::SemanticTag
    private record Identity, discriminator : UInt16, pin : UInt32, unique_id : String

    # The standard number namespace, which tells the switches apart
    private NUMBER_NAMESPACE = 7_u8
    # The bridge's own namespace, whose tags carry each switch's name. A
    # standard tag can't have one.
    private LABEL_NAMESPACE = 1_u8
    private VENDOR_ID       = Matter::SetupPayload::TEST_VENDOR_ID_MINIMUM
    private KEYPAD_FEATURES = KeypadInput::Feature::NavigationKeyCodes | KeypadInput::Feature::LocationKeys |
                              KeypadInput::Feature::NumberKeys

    endpoint AGGREGATOR_ENDPOINT, device_type: Matter::DeviceType::AGGREGATOR

    # The TV as Matter describes one. Play, pause and stop are commands, and
    # every other button of the remote is a key.
    endpoint_template :player,
      device_type: [Matter::DeviceType::BASIC_VIDEO_PLAYER, Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String} do
      cluster Info, vendor_name: VENDOR_NAME, product_name: "Samsung TV", node_label: name,
        unique_id: unique_id, reachable: false
      cluster OnOff
      cluster MediaPlayback
      cluster KeypadInput, feature_map: KEYPAD_FEATURES, supported_keys: Tv::SUPPORTED_KEYS
    end

    # The device the switches below belong to
    endpoint_template :controls,
      device_type: [Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String} do
      cluster Info, vendor_name: VENDOR_NAME, product_name: "Samsung TV Controls", node_label: name,
        unique_id: unique_id, reachable: false
    end

    # One switch for each control. All are the same kind of device, so each
    # has a number, where it sits on a remote, and its name both ways a home
    # app might read it: a tag and a fixed label.
    {% begin %}
      {% number = 1 %}
      {% for template, label in CONTROLS %}
        endpoint_template {{ template.symbolize }},
          device_type: [Matter::DeviceType::ON_OFF_LIGHT_SWITCH],
          tag_list: [
            Tag.new(nil, NUMBER_NAMESPACE, {{ number }}_u8),
            {% for position in POSITIONS[template] %}
              Tag.new(nil, POSITION_NAMESPACE, {{ position }}_u8),
            {% end %}
            Tag.new(VENDOR_ID, LABEL_NAMESPACE, {{ number }}_u8, {{ label }}),
          ] do
          cluster OnOff
          cluster Identify, identify_type: :visible_light
          cluster FixedLabel, [Label.new("name", {{ label }})]
        end
        {% number += 1 %}
      {% end %}
    {% end %}

    getter tvs = [] of Tv

    @identity : Identity
    @bridge_storage : Matter::Storage::Backend
    @shutdown_started = Atomic(Bool).new(false)

    # *connector* builds the controller for a TV, when its worker first
    # contacts it
    def initialize(config : Config, storage : Matter::Storage::Backend, connector : TvConfig -> Controller::Control,
                   *, port : Int32 = DEFAULT_PORT, ip_addresses : Array(Socket::IPAddress)? = nil,
                   retry : Time::Span = Tv::RETRY, momentary_reset : Time::Span = Tv::MOMENTARY_RESET)
      storage.open
      @bridge_storage = storage
      @identity = load_identity(storage)
      super(storage, ip_addresses: ip_addresses, port: port)
      configure_tvs(config, connector, retry, momentary_reset)
    end

    def device_name : String
      "Samsung TV Bridge"
    end

    def primary_device_type_id : UInt32
      Matter::DeviceType::ROOT_NODE
    end

    def vendor_id : UInt16
      VENDOR_ID
    end

    def product_id : UInt16
      0xE007_u16
    end

    def software_version : UInt32
      SOFTWARE_VERSION
    end

    def software_version_string : String
      VERSION
    end

    def discriminator : UInt16
      @identity.discriminator
    end

    def setup_pin : UInt32
      @identity.pin
    end

    def unique_id : String
      @identity.unique_id
    end

    def running? : Bool
      @started
    end

    # Whether a home app has the bridge
    def commissioned? : Bool
      !fabric_table.empty?
    end

    def shutdown! : Nil
      return if @shutdown_started.swap(true)

      begin
        @tvs.each(&.stop)
      ensure
        super
      end
    end

    protected def started_commissioning_mode : Nil
      payload = Matter::SetupPayload::QRCode.generate_qr_code(discriminator, setup_pin, vendor_id, product_id,
        capabilities: Matter::SetupPayload::QRCode::DiscoveryCapability::OnNetwork)
      puts "Matter QR payload: #{payload}"
      puts "Matter manual pairing code: #{Matter::SetupPayload.generate_manual_code(discriminator, setup_pin)}"
      STDOUT.flush
    end

    # Bumps ConfigurationVersion when the endpoints or their structure differ from
    # the last run. They're rebuilt from the configuration before the bridge
    # starts, when the library doesn't count changes itself. Returns true when it
    # bumped, a new bridge has nothing for controllers to read again.
    def record_structure : Bool
      fingerprint = "#{STRUCTURE_REVISION}:#{bridged_endpoints.join(',')}"
      stored = @bridge_storage.read(STORAGE_COLLECTION, "structure").try { |record| record["fingerprint"]?.as?(String) }
      return false if stored == fingerprint

      basic_info.increase_configuration_version if stored
      @bridge_storage.write(STORAGE_COLLECTION, "structure", Matter::Storage::Document{"fingerprint" => fingerprint})
      !stored.nil?
    end

    protected def on_started : Nil
      if record_structure
        Log.info { "Bridge structure changed, ConfigurationVersion is now #{basic_info.configuration_version}" }
      end
      @tvs.each(&.start)
    end

    # Every bridged device's endpoint with the endpoints under it, in endpoint order
    private def bridged_endpoints : Array(String)
      endpoint_ids.sort.compact_map do |id|
        node.endpoint!(id).get_cluster(Info).try do |info|
          "#{id}=#{info.unique_id}:#{switches_of(id).values.map(&.number).sort!.join('+')}"
        end
      end
    end

    # The endpoints under a controls endpoint, by the name they're labelled with
    private def switches_of(parent : UInt16) : Hash(String, Matter::Endpoint)
      switches = {} of String => Matter::Endpoint
      endpoint_ids.each do |id|
        endpoint = node.endpoint!(id)
        next unless endpoint.parent_endpoint_id == parent

        name = endpoint.get_cluster(FixedLabel).try(&.label_list.first?).try(&.value)
        switches[name || "endpoint #{id}"] = endpoint
      end
      switches
    end

    # The library restores endpoints from storage. Rebind them by the TV's ID,
    # so a TV keeps its endpoints when it is renamed or moved, or when other
    # TVs come and go.
    private def configure_tvs(config : Config, connector : TvConfig -> Controller::Control, retry : Time::Span,
                              momentary_reset : Time::Span) : Nil
      players = config.tvs.map(&.unique_id).to_set
      groups = config.tvs.map(&.controls_unique_id).to_set
      labels = CONTROLS.values.to_a.sort!

      restored = {} of String => Matter::Endpoint
      # the devices are found first, removing one removes the endpoints under it too
      endpoint_ids.map { |id| node.endpoint!(id) }.each do |endpoint|
        next unless info = endpoint.get_cluster(Info)

        id = endpoint.number
        switches = switches_of(id)
        # a TV that has left the configuration, or whose endpoints an older
        # version stored differently
        kept = if endpoint.get_cluster(MediaPlayback)
                 players.includes?(info.unique_id) && switches.empty?
               else
                 groups.includes?(info.unique_id) && switches.keys.sort! == labels
               end
        if kept
          restored[info.unique_id] = endpoint
        else
          switches.each_value { |switch| remove_endpoint(switch.number, notify_subscribers: false) }
          remove_endpoint(id, notify_subscribers: false)
        end
      end

      config.tvs.each do |entry|
        player = restored[entry.unique_id]? || add_endpoint(:player, new_endpoint_id,
          parent_endpoint: AGGREGATOR_ENDPOINT, name: entry.name, unique_id: entry.unique_id)
        group = restored[entry.controls_unique_id]? || add_controls(entry)
        @tvs << Tv.new(entry, controls(player, group), self, connector, retry, momentary_reset)
        Log.info do
          "Configured TV #{entry.description} at #{entry.host}, on Matter endpoints #{player.number} and #{group.number}"
        end
      end
    end

    private def add_controls(entry : TvConfig) : Matter::Endpoint
      parent = add_endpoint(:controls, new_endpoint_id, parent_endpoint: AGGREGATOR_ENDPOINT,
        name: entry.controls_name, unique_id: entry.controls_unique_id)
      CONTROLS.each_key do |template|
        add_endpoint(template, Matter::Storage::Document.new, endpoint_id: new_endpoint_id, parent_endpoint: parent.number)
      end
      parent
    end

    private def controls(player : Matter::Endpoint, group : Matter::Endpoint) : Tv::Controls
      switches = switches_of(group.number)
      Tv::Controls.new(
        player: player.get_cluster!(Info),
        player_power: player.get_cluster!(OnOff),
        playback: player.get_cluster!(MediaPlayback),
        keypad: player.get_cluster!(KeypadInput),
        info: group.get_cluster!(Info),
        power: switches[CONTROLS[:power]].get_cluster!(OnOff),
        mute: switches[CONTROLS[:mute]].get_cluster!(OnOff),
        play: switches[CONTROLS[:play]].get_cluster!(OnOff),
        pause: switches[CONTROLS[:pause]].get_cluster!(OnOff),
        volume_up: switches[CONTROLS[:volume_up]].get_cluster!(OnOff),
        volume_down: switches[CONTROLS[:volume_down]].get_cluster!(OnOff),
        art_mode: switches[CONTROLS[:art_mode]].get_cluster!(OnOff),
      )
    end

    # An endpoint number no device has had before. The library reuses a removed
    # endpoint's number, and a controller would take a new device on it for
    # the removed one, so the highest number handed out is stored.
    private def new_endpoint_id : UInt16
      stored = @bridge_storage.read(STORAGE_COLLECTION, "endpoints").try { |record| record["next"]?.as?(Int64) }
      id = {stored.try(&.to_u16) || FIRST_TV_ENDPOINT, endpoint_ids.max + 1}.max
      @bridge_storage.write(STORAGE_COLLECTION, "endpoints", Matter::Storage::Document{"next" => id.to_i64 + 1})
      id
    end

    private def load_identity(storage : Matter::Storage::Backend) : Identity
      if record = storage.read(STORAGE_COLLECTION, "identity")
        return Identity.new(record["discriminator"].as(Int64).to_u16, record["pin"].as(Int64).to_u32,
          record["unique_id"].as(String))
      end

      identity = Identity.new(Matter::SetupPayload.generate_random_discriminator,
        Matter::SetupPayload.generate_random_pin, Matter::SetupPayload.generate_unique_id)
      storage.write(STORAGE_COLLECTION, "identity", Matter::Storage::Document{
        "discriminator" => identity.discriminator.to_i64, "pin" => identity.pin.to_i64,
        "unique_id" => identity.unique_id,
      })
      identity
    end
  end
end
