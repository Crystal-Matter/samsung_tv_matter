require "./spec_helper"

private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
private alias OnOff = Matter::Cluster::OnOff
private alias MediaPlayback = Matter::Cluster::MediaPlayback
private alias KeypadInput = Matter::Cluster::KeypadInput
private alias Key = Matter::Cluster::KeypadInput::CecKeyCode
private alias Descriptor = Matter::Cluster::Descriptor
private alias FixedLabel = Matter::Cluster::FixedLabel
private alias Bridge = SamsungTvMatter::Bridge
private alias Status = SamsungTvMatter::Controller::Status

# A TV that records what it's asked to do
private class FakeTv
  include SamsungTvMatter::Controller::Control

  getter calls = [] of String
  getter pairings = 0
  property? reachable = true
  property? power_on = true
  property? paired : Bool = true
  # whether somebody chooses Allow when the TV asks
  property? allows = true
  # whether the TV reports its new power state as soon as it's asked
  property? instant_power = true
  # the requests the TV fails
  property rejects = [] of String
  # runs while the power state is read, as a Matter request arriving then would
  property during_status : Proc(Nil)?

  def pair : Nil
    @pairings += 1
    raise SamsungTV::UnauthorizedError.new("TV rejected the remote (not authorised)") unless allows?
    @paired = true
  end

  def close : Nil
  end

  def status : Status
    @during_status.try(&.call)
    Status.new(reachable?, reachable? && power_on?)
  end

  def power(on : Bool) : Nil
    record("power #{on ? "on" : "off"}")
    @power_on = on if instant_power?
  end

  def art_mode : Nil
    record("art mode")
  end

  def key(code : String) : Nil
    record(code)
  end

  private def record(call : String) : Nil
    raise SamsungTV::ConnectionError.new("could not connect") if @rejects.includes?(call)
    @calls << call
  end
end

private LIVING = {id: "living-room", name: "Frame TV", host: "192.0.2.20"}
private STUDY  = {id: "study", name: "Study TV", host: "192.0.2.21"}

private def config_for(*tvs) : SamsungTvMatter::Config
  SamsungTvMatter::Config.parse({tv: tvs.to_a}.to_json)
end

# Every TV gets a fake of its own, kept by the TV's ID
private def bridge_for(config : SamsungTvMatter::Config, fakes : Hash(String, FakeTv) = {} of String => FakeTv,
                       storage : Matter::Storage::Backend = Matter::Storage::Memory.new) : Bridge
  connector = ->(tv : SamsungTvMatter::TvConfig) do
    (fakes[tv.id] ||= FakeTv.new).as(SamsungTvMatter::Controller::Control)
  end
  Bridge.new(config, storage, connector, port: 0, ip_addresses: [Socket::IPAddress.new("127.0.0.1", 0)],
    momentary_reset: 1.millisecond)
end

# A bridge with one TV whose power state has been read once
private def living(fake : FakeTv = FakeTv.new) : {Bridge, FakeTv}
  bridge = bridge_for(config_for(LIVING), {"living-room" => fake})
  bridge.tvs.first.process.should be_true
  {bridge, fake}
end

private def device(bridge : Bridge, name : String) : Matter::Endpoint
  bridge.endpoint_ids.each do |id|
    endpoint = bridge.node.endpoint!(id)
    return endpoint if endpoint.get_cluster(Info).try(&.node_label) == name
  end
  raise "no device named #{name}"
end

private def player(bridge : Bridge, name : String = "Frame TV") : Matter::Endpoint
  device(bridge, name)
end

private def switches(bridge : Bridge, name : String = "Frame TV") : Array(Matter::Endpoint)
  parent = device(bridge, "#{name} Controls").number
  bridge.endpoint_ids.sort.map { |id| bridge.node.endpoint!(id) }.select { |endpoint| endpoint.parent_endpoint_id == parent }
end

private def label(endpoint : Matter::Endpoint) : String
  endpoint.get_cluster!(FixedLabel).label_list.first.value
end

private def switch(bridge : Bridge, name : String) : OnOff
  switches(bridge).find! { |endpoint| label(endpoint) == name }.get_cluster!(OnOff)
end

# Changes an attribute as a Matter request would, under the protocol lock
private def turn(bridge : Bridge, name : String, on : Bool) : Nil
  bridge.with_protocol_lock { switch(bridge, name).on = on }
end

private def press(bridge : Bridge, key : Key) : KeypadInput::Status
  bridge.with_protocol_lock do
    player(bridge).get_cluster!(KeypadInput).send_key(KeypadInput::SendKeyRequest.new(key.value)).status
  end
end

private def playback(bridge : Bridge) : MediaPlayback
  player(bridge).get_cluster!(MediaPlayback)
end

private def wait_until(timeout : Time::Span = 2.seconds, &) : Nil
  deadline = Time.instant + timeout
  until yield
    raise "condition not met within #{timeout}" if Time.instant > deadline
    sleep 1.millisecond
  end
end

describe SamsungTvMatter::Bridge do
  it "bridges each TV as a video player and a device with its controls under it" do
    bridge = bridge_for(config_for(LIVING, STUDY))
    aggregator = bridge.node.endpoint!(Bridge::AGGREGATOR_ENDPOINT)

    {"Frame TV", "Study TV"}.each do |name|
      video = player(bridge, name)
      video.parent_endpoint_id.should eq(Bridge::AGGREGATOR_ENDPOINT)
      types = video.get_cluster!(Descriptor).device_type_list.map(&.device_type)
      types.should contain(Matter::DeviceType::BASIC_VIDEO_PLAYER)
      types.should contain(Matter::DeviceType::BRIDGED_NODE)
      video.get_cluster(OnOff).should_not be_nil
      video.get_cluster(MediaPlayback).should_not be_nil
      video.get_cluster(KeypadInput).should_not be_nil

      group = device(bridge, "#{name} Controls")
      group.parent_endpoint_id.should eq(Bridge::AGGREGATOR_ENDPOINT)
      group.get_cluster!(Descriptor).device_type_list.map(&.device_type).should eq([Matter::DeviceType::BRIDGED_NODE])
      parts = switches(bridge, name)
      parts.map { |endpoint| label(endpoint) }.should eq(Bridge::CONTROLS.values.to_a)
      group.get_cluster!(Descriptor).parts_list.sort.should eq(parts.map(&.number))
      parts.each do |endpoint|
        endpoint.get_cluster!(Descriptor).device_type_list.map(&.device_type).should eq([Matter::DeviceType::ON_OFF_LIGHT_SWITCH])
      end
    end

    aggregator.get_cluster!(Descriptor).parts_list.size.should eq(2 * (2 + Bridge::CONTROLS.size))
    player(bridge, "Frame TV").get_cluster!(Info).unique_id
      .should_not eq(device(bridge, "Frame TV Controls").get_cluster!(Info).unique_id)
  end

  it "labels every control, and numbers them so they can be told apart" do
    bridge = bridge_for(config_for(LIVING))

    tags = switches(bridge).map(&.get_cluster!(Descriptor).tag_list)
    tags.map(&.find! { |tag| tag.mfg_code.nil? && tag.namespace_id == 7 }.tag).should eq([1, 2, 3, 4, 5, 6, 7])
    tags.map(&.find!(&.mfg_code).label).should eq(Bridge::CONTROLS.values.to_a)
    switches(bridge).map { |endpoint| label(endpoint) }
      .should eq(["Power", "Mute", "Play", "Pause", "Volume Up", "Volume Down", "Art Mode"])
  end

  it "says where every control sits on a remote, with Common Position tags" do
    bridge = bridge_for(config_for(LIVING))

    positions = switches(bridge).to_h do |endpoint|
      tags = endpoint.get_cluster!(Descriptor).tag_list.select { |tag| tag.mfg_code.nil? && tag.namespace_id == 8 }
      tags.each(&.label.should(be_nil))
      {label(endpoint), tags.map(&.tag).sort!}
    end
    # left 0, right 1, top 2, bottom 3, middle 4
    positions.should eq({
      "Power" => [0, 2], "Art Mode" => [1, 2],
      "Volume Down" => [0], "Mute" => [4], "Volume Up" => [1],
      "Play" => [0, 3], "Pause" => [1, 3],
    })
  end

  it "keeps its pairing code across restarts" do
    storage = Matter::Storage::Memory.new
    first = bridge_for(config_for(LIVING), storage: storage)
    code = {first.discriminator, first.setup_pin, first.unique_id}
    second = bridge_for(config_for(LIVING), storage: storage)
    {second.discriminator, second.setup_pin, second.unique_id}.should eq(code)
  end

  it "shows the TV's power on both devices without sending it back as requests" do
    bridge, fake = living
    switch(bridge, "Power").on?.should be_true
    player(bridge).get_cluster!(OnOff).on?.should be_true
    player(bridge).get_cluster!(Info).reachable?.should be_true
    device(bridge, "Frame TV Controls").get_cluster!(Info).reachable?.should be_true

    fake.power_on = false
    bridge.tvs.first.process
    switch(bridge, "Power").on?.should be_false
    player(bridge).get_cluster!(OnOff).on?.should be_false
    fake.calls.should be_empty
  end

  it "turns the TV on and off from either device, and moves the other's switch" do
    bridge, fake = living
    turn(bridge, "Power", false)
    player(bridge).get_cluster!(OnOff).on?.should be_false
    bridge.tvs.first.process
    fake.calls.should eq(["power off"])

    bridge.with_protocol_lock { player(bridge).get_cluster!(OnOff).on = true }
    switch(bridge, "Power").on?.should be_true
    bridge.tvs.first.process
    fake.calls.should eq(["power off", "power on"])
  end

  it "sends only the newest of two power requests that haven't been sent" do
    bridge, fake = living
    turn(bridge, "Power", false)
    turn(bridge, "Power", true)
    bridge.tvs.first.process
    fake.calls.should eq(["power on"])
  end

  it "keeps showing the power that was asked for while the TV gets there" do
    bridge, fake = living
    fake.power_on = false
    # the TV takes a few seconds to say it's on
    fake.instant_power = false
    bridge.tvs.first.process
    switch(bridge, "Power").on?.should be_false

    turn(bridge, "Power", true)
    2.times { bridge.tvs.first.process }
    fake.calls.should eq(["power on"])
    switch(bridge, "Power").on?.should be_true
    player(bridge).get_cluster!(OnOff).on?.should be_true

    fake.power_on = true
    bridge.tvs.first.process
    fake.power_on = false
    bridge.tvs.first.process
    switch(bridge, "Power").on?.should be_false
  end

  it "shows what the TV reports when a power request fails" do
    bridge, fake = living
    fake.rejects << "power off"
    turn(bridge, "Power", false)
    bridge.tvs.first.process
    switch(bridge, "Power").on?.should be_true
    player(bridge).get_cluster!(OnOff).on?.should be_true
  end

  it "presses mute for each flip of its switch" do
    bridge, fake = living
    turn(bridge, "Mute", true)
    bridge.tvs.first.process
    turn(bridge, "Mute", false)
    bridge.tvs.first.process
    fake.calls.should eq(["KEY_MUTE", "KEY_MUTE"])
    switch(bridge, "Mute").on?.should be_false
  end

  it "presses a key for each momentary button, which turns itself back off" do
    bridge, fake = living
    {"Play" => "KEY_PLAY", "Pause" => "KEY_PAUSE", "Volume Up" => "KEY_VOLUP", "Volume Down" => "KEY_VOLDOWN",
     "Art Mode" => "art mode"}.each do |name, call|
      turn(bridge, name, true)
      bridge.tvs.first.process
      fake.calls.last.should eq(call)
      wait_until { switch(bridge, name).off? }
    end

    # turning itself off isn't another press, and the button works again
    bridge.tvs.first.process
    fake.calls.size.should eq(5)
    turn(bridge, "Volume Up", true)
    bridge.tvs.first.process
    fake.calls.last.should eq("KEY_VOLUP")
    fake.calls.size.should eq(6)
  end

  it "ignores a momentary button being switched off" do
    bridge, fake = living
    turn(bridge, "Play", false)
    bridge.tvs.first.process
    fake.calls.should be_empty
  end

  it "turns a momentary button back off when the TV fails its key" do
    bridge, fake = living
    fake.rejects << "KEY_VOLUP"
    turn(bridge, "Volume Up", true)
    bridge.tvs.first.process
    wait_until { switch(bridge, "Volume Up").off? }
    fake.calls.should be_empty
  end

  it "plays, pauses and stops from the video player's commands" do
    bridge, fake = living
    media = playback(bridge)
    media.current_state.should eq(MediaPlayback::PlaybackState::NotPlaying)

    bridge.with_protocol_lock { media.play.status }.should eq(MediaPlayback::PlaybackStatus::Success)
    media.current_state.should eq(MediaPlayback::PlaybackState::Playing)
    bridge.with_protocol_lock { media.pause.status }.should eq(MediaPlayback::PlaybackStatus::Success)
    media.current_state.should eq(MediaPlayback::PlaybackState::Paused)
    bridge.with_protocol_lock { media.stop.status }.should eq(MediaPlayback::PlaybackStatus::Success)
    media.current_state.should eq(MediaPlayback::PlaybackState::NotPlaying)

    bridge.tvs.first.process
    fake.calls.should eq(["KEY_PLAY", "KEY_PAUSE", "KEY_STOP"])
  end

  it "follows the play and pause buttons on the video player" do
    bridge, _ = living
    turn(bridge, "Play", true)
    playback(bridge).current_state.should eq(MediaPlayback::PlaybackState::Playing)
    turn(bridge, "Pause", true)
    playback(bridge).current_state.should eq(MediaPlayback::PlaybackState::Paused)
  end

  it "stops showing playback when the TV turns off, and refuses playback commands" do
    bridge, fake = living
    media = playback(bridge)
    bridge.with_protocol_lock { media.play }
    bridge.tvs.first.process

    fake.power_on = false
    bridge.tvs.first.process
    media.current_state.should eq(MediaPlayback::PlaybackState::NotPlaying)
    bridge.with_protocol_lock { media.play.status }.should eq(MediaPlayback::PlaybackStatus::InvalidStateForCommand)
    bridge.tvs.first.process
    fake.calls.should eq(["KEY_PLAY"])
  end

  it "presses the remote's keys from the video player's keypad" do
    bridge, fake = living
    {Key::Select => "KEY_ENTER", Key::Up => "KEY_UP", Key::RootMenu => "KEY_HOME", Key::Exit => "KEY_RETURN",
     Key::SetupMenu => "KEY_MENU", Key::Numbers7 => "KEY_7", Key::ChannelUp => "KEY_CHUP",
     Key::VolumeDown => "KEY_VOLDOWN", Key::Mute => "KEY_MUTE", Key::InputSelect => "KEY_SOURCE",
     Key::FastForward => "KEY_FF"}.each do |key, call|
      press(bridge, key).should eq(KeypadInput::Status::Success)
      bridge.tvs.first.process
      fake.calls.last.should eq(call)
    end

    press(bridge, Key::Play).should eq(KeypadInput::Status::Success)
    playback(bridge).current_state.should eq(MediaPlayback::PlaybackState::Playing)
    press(bridge, Key::Eject).should eq(KeypadInput::Status::UnsupportedKey)
  end

  it "turns the TV on and off from the keypad's power keys" do
    bridge, fake = living
    press(bridge, Key::PowerOffFunction).should eq(KeypadInput::Status::Success)
    switch(bridge, "Power").on?.should be_false
    player(bridge).get_cluster!(OnOff).on?.should be_false
    bridge.tvs.first.process

    # a TV that's off takes no other key
    press(bridge, Key::Up).should eq(KeypadInput::Status::InvalidKeyInCurrentState)
    press(bridge, Key::Power).should eq(KeypadInput::Status::Success)
    bridge.tvs.first.process
    press(bridge, Key::PowerOnFunction).should eq(KeypadInput::Status::Success)
    bridge.tvs.first.process
    fake.calls.should eq(["power off", "power on", "power on"])
  end

  it "doesn't show an old power state over a change that's waiting to be sent" do
    bridge, fake = living
    fake.during_status = -> { turn(bridge, "Power", false) }
    bridge.tvs.first.process
    switch(bridge, "Power").on?.should be_false

    fake.during_status = nil
    bridge.tvs.first.process
    fake.calls.should eq(["power off"])
  end

  it "asks a TV that's on to allow the bridge, and tries again until it does" do
    fake = FakeTv.new
    fake.paired = false
    fake.allows = false
    bridge = bridge_for(config_for(LIVING), {"living-room" => fake})

    bridge.tvs.first.process.should be_false
    bridge.tvs.first.process.should be_false
    fake.pairings.should eq(2)
    # the TV answers, so it's there
    player(bridge).get_cluster!(Info).reachable?.should be_true

    fake.allows = true
    bridge.tvs.first.process.should be_true
    bridge.tvs.first.process.should be_true
    fake.pairings.should eq(3)
  end

  it "waits for a TV in standby to turn on before asking it to allow the bridge" do
    fake = FakeTv.new
    fake.paired = false
    fake.power_on = false
    bridge = bridge_for(config_for(LIVING), {"living-room" => fake})

    bridge.tvs.first.process.should be_true
    fake.pairings.should eq(0)
    fake.power_on = true
    bridge.tvs.first.process.should be_true
    fake.pairings.should eq(1)
  end

  it "shows a TV that has never answered as not responding after three tries" do
    fake = FakeTv.new
    fake.paired = false
    fake.reachable = false
    bridge = bridge_for(config_for(LIVING), {"living-room" => fake})
    info = player(bridge).get_cluster!(Info)

    3.times { bridge.tvs.first.process }
    info.reachable?.should be_false
    device(bridge, "Frame TV Controls").get_cluster!(Info).reachable?.should be_false

    fake.reachable = true
    bridge.tvs.first.process
    info.reachable?.should be_true
  end

  it "keeps a paired TV that's fully off reachable, so it can be turned on" do
    fake = FakeTv.new
    fake.reachable = false
    bridge = bridge_for(config_for(LIVING), {"living-room" => fake})

    4.times { bridge.tvs.first.process }
    player(bridge).get_cluster!(Info).reachable?.should be_true
    switch(bridge, "Power").on?.should be_false

    turn(bridge, "Power", true)
    bridge.tvs.first.process
    fake.calls.should eq(["power on"])
  end

  it "keeps each TV's endpoints when the configuration is reordered or renamed" do
    storage = Matter::Storage::Memory.new
    first = bridge_for(config_for(LIVING, STUDY), storage: storage)
    endpoints = {"Frame TV", "Frame TV Controls", "Study TV", "Study TV Controls"}.map { |name| device(first, name).number }
    parts = switches(first, "Study TV").map(&.number)

    second = bridge_for(config_for(STUDY, LIVING.merge({name: "Lounge TV", host: "192.0.2.30"})), storage: storage)
    {"Lounge TV", "Lounge TV Controls", "Study TV", "Study TV Controls"}.map { |name| device(second, name).number }
      .should eq(endpoints)
    switches(second, "Study TV").map(&.number).should eq(parts)
    second.record_structure.should be_false
  end

  it "removes a TV that left the configuration and never reuses its endpoints" do
    storage = Matter::Storage::Memory.new
    first = bridge_for(config_for(LIVING, STUDY), storage: storage)
    first.record_structure
    highest = first.endpoint_ids.max

    second = bridge_for(config_for(LIVING), storage: storage)
    # the aggregator, the two devices and the switches
    second.endpoint_ids.size.should eq(1 + 2 + Bridge::CONTROLS.size)
    second.record_structure.should be_true

    third = bridge_for(config_for(LIVING, STUDY), storage: storage)
    device(third, "Study TV").number.should be > highest
    switches(third, "Study TV").each(&.number.should(be > highest))
  end
end

describe SamsungTvMatter::Controller do
  it "keeps each TV's pairing token in a file named after its ID" do
    config = SamsungTvMatter::Config.parse({tv: [LIVING]}.to_json).tvs.first
    SamsungTvMatter::Controller.token_file("/data", config).should eq("/data/living-room.token")
  end
end
