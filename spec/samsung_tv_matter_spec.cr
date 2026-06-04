require "./spec_helper"

private class FakeTVControl
  include SamsungTvMatter::Controller::Control

  getter power_calls : Array(Bool) = [] of Bool
  getter mute_calls : Int32 = 0
  getter play_calls : Int32 = 0
  getter pause_calls : Int32 = 0
  getter volume_up_calls : Int32 = 0
  getter volume_down_calls : Int32 = 0
  getter art_mode_calls : Int32 = 0

  # Satisfies `Control#power_on?` and provides the test's state setter.
  property? power_on : Bool = false

  def connect : Nil
  end

  def close : Nil
  end

  def power(target_on : Bool) : Nil
    @power_calls << target_on
  end

  def mute : Nil
    @mute_calls += 1
  end

  def play : Nil
    @play_calls += 1
  end

  def pause : Nil
    @pause_calls += 1
  end

  def volume_up : Nil
    @volume_up_calls += 1
  end

  def volume_down : Nil
    @volume_down_calls += 1
  end

  def art_mode : Nil
    @art_mode_calls += 1
  end
end

private def build_device(control : FakeTVControl, storage_file : String) : SamsungTvMatter::Matter
  File.delete?(storage_file)
  SamsungTvMatter::Matter.new(control, storage_file: storage_file, poll_interval: 60.seconds, port: 0)
end

describe SamsungTvMatter::Matter do
  it "maps the power endpoint to power on/off actions" do
    control = FakeTVControl.new
    device = build_device(control, "/tmp/spec_tv_power_storage.json")

    device.power_cluster.on = true
    wait_until { control.power_calls.size == 1 }
    device.power_cluster.on = false
    wait_until { control.power_calls.size == 2 }

    control.power_calls.should eq([true, false])
  end

  it "sends a mute toggle for each flip of the mute endpoint" do
    control = FakeTVControl.new
    device = build_device(control, "/tmp/spec_tv_mute_storage.json")

    device.mute_cluster.on = true
    wait_until { control.mute_calls == 1 }
    device.mute_cluster.on = false
    wait_until { control.mute_calls == 2 }

    control.mute_calls.should eq(2)
  end

  it "fires momentary buttons once and auto-resets them to off" do
    control = FakeTVControl.new
    device = build_device(control, "/tmp/spec_tv_momentary_storage.json")

    device.play_cluster.on = true
    wait_until { control.play_calls == 1 }
    wait_until { device.play_cluster.off? }

    device.pause_cluster.on = true
    wait_until { control.pause_calls == 1 }
    wait_until { device.pause_cluster.off? }

    device.volume_up_cluster.on = true
    wait_until { control.volume_up_calls == 1 }
    wait_until { device.volume_up_cluster.off? }

    device.volume_down_cluster.on = true
    wait_until { control.volume_down_calls == 1 }
    wait_until { device.volume_down_cluster.off? }

    device.art_mode_cluster.on = true
    wait_until { control.art_mode_calls == 1 }
    wait_until { device.art_mode_cluster.off? }

    # The auto-reset (on -> off) must not fire the action again, and the
    # buttons must be re-armed for the next press.
    sleep 50.milliseconds
    control.play_calls.should eq(1)
    control.pause_calls.should eq(1)
    control.volume_up_calls.should eq(1)
    control.volume_down_calls.should eq(1)
    control.art_mode_calls.should eq(1)

    device.play_cluster.on = true
    wait_until { control.play_calls == 2 }
  end

  it "ignores momentary endpoints being switched off manually" do
    control = FakeTVControl.new
    device = build_device(control, "/tmp/spec_tv_momentary_off_storage.json")

    device.play_cluster.on = false
    sleep 50.milliseconds

    control.play_calls.should eq(0)
  end

  it "syncs TV power state into the power endpoint without feedback loops" do
    control = FakeTVControl.new
    device = build_device(control, "/tmp/spec_tv_sync_storage.json")

    control.power_on = true
    device.sync_power_from_tv
    device.power_cluster.on?.should be_true

    control.power_on = false
    device.sync_power_from_tv
    device.power_cluster.off?.should be_true

    # Suppression: the sync must not have invoked the power handler.
    sleep 50.milliseconds
    control.power_calls.should be_empty
  end
end
