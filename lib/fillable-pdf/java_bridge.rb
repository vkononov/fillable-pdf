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
      output, status = Open3.capture2(*command, 'check', err: File::NULL)
      return if status.success? && output.each_line("\n").any? { |line| line.strip == READY }

      raise JavaRuntimeError, runtime_error("Java helper startup check failed (#{status}).")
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

    def request(command, *arguments, output: nil)
      @lock.synchronize do
        raise FileOperationError, 'The Java PDF helper is closed' if closed?

        exchange(([command] + arguments.map { |argument| encode(argument) }).join("\t"), output)
      end
    end

    def closed?
      @io.closed?
    end

    def close
      @lock.synchronize { @io.close if @io && !closed? }
    end

    private

    # Base64 keeps tabs and line breaks in field data separate from the pipe protocol.
    def encode(value)
      [value.encode(Encoding::UTF_8)].pack('m0')
    end

    def exchange(line, output = nil)
      @io.puts(line)
      status, values = read_reply
      copy_pdf(output, values.first) if status == 'ok' && output
      complete = true
      return values if status == 'ok'

      raise_helper_error(status, values.first)
    rescue IOError, SystemCallError => e
      raise FileOperationError, "Unable to communicate with the Java PDF helper: #{e.message}"
    ensure
      abort_exchange unless complete
    end

    def read_reply
      reply = @io.gets("\n")
      raise FileOperationError, 'The Java PDF helper ended unexpectedly' unless reply&.end_with?("\n")

      status, *tokens = reply.sub(/\r?\n\z/, '').split("\t", -1)
      values = tokens.map { |token| token.unpack1('m0').force_encoding(Encoding::UTF_8) unless token == '-' }
      [status, values]
    end

    def raise_helper_error(status, message)
      raise ERROR_CLASSES.fetch(status, FileOperationError), message || 'Unexpected response from Java PDF helper'
    end

    def copy_pdf(output, size)
      unless size&.match?(/\A[1-9][0-9]*\z/)
        raise FileOperationError, 'The Java PDF helper returned an invalid PDF size'
      end

      length = size.to_i
      return if IO.copy_stream(@io, output, length) == length

      raise FileOperationError, 'The Java PDF helper returned an incomplete PDF'
    end

    def abort_exchange
      Process.kill('KILL', @io.pid)
    rescue Errno::ESRCH
      nil
    ensure
      @io.close
    end
  end

  private_constant :JavaBridge
end
