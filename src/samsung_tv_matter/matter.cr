class SamsungTvMatter::Matter < ::Matter::Device::Base
  Log = ::Log.for("samsung_tv_matter.matter")

  DEVICE_NAME = "Samsung Frame TV"

  STORAGE_FILE_DEFAULT = "data/samsung_tv_matter_storage.json"

  VENDOR_ID      = ::Matter::SetupPayload.test_vendor_id
  PRODUCT_ID     =     0x0F02_u16
  DISCRIMINATOR  =     0x0F02_u16
  SETUP_PIN_CODE = 20_202_021_u32

  ENDPOINT_POWER       = 1_u16
  ENDPOINT_MUTE        = 2_u16
  ENDPOINT_PLAY        = 3_u16
  ENDPOINT_PAUSE       = 4_u16
  ENDPOINT_VOLUME_UP   = 5_u16
  ENDPOINT_VOLUME_DOWN = 6_u16
  ENDPOINT_ART_MODE    = 7_u16

  DEFAULT_POLL_INTERVAL = 5.seconds
  CONNECT_RETRY_DELAY   = 5.seconds
  # How long a momentary button stays visibly "on" before resetting itself.
  MOMENTARY_RESET_DELAY = 300.milliseconds

  @controller : SamsungTvMatter::Controller::Control
  @storage_file : String
  @poll_interval : Time::Span
  @running : Atomic(Bool) = Atomic(Bool).new(false)
  @controller_connected : Atomic(Bool) = Atomic(Bool).new(false)
  # Depth counter (not a flag) so suppressions from concurrent fibers — the
  # poll loop and momentary auto-resets — compose without unsuppressing each
  # other early.
  @suppress_callbacks : Atomic(Int32) = Atomic(Int32).new(0)

  @power : ::Matter::Cluster::OnOffCluster? = nil
  @mute : ::Matter::Cluster::OnOffCluster? = nil
  @play : ::Matter::Cluster::OnOffCluster? = nil
  @pause : ::Matter::Cluster::OnOffCluster? = nil
  @volume_up : ::Matter::Cluster::OnOffCluster? = nil
  @volume_down : ::Matter::Cluster::OnOffCluster? = nil
  @art_mode : ::Matter::Cluster::OnOffCluster? = nil

  def initialize(
    @controller : SamsungTvMatter::Controller::Control,
    @storage_file : String = STORAGE_FILE_DEFAULT,
    @poll_interval : Time::Span = DEFAULT_POLL_INTERVAL,
    ip_addresses : Array(Socket::IPAddress)? = nil,
    port : Int32 = 0,
  )
    super(ip_addresses: ip_addresses, port: port)
  end

  def device_name : String
    DEVICE_NAME
  end

  def vendor_id : UInt16
    VENDOR_ID
  end

  def product_id : UInt16
    PRODUCT_ID
  end

  def discriminator : UInt16
    DISCRIMINATOR
  end

  def setup_pin : UInt32
    SETUP_PIN_CODE
  end

  def primary_device_type_id : UInt16
    ::Matter::DeviceTypes::CONTROL_BRIDGE
  end

  def vendor_name : String
    "Samsung Frame TV Local"
  end

  def product_name : String
    DEVICE_NAME
  end

  def power_cluster : ::Matter::Cluster::OnOffCluster
    @power.as(::Matter::Cluster::OnOffCluster)
  end

  def mute_cluster : ::Matter::Cluster::OnOffCluster
    @mute.as(::Matter::Cluster::OnOffCluster)
  end

  def play_cluster : ::Matter::Cluster::OnOffCluster
    @play.as(::Matter::Cluster::OnOffCluster)
  end

  def pause_cluster : ::Matter::Cluster::OnOffCluster
    @pause.as(::Matter::Cluster::OnOffCluster)
  end

  def volume_up_cluster : ::Matter::Cluster::OnOffCluster
    @volume_up.as(::Matter::Cluster::OnOffCluster)
  end

  def volume_down_cluster : ::Matter::Cluster::OnOffCluster
    @volume_down.as(::Matter::Cluster::OnOffCluster)
  end

  def art_mode_cluster : ::Matter::Cluster::OnOffCluster
    @art_mode.as(::Matter::Cluster::OnOffCluster)
  end

  # Reflect the TV's real power state into the Power endpoint. Mute and the
  # momentary buttons have nothing to sync — the TV exposes no state for them.
  def sync_power_from_tv(raise_on_error : Bool = false) : Nil
    on_now = @controller.power_on?
    with_suppressed_callbacks { power_cluster.on = on_now }
    Log.debug { "power sync: tv on=#{on_now}" }
  rescue ex
    raise ex if raise_on_error
    Log.warn(exception: ex) { "power sync failed" }
  end

  protected def build_storage_manager : ::Matter::Storage::Manager
    directory = File.dirname(@storage_file)
    FileUtils.mkdir_p(directory) unless directory.empty?
    ::Matter::Storage::Manager.new(::Matter::Storage::JsonFileBackend.new(@storage_file))
  end

  protected def endpoint_device_types : Hash(UInt16, UInt32)
    {
      ENDPOINT_POWER       => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_MUTE        => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_PLAY        => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_PAUSE       => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_VOLUME_UP   => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_VOLUME_DOWN => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
      ENDPOINT_ART_MODE    => ::Matter::DeviceTypes::ON_OFF_LIGHT_SWITCH.to_u32,
    } of UInt16 => UInt32
  end

  protected def device_clusters : Array(::Matter::Cluster::Base)
    clusters = [] of ::Matter::Cluster::Base

    @power = add_on_off_endpoint(clusters, ENDPOINT_POWER, "Power")
    power_cluster.on_state_changed { |state| handle_power(state) }

    @mute = add_on_off_endpoint(clusters, ENDPOINT_MUTE, "Mute")
    mute_cluster.on_state_changed { |state| handle_mute(state) }

    @play = add_on_off_endpoint(clusters, ENDPOINT_PLAY, "Play")
    play_cluster.on_state_changed do |state|
      handle_momentary(play_cluster, "play", state) { @controller.play }
    end

    @pause = add_on_off_endpoint(clusters, ENDPOINT_PAUSE, "Pause")
    pause_cluster.on_state_changed do |state|
      handle_momentary(pause_cluster, "pause", state) { @controller.pause }
    end

    @volume_up = add_on_off_endpoint(clusters, ENDPOINT_VOLUME_UP, "Volume Up")
    volume_up_cluster.on_state_changed do |state|
      handle_momentary(volume_up_cluster, "volume up", state) { @controller.volume_up }
    end

    @volume_down = add_on_off_endpoint(clusters, ENDPOINT_VOLUME_DOWN, "Volume Down")
    volume_down_cluster.on_state_changed do |state|
      handle_momentary(volume_down_cluster, "volume down", state) { @controller.volume_down }
    end

    # NOTE: art_mode can run for tens of seconds when waking the TV from
    # standby; the button stays "on" until the action completes, then resets.
    @art_mode = add_on_off_endpoint(clusters, ENDPOINT_ART_MODE, "Art Mode")
    art_mode_cluster.on_state_changed do |state|
      handle_momentary(art_mode_cluster, "art mode", state) { @controller.art_mode }
    end

    clusters
  end

  protected def before_start : Nil
    interfaces = ip_addresses.map { |ip| "#{ip.address}(#{ip.family == Socket::Family::INET ? "v4" : "v6"})" }.join(", ")
    Log.info { "before_start: mdns interfaces=#{interfaces}" }
    Log.info { "before_start: deferring TV connection until commissioned; Matter UDP port=#{port}" }
  end

  protected def started_commissioning_mode : Nil
    Log.info { "device entered commissioning mode" }
    puts "Starting in Commissioning Mode"
    puts "The device is ready to be paired with a Matter controller."
    puts ""
    puts "mDNS Advertisement Active:"
    puts "  Service: _matterc._udp.local"
    puts "  Instance: #{responder.commissioning_instance_name || "<pending>"}"
    puts "  Hostname: #{hostname}"
    puts "  Port: #{port}"
    puts "  Discriminator: #{discriminator}"
    puts ""

    print_qr_code

    manual_code = setup_code
    puts "QR payload: #{qr_code_payload}"
    puts "Setup PIN: #{setup_pin}"
    puts "Manual pairing code: #{manual_code}"
    puts "chip-tool pairing command:"
    puts "  chip-tool pairing code 1 #{manual_code}"
    puts ""
  end

  protected def started_operational_mode : Nil
    Log.info { "device entered operational mode fabrics=#{fabric_table.size}" }
    puts "Starting in Operational Mode"
    puts "The device is commissioned and ready for use."
    puts ""

    fabric_table.all_fabrics.each do |fabric|
      puts "Operational Advertisement (Fabric #{fabric.fabric_index}):"
      puts "  Service: _matter._tcp.local"
      puts "  Fabric ID: 0x#{fabric.fabric_id.to_s(16).upcase}"
      puts "  Node ID: 0x#{fabric.node_id.to_s(16).upcase}"
      puts ""
    end
  end

  protected def on_started : Nil
    Log.info { "on_started: starting polling loop interval=#{@poll_interval.total_seconds}s" }
    @running.set(true)
    spawn { poll_loop }
  end

  protected def on_shutdown : Nil
    Log.info { "on_shutdown: stopping polling loop and closing TV connection" }
    @running.set(false)
    if @controller_connected.get
      @controller.close
      @controller_connected.set(false)
    end
  rescue ex
    Log.warn(exception: ex) { "controller close failed" }
  end

  private def poll_loop : Nil
    Log.info { "poll loop started" }
    waiting_for_commissioning = false

    while @running.get
      begin
        if fabric_table.empty?
          unless waiting_for_commissioning
            Log.info { "poll loop: waiting for commissioning before TV sync/connect" }
            waiting_for_commissioning = true
          end

          if @controller_connected.get
            begin
              @controller.close
            rescue
            end
            @controller_connected.set(false)
          end

          sleep @poll_interval
          next
        end

        if waiting_for_commissioning
          Log.info { "poll loop: commissioning complete; enabling TV sync/connect" }
          waiting_for_commissioning = false
        end

        unless @controller_connected.get
          Log.info { "poll loop: connecting to TV" }
          @controller.connect
          @controller_connected.set(true)
          Log.info { "poll loop: TV connected" }
        end

        sync_power_from_tv(raise_on_error: true)
        sleep @poll_interval
      rescue ex
        Log.warn(exception: ex) { "poll loop: TV sync/connect failed; retrying in #{CONNECT_RETRY_DELAY.total_seconds}s" }
        if @controller_connected.get
          begin
            @controller.close
          rescue
          end
          @controller_connected.set(false)
        end
        sleep CONNECT_RETRY_DELAY
      end
    end
    Log.info { "poll loop exited" }
  end

  protected def default_ip_addresses : Array(Socket::IPAddress)
    ips = [] of Socket::IPAddress

    begin
      socket = UDPSocket.new(:inet6)
      socket.connect("2606:4700:4700::1111", 53)
      addr = socket.local_address
      socket.close
      ips << Socket::IPAddress.new(addr.address, 0)
    rescue
    end

    begin
      socket = UDPSocket.new(:inet)
      socket.connect("8.8.8.8", 80)
      addr = socket.local_address
      socket.close
      ips << Socket::IPAddress.new(addr.address, 0)
    rescue
    end

    ips << Socket::IPAddress.new("127.0.0.1", 0) if ips.empty?
    ips
  end

  # Power is a real switch: on → turn the TV on, off → turn it off (the TV
  # power-off holds the key for ~4s, hence the fiber).
  private def handle_power(state : Bool) : Nil
    return if suppressed?

    spawn do
      @controller.power(state)
    rescue ex
      Log.warn(exception: ex) { "power action failed" }
    end
  end

  # Mute is optimistic: the TV only has a mute *toggle* with no read-back, so
  # any flip of the Matter switch sends one toggle and the switch position is
  # the assumed state (it can drift if the physical remote is used).
  private def handle_mute(state : Bool) : Nil
    return if suppressed?

    spawn do
      Log.debug { "mute toggle (assumed #{state ? "muted" : "unmuted"})" }
      @controller.mute
    rescue ex
      Log.warn(exception: ex) { "mute action failed" }
    end
  end

  # Momentary buttons: only the off→on edge fires the action; the button then
  # resets itself to off (suppressed) so the next press is another edge.
  private def handle_momentary(cluster : ::Matter::Cluster::OnOffCluster, name : String,
                               state : Bool, &action : -> Nil) : Nil
    return if suppressed?
    return unless state

    spawn do
      begin
        action.call
      rescue ex
        Log.warn(exception: ex) { "#{name} action failed" }
      ensure
        sleep MOMENTARY_RESET_DELAY
        with_suppressed_callbacks { cluster.on = false }
      end
    end
  end

  private def suppressed? : Bool
    @suppress_callbacks.get > 0
  end

  private def with_suppressed_callbacks(& : -> Nil) : Nil
    @suppress_callbacks.add(1)
    yield
  ensure
    @suppress_callbacks.sub(1)
  end

  private def add_on_off_endpoint(clusters : Array(::Matter::Cluster::Base), endpoint_id : UInt16,
                                  label : String) : ::Matter::Cluster::OnOffCluster
    endpoint = ::Matter::DataType::EndpointNumber.new(endpoint_id)
    cluster = ::Matter::Cluster::OnOffCluster.new(endpoint)
    clusters << cluster.as(::Matter::Cluster::Base)
    clusters << identify_cluster(endpoint).as(::Matter::Cluster::Base)
    clusters << label_cluster(endpoint, label).as(::Matter::Cluster::Base)
    cluster
  end

  private def identify_cluster(endpoint : ::Matter::DataType::EndpointNumber) : ::Matter::Cluster::IdentifyCluster
    ::Matter::Cluster::IdentifyCluster.new(
      endpoint,
      identify_type: ::Matter::Cluster::IdentifyCluster::IdentifyType::VisibleLight
    )
  end

  private def label_cluster(endpoint : ::Matter::DataType::EndpointNumber, label : String) : ::Matter::Cluster::FixedLabelCluster
    ::Matter::Cluster::FixedLabelCluster.new(
      endpoint,
      [::Matter::Cluster::LabelStruct.new("name", label)]
    )
  end

  private def setup_code : String
    ::Matter::SetupPayload.generate_manual_code(discriminator, setup_pin)
  end

  private def qr_code_payload : String
    ::Matter::SetupPayload::QRCode.generate_qr_code(
      discriminator: discriminator,
      pin: setup_pin,
      vendor_id: vendor_id,
      product_id: product_id,
      flow: ::Matter::SetupPayload::QRCode::CommissionFlow::Standard,
      capabilities: ::Matter::SetupPayload::QRCode::DiscoveryCapability::BLE
    )
  end

  private def print_qr_code : Nil
    payload = qr_code_payload
    qr = Goban::QR.encode_string(payload, Goban::ECC::Level::Low)
    puts "Scan this QR code with your Matter controller app:"
    puts ""
    qr.print_to_console
    puts ""
  rescue ex
    puts "Failed to generate QR code: #{ex.message}"
  end
end
