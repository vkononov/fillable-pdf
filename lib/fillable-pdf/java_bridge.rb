require 'open3'
require_relative 'errors'

class FillablePDF
  class JavaBridge
    CLASSPATH = File.expand_path('../../ext/*', __dir__)
    MAIN_CLASS = 'FillablePdfBridge'
    READY = 'fillable-pdf ready'
    ERROR_CLASSES = {
      'missing' => FieldNotFoundError,
      'invalid' => InvalidArgumentError,
      'file' => FileOperationError
    }.freeze

    def self.command
      java_home = ENV.fetch('JAVA_HOME', nil)
      executable = File::ALT_SEPARATOR ? 'java.exe' : 'java'
      executable = File.expand_path("bin/#{executable}", java_home) unless java_home.nil? || java_home.empty?
      [executable, '-cp', CLASSPATH, MAIN_CLASS]
    end

    def self.verify_runtime!
      output, status = Open3.capture2e(*command, 'check')
      return if status.success? && output.each_line("\n").any? { |line| line.strip == READY }

      raise JavaRuntimeError, runtime_error(output.strip)
    rescue SystemCallError => e
      raise JavaRuntimeError, runtime_error(e.message)
    end

    def self.runtime_error(detail)
      'FillablePDF requires a working Java 8 or later runtime. ' \
        "Set JAVA_HOME to its installation directory or put java on PATH.\n#{detail}"
    end

    def initialize(path)
      @lock = Mutex.new
      @io = IO.popen([*self.class.command, {err: File::NULL}], 'r+b')
      @io.sync = true
      exchange(encode(path))
    rescue StandardError
      close
      raise
    end

    def request(command, *arguments)
      @lock.synchronize do
        exchange(([command] + arguments.map { |argument| encode(argument) }).join("\t"))
      end
    end

    def close
      @lock.synchronize { @io.close if @io && !@io.closed? }
    end

    private

    # Base64 keeps tabs and line breaks in field data separate from the pipe protocol.
    def encode(value)
      [value.encode(Encoding::UTF_8)].pack('m0')
    end

    def exchange(line)
      @io.puts(line)
      reply = @io.gets("\n")
      raise FileOperationError, 'The Java PDF helper ended unexpectedly' unless reply

      status, *tokens = reply.sub(/\r?\n\z/, '').split("\t", -1)
      values = tokens.map { |token| token.unpack1('m0').force_encoding(Encoding::UTF_8) unless token == '-' }
      return values if status == 'ok'

      raise ERROR_CLASSES.fetch(status, FileOperationError), values.first || 'Unexpected response from Java PDF helper'
    rescue IOError, SystemCallError => e
      raise FileOperationError, "Unable to communicate with the Java PDF helper: #{e.message}"
    end
  end

  private_constant :JavaBridge
end
