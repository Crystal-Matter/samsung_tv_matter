require "./spec_helper"
require "json"

private def parse(yaml : String) : SamsungTvMatter::Config
  SamsungTvMatter::Config.parse(yaml)
end

private def tv(**changes) : String
  entry = {id: "living-room", name: "Frame TV", host: "192.0.2.20"}
  {tv: [entry.merge(changes)]}.to_json
end

describe SamsungTvMatter::Config do
  it "parses the example configuration" do
    config = parse(File.read("#{__DIR__}/../config.example.yaml"))
    config.tvs.map(&.id).should eq(["living-room"])
    config.tvs.first.host.should eq("192.0.2.20")
  end

  it "keeps the example within the schema's required fields" do
    schema = JSON.parse(File.read("#{__DIR__}/../config.schema.json"))
    required = schema["properties"]["tv"]["items"]["required"].as_a.map(&.as_s)
    example = YAML.parse(File.read("#{__DIR__}/../config.example.yaml"))["tv"][0].as_h.keys.map(&.as_s)
    (required - example).should be_empty
  end

  it "defaults what's optional" do
    entry = parse(tv).tvs.first
    entry.poll_interval.should eq(5)
    entry.client_name.should eq("Matter Bridge")
    entry.mac.should be_nil
  end

  it "derives stable unique IDs for the TV's two devices from its ID" do
    entry = parse(tv).tvs.first
    entry.unique_id.size.should eq(32)
    entry.controls_unique_id.size.should eq(32)
    entry.controls_unique_id.should_not eq(entry.unique_id)

    renamed = parse(tv(name: "Renamed", host: "192.0.2.99")).tvs.first
    renamed.unique_id.should eq(entry.unique_id)
    renamed.controls_unique_id.should eq(entry.controls_unique_id)
    parse(tv(id: "other")).tvs.first.unique_id.should_not eq(entry.unique_id)
  end

  it "names the controls after the TV, within a Matter name's 32 bytes" do
    parse(tv).tvs.first.controls_name.should eq("Frame TV Controls")
    parse(tv(name: "a" * 23)).tvs.first.controls_name.bytesize.should eq(32)
    expect_raises(ArgumentError, "tv[0].name must be nonempty and at most 23 bytes") { parse(tv(name: "a" * 24)) }
  end

  it "rejects unknown keys" do
    expect_raises(ArgumentError, "Invalid configuration") { parse(tv(token: "secret")) }
  end

  it "rejects an empty list" do
    expect_raises(ArgumentError, "tv must list at least one TV") { parse({tv: [] of String}.to_json) }
  end

  it "validates each field, naming the entry" do
    expect_raises(ArgumentError, "tv[0].id must be") { parse(tv(id: "Living Room")) }
    expect_raises(ArgumentError, "tv[0].name must be") { parse(tv(name: " ")) }
    expect_raises(ArgumentError, "tv[0].host must be") { parse(tv(host: "http://192.0.2.20/")) }
    expect_raises(ArgumentError, "tv[0].mac must be") { parse(tv(mac: "not-a-mac")) }
    expect_raises(ArgumentError, "tv[0].client_name must be") { parse(tv(client_name: "")) }
    expect_raises(ArgumentError, "tv[0].poll_interval must be") { parse(tv(poll_interval: 0)) }
  end

  it "takes a MAC address separated by ':' or '-'" do
    {"AA:BB:CC:DD:EE:FF", "aa-bb-cc-dd-ee-ff"}.each do |mac|
      parse(tv(mac: mac)).tvs.first.mac.should eq(mac)
    end
    expect_raises(ArgumentError, "tv[0].mac must be") { parse(tv(mac: "aabbccddeeff")) }
  end

  it "rejects a TV configured twice" do
    first = {id: "one", name: "One", host: "192.0.2.20"}
    expect_raises(ArgumentError, "tv[1].id \"one\" is already configured") do
      parse({tv: [first, first.merge({host: "192.0.2.21"})]}.to_json)
    end
    expect_raises(ArgumentError, "tv[1].host \"192.0.2.20\" is already configured") do
      parse({tv: [first, first.merge({id: "two"})]}.to_json)
    end
  end
end
