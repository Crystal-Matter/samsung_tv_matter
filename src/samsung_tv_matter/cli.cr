class SamsungTvMatter::CLI
  Log = ::Log.for("samsung_tv_matter.cli")

  DEFAULT_TOKEN_FILE   = "data/tv.token"
  DEFAULT_TV_NAME      = "MatterBridge"
  DEFAULT_STORAGE_FILE = SamsungTvMatter::Matter::STORAGE_FILE_DEFAULT

  private struct Config
    property ip : String
    property token_file : String
    property tv_name : String
    property mac : String?
    property storage_file : String
    property poll_interval_seconds : Int32
    property log_level : String

    def initialize
      @ip = ENV["TV_IP"]? || ""
      @token_file = ENV["TV_TOKEN_FILE"]? || DEFAULT_TOKEN_FILE
      @tv_name = ENV["TV_NAME"]? || DEFAULT_TV_NAME
      @mac = ENV["TV_MAC"]?
      @storage_file = ENV["MATTER_STORAGE_FILE"]? || DEFAULT_STORAGE_FILE
      @poll_interval_seconds = ENV["POLL_INTERVAL"]?.try(&.to_i?) || 5
      @log_level = ENV["LOG_LEVEL"]? || "info"
    end
  end

  def self.run : Nil
    config = Config.new

    OptionParser.parse do |opts|
      opts.banner = "Usage: samsung_tv_matter [options]"
      opts.on("--ip=IP", "TV IP address (required, or set TV_IP)") { |value| config.ip = value }
      opts.on("--token-file=PATH", "TV pairing token path (default #{config.token_file})") { |value| config.token_file = value }
      opts.on("--tv-name=NAME", "Client name shown on the TV's Allow prompt (default #{config.tv_name})") { |value| config.tv_name = value }
      opts.on("--mac=MAC", "TV MAC address for Wake-on-LAN (learned from the TV if omitted)") { |value| config.mac = value }
      opts.on("--storage=PATH", "Matter persistence storage path (default #{config.storage_file})") { |value| config.storage_file = value }
      opts.on("--poll-interval=SECONDS", "TV status poll interval in seconds (default #{config.poll_interval_seconds})") do |value|
        parsed = value.to_i?
        raise OptionParser::InvalidOption.new("--poll-interval must be a positive integer") unless parsed && parsed > 0
        config.poll_interval_seconds = parsed
      end
      opts.on("--log-level=LEVEL", "Log level: debug|info|warn|error (default #{config.log_level})") { |value| config.log_level = value.downcase }
      opts.on("-h", "--help", "Show help") do
        puts opts
        exit 0
      end
    end

    if config.ip.empty?
      STDERR.puts "--ip is required (or set TV_IP)"
      exit 2
    end

    configure_logging(config.log_level)
    Log.info do
      "starting service ip=#{config.ip} tv_name=#{config.tv_name} " \
      "poll_interval=#{config.poll_interval_seconds}s storage=#{config.storage_file} " \
      "token_file=#{config.token_file}"
    end
    Log.info { "first TV connection shows an Allow/Deny prompt on screen — accept it to pair" }

    controller = SamsungTvMatter::Controller.new(
      config.ip,
      token_file: config.token_file,
      name: config.tv_name,
      mac: config.mac,
    )

    device = SamsungTvMatter::Matter.new(
      controller,
      storage_file: config.storage_file,
      poll_interval: config.poll_interval_seconds.seconds,
      port: 0
    )

    Process.on_terminate do
      device.shutdown!
    end

    device.start
    device.await_shutdown
  end

  private def self.configure_logging(log_level : String) : Nil
    severity = case log_level
               when "debug" then ::Log::Severity::Debug
               when "warn"  then ::Log::Severity::Warn
               when "error" then ::Log::Severity::Error
               else
                 ::Log::Severity::Info
               end

    backend = ::Log::IOBackend.new
    ::Log.setup(severity, backend)
  end
end
