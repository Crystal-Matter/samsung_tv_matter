module SamsungTvMatter
  # One TV, which is two bridged Matter devices: a video player, and a group of
  # switches for home apps that don't show video players yet.
  #
  # Matter requests only record what's wanted, under the protocol lock. The
  # TV's worker fiber then talks to the TV, because a request to it can take
  # seconds and would hold up every other Matter request.
  class Tv
    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private alias OnOff = Matter::Cluster::OnOff
    private alias MediaPlayback = Matter::Cluster::MediaPlayback
    private alias KeypadInput = Matter::Cluster::KeypadInput
    private alias Key = KeypadInput::CecKeyCode
    private alias Control = Controller::Control
    private alias Status = Controller::Status

    # How long to wait before trying again when the TV hasn't accepted the bridge
    RETRY = 5.seconds
    # Passes in a row without an answer before home apps show a TV that has
    # never been paired as not responding
    FAILURES_UNTIL_UNREACHABLE = 3
    # Requests waiting for the worker. More than this means it's stuck.
    MAX_QUEUED = 16
    # How long shutdown waits for a request to the TV to finish
    STOP_TIMEOUT = 2.seconds
    # How long a momentary button stays on once its key was sent
    MOMENTARY_RESET = 300.milliseconds
    # How long the TV has to reach the power state that was asked for before
    # the switches go back to what it reports
    POWER_SETTLE = 30.seconds

    # The remote control key each video player key presses
    KEYS = {
      Key::Select                 => "KEY_ENTER",
      Key::Up                     => "KEY_UP",
      Key::Down                   => "KEY_DOWN",
      Key::Left                   => "KEY_LEFT",
      Key::Right                  => "KEY_RIGHT",
      Key::RootMenu               => "KEY_HOME",
      Key::SetupMenu              => "KEY_MENU",
      Key::Exit                   => "KEY_RETURN",
      Key::Number0OrNumber10      => "KEY_0",
      Key::Numbers1               => "KEY_1",
      Key::Numbers2               => "KEY_2",
      Key::Numbers3               => "KEY_3",
      Key::Numbers4               => "KEY_4",
      Key::Numbers5               => "KEY_5",
      Key::Numbers6               => "KEY_6",
      Key::Numbers7               => "KEY_7",
      Key::Numbers8               => "KEY_8",
      Key::Numbers9               => "KEY_9",
      Key::Enter                  => "KEY_ENTER",
      Key::ChannelUp              => "KEY_CHUP",
      Key::ChannelDown            => "KEY_CHDOWN",
      Key::PreviousChannel        => "KEY_PRECH",
      Key::InputSelect            => "KEY_SOURCE",
      Key::DisplayInformation     => "KEY_INFO",
      Key::ElectronicProgramGuide => "KEY_GUIDE",
      Key::VolumeUp               => "KEY_VOLUP",
      Key::VolumeDown             => "KEY_VOLDOWN",
      Key::Mute                   => "KEY_MUTE",
      Key::Play                   => "KEY_PLAY",
      Key::Pause                  => "KEY_PAUSE",
      Key::Stop                   => "KEY_STOP",
      Key::Rewind                 => "KEY_REWIND",
      Key::FastForward            => "KEY_FF",
    }

    # Video player keys that change the TV's power
    POWER_KEYS = {Key::Power, Key::PowerToggleFunction, Key::PowerOnFunction, Key::PowerOffFunction}

    SUPPORTED_KEYS = KEYS.keys + POWER_KEYS.to_a

    enum Action
      Power
      ArtMode
      Key
    end

    # Something to ask of the TV. *button* is the momentary switch that asked,
    # which goes back off afterwards.
    record Command, action : Action, on : Bool = false, key : String = "", button : OnOff? = nil do
      def to_s(io : IO) : Nil
        case action
        in .power?    then io << "power " << (on ? "on" : "off")
        in .art_mode? then io << "art mode"
        in .key?      then io << key
        end
      end
    end

    # The clusters of a TV's endpoints
    record Controls,
      # the video player
      player : Info,
      player_power : OnOff,
      playback : MediaPlayback,
      keypad : KeypadInput,
      # the grouped controls
      info : Info,
      power : OnOff,
      mute : OnOff,
      play : OnOff,
      pause : OnOff,
      volume_up : OnOff,
      volume_down : OnOff,
      art_mode : OnOff

    getter config : TvConfig

    @control : Control?
    @failures = 0
    @failure : String?
    @waiting_to_pair = false
    @waiting_for_commissioning = false
    @answered = false

    # Everything below is read and changed under the protocol lock
    @queue = [] of Command
    @publishing = false
    # The power state that was asked for, until the TV reports it or the time runs out
    @power_wanted : Bool?
    @power_deadline = Time.instant

    @wake = Channel(Nil).new(1)
    @stopping = Channel(Nil).new
    @worker_done : Channel(Nil)?

    def initialize(@config : TvConfig, @controls : Controls, @device : Bridge,
                   @connector : TvConfig -> Control, @retry : Time::Span = RETRY,
                   @momentary_reset : Time::Span = MOMENTARY_RESET)
      @controls.player.node_label = @config.name
      @controls.info.node_label = @config.controls_name
      reachable(false)

      @controls.power.on_state_changed { |state| power_requested(state, @controls.player_power) unless @publishing }
      @controls.player_power.on_state_changed { |state| power_requested(state, @controls.power) unless @publishing }
      # the TV only has a mute toggle, so either way the switch moves is a press
      @controls.mute.on_state_changed { |_| request(Command.new(:key, key: KEYS[Key::Mute])) unless @publishing }
      momentary(@controls.play, Command.new(:key, key: KEYS[Key::Play], button: @controls.play))
      momentary(@controls.pause, Command.new(:key, key: KEYS[Key::Pause], button: @controls.pause))
      momentary(@controls.volume_up, Command.new(:key, key: KEYS[Key::VolumeUp], button: @controls.volume_up))
      momentary(@controls.volume_down, Command.new(:key, key: KEYS[Key::VolumeDown], button: @controls.volume_down))
      momentary(@controls.art_mode, Command.new(:art_mode, button: @controls.art_mode))

      @controls.playback.on_command { |command, _| playback_requested(command) }
      @controls.keypad.on_send_key { |key| key_pressed(key) }
    end

    def description : String
      @config.description
    end

    # Starts the worker that talks to the TV
    def start : Nil
      done = Channel(Nil).new
      @worker_done = done
      spawn(name: "tv #{@config.id}") do
        work
      ensure
        done.close
      end
    end

    def stop : Nil
      return if @stopping.closed?

      @stopping.close
      if done = @worker_done
        select
        when done.receive?
        when timeout(STOP_TIMEOUT)
        end
      end
      @control.try(&.close)
    rescue error
      Log.debug(exception: error) { "TV #{description} didn't close cleanly" }
    end

    # One pass of the worker: sends what was asked for, reads the TV's power
    # state, and pairs with a TV that's on and hasn't accepted the bridge yet.
    # Returns false when it should run again soon. Run without the protocol lock.
    def process : Bool
      commands = @device.with_protocol_lock do
        taken = @queue.dup
        @queue.clear
        taken
      end

      control = @control ||= @connector.call(@config)
      commands.each { |command| execute(control, command) }
      status = control.status
      paired = pair(control, status)
      @device.with_protocol_lock { answered(status, control.paired?) }
      paired
    rescue error
      failed(error)
      false
    end

    private def work : Nil
      until @stopping.closed?
        settled = commissioned? && process
        select
        when @stopping.receive?
          break
        when @wake.receive
        when timeout(settled ? @config.poll_interval.seconds : @retry)
        end
      end
    end

    # The TV is left alone until a home app has the bridge, so its Allow prompt
    # appears when somebody is there to accept it
    private def commissioned? : Bool
      return true if @device.commissioned?

      unless @waiting_for_commissioning
        Log.info { "TV #{description} is contacted once the bridge is added to a home" }
        @waiting_for_commissioning = true
      end
      false
    end

    # False while the TV is on and hasn't accepted the bridge. A TV in standby
    # can't show its prompt, so that waits until it's on.
    private def pair(control : Control, status : Status) : Bool
      return true if control.paired? || !status.power_on?

      control.pair
      Log.info { "TV #{description} accepted the bridge" }
      @waiting_to_pair = false
      true
    rescue error : SamsungTV::Error
      unless @waiting_to_pair
        Log.warn { "TV #{description} is waiting for you to choose Allow on its screen. #{error.message}" }
        @waiting_to_pair = true
      end
      false
    end

    private def execute(control : Control, command : Command) : Nil
      Log.info { "TV #{description} #{command}" }
      case command.action
      in .power?    then control.power(command.on)
      in .art_mode? then control.art_mode
      in .key?      then control.key(command.key)
      end
    rescue error
      Log.warn { "TV #{description} #{command} failed. #{error.message || error.class.name}" }
      # the power state read after this shows what the TV did
      @device.with_protocol_lock { @power_wanted = nil } if command.action.power?
    ensure
      if button = command.button
        release(button)
      end
    end

    # Turns a momentary button back off, after long enough for a home app to
    # show that it was pressed
    private def release(button : OnOff) : Nil
      spawn(name: "tv #{@config.id} button") do
        select
        when @stopping.receive?
        when timeout(@momentary_reset)
          @device.with_protocol_lock { show(button, false) }
        end
      end
    end

    # Call under the protocol lock
    private def answered(status : Status, paired : Bool) : Nil
      if status.reachable?
        if @failure
          Log.info { "TV #{description} is responding again" }
        elsif !@answered
          Log.info { "TV #{description} found at #{@config.host}, #{status.power_on? ? "on" : "in standby"}" }
        end
        @answered = true
        @failures = 0
        @failure = nil
        reachable(true)
      elsif paired || @answered
        # a TV that's fully off doesn't answer, and can still be turned on
        reachable(true)
      else
        @failures += 1
        if @failures == FAILURES_UNTIL_UNREACHABLE
          Log.warn { "TV #{description} isn't answering at #{@config.host}. It may be off, or the address may be wrong" }
          reachable(false)
        end
      end

      # something was asked for while the state was read, so it's already out
      # of date. The pass that sends the request reads it again.
      publish(status) if @queue.empty?
    end

    private def failed(error : Exception) : Nil
      message = error.message || error.class.name
      return if message == @failure

      Log.warn { "TV #{description} isn't responding. #{message}. Trying again every #{@retry.total_seconds.to_i} seconds" }
      @failure = message
    end

    # Shows the TV's power state. Call under the protocol lock.
    private def publish(status : Status) : Nil
      on = status.power_on?
      unless (wanted = @power_wanted).nil?
        if on == wanted || Time.instant >= @power_deadline
          @power_wanted = nil
        else
          # the TV is still getting there
          on = wanted
        end
      end

      publishing do
        @controls.power.on = on
        @controls.player_power.on = on
        stopped unless on
      end
    end

    # The TV doesn't say what it's playing, so the player shows what was last asked for
    private def playing(state : MediaPlayback::PlaybackState) : Nil
      @controls.playback.report_state(state) unless @controls.playback.current_state == state
    end

    private def stopped : Nil
      playing(MediaPlayback::PlaybackState::NotPlaying)
    end

    private def reachable(state : Bool) : Nil
      @controls.player.reachable = state unless @controls.player.reachable? == state
      @controls.info.reachable = state unless @controls.info.reachable? == state
    end

    private def show(switch : OnOff, on : Bool) : Nil
      publishing { switch.on = on }
    end

    # Attribute changes made here aren't requests for the TV
    private def publishing(&) : Nil
      was = @publishing
      @publishing = true
      yield
    ensure
      @publishing = was || false
    end

    private def on? : Bool
      @controls.power.on?
    end

    # Only a button being switched on is a press
    private def momentary(button : OnOff, command : Command) : Nil
      button.on_state_changed do |state|
        next if @publishing || !state

        if request(command)
          played(command.key)
        else
          show(button, false)
        end
      end
    end

    # One power switch moved, *other* is the second device's
    private def power_requested(on : Bool, other : OnOff) : Nil
      @power_wanted = on
      @power_deadline = Time.instant + POWER_SETTLE
      publishing do
        other.on = on
        stopped unless on
      end
      @queue.reject!(&.action.power?)
      request(Command.new(:power, on: on))
    end

    private def playback_requested(command : MediaPlayback::Command) : MediaPlayback::PlaybackStatus
      key = case command
            when .play?  then KEYS[Key::Play]
            when .pause? then KEYS[Key::Pause]
            when .stop?  then KEYS[Key::Stop]
            else              return MediaPlayback::PlaybackStatus::NotAllowed
            end
      return MediaPlayback::PlaybackStatus::InvalidStateForCommand unless on?

      # the cluster shows the new state itself
      request(Command.new(:key, key: key)) ? MediaPlayback::PlaybackStatus::Success : MediaPlayback::PlaybackStatus::NotAllowed
    end

    private def key_pressed(key : Key) : KeypadInput::Status
      if POWER_KEYS.includes?(key)
        on = case key
             when .power_on_function?  then true
             when .power_off_function? then false
             else                           !on?
             end
        publishing { @controls.power.on = on }
        power_requested(on, @controls.player_power)
        return KeypadInput::Status::Success
      end

      code = KEYS[key]? || return KeypadInput::Status::UnsupportedKey
      return KeypadInput::Status::InvalidKeyInCurrentState unless on? && request(Command.new(:key, key: code))

      played(code)
      KeypadInput::Status::Success
    end

    # Follows the play, pause and stop keys on the video player
    private def played(key : String) : Nil
      return unless on?

      case key
      when KEYS[Key::Play]  then playing(MediaPlayback::PlaybackState::Playing)
      when KEYS[Key::Pause] then playing(MediaPlayback::PlaybackState::Paused)
      when KEYS[Key::Stop]  then stopped
      end
    end

    # Queues a request for the worker. False when it's dropped. Called under
    # the protocol lock.
    private def request(command : Command) : Bool
      if @queue.size >= MAX_QUEUED
        Log.warn { "TV #{description} has too many requests waiting, #{command} wasn't sent" }
        return false
      end

      @queue << command
      select
      when @wake.send(nil)
      else
      end
      true
    end
  end
end
