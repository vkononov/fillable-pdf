require 'io/wait'
require 'securerandom'
require 'socket'
require 'timeout'
require_relative 'errors'

class FillablePDF
  class JavaRuntime
    CLASSPATH = File.expand_path('../../ext/*', __dir__)
    MAIN_CLASS = 'FillablePdfBridge'
    LOOPBACK = '127.0.0.1'.freeze
    CONNECT_TIMEOUT = 15
    AUTHENTICATION_TIMEOUT = 1
    SHUTDOWN_TIMEOUT = 1
    class AuthenticationTimeout < StandardError; end

    class << self
      def command
        java_home = ENV.fetch('JAVA_HOME', nil)
        executable = File::ALT_SEPARATOR ? 'java.exe' : 'java'
        executable = File.expand_path("bin/#{executable}", java_home) unless java_home.nil? || java_home.empty?
        [executable, '-cp', CLASSPATH, MAIN_CLASS]
      end

      def verify_runtime!
        JavaBridge.new.close
      rescue FileOperationError, IOError, SocketError, SystemCallError => e
        raise JavaRuntimeError, runtime_error(e.message)
      end

      def spawn(reader)
        pid = Process.spawn(*command, in: reader, out: File::NULL, err: File::NULL)
        Process.detach(pid)
      end

      private

      def runtime_error(detail)
        'FillablePDF requires a working Java 8 or later runtime. ' \
          "Set JAVA_HOME to its installation directory or put java on PATH.\n" \
          "Java helper startup check failed: #{detail}"
      end
    end

    def connect
      token = SecureRandom.hex(32)
      TCPServer.open(LOOPBACK, 0) do |server|
        Timeout.timeout(CONNECT_TIMEOUT, FileOperationError, 'The Java PDF helper did not connect') do
          launch_helper(server.addr[1], token)
          await_connection(server, token)
        end
      end
      @io
    end

    def close(force: false)
      terminate_helper if force
    ensure
      close_socket
      reap_helper
    end

    private

    def await_connection(server, token)
      until @io
        if server.wait_readable(0.1)
          authenticate(server.accept, token)
        elsif !@waiter.alive?
          raise FileOperationError, "The Java PDF helper exited before connecting (#{@waiter.value})"
        end
      end
    end

    def launch_helper(port, token)
      IO.pipe do |reader, writer|
        Thread.handle_interrupt(Exception => :never) { @waiter = self.class.spawn(reader) }
        reader.close
        writer.puts(port, token)
      end
    end

    def authenticate(connection, token)
      connection.binmode
      candidate = Timeout.timeout(AUTHENTICATION_TIMEOUT, AuthenticationTimeout) { connection.read(token.bytesize) }
      @io = connection if candidate == token
    rescue AuthenticationTimeout, IOError, SystemCallError
      nil
    ensure
      connection.close unless @io.equal?(connection)
    end

    def terminate_helper
      Process.kill('KILL', @waiter.pid) if @waiter&.alive?
    rescue Errno::ESRCH
      nil
    end

    def close_socket
      # Send EOF even if a forked child still holds the socket.
      @io.close_write if @io && !@io.closed?
    rescue IOError, SystemCallError
      nil
    ensure
      @io.close if @io && !@io.closed?
    end

    def reap_helper
      return if @waiter.nil? || @waiter.join(SHUTDOWN_TIMEOUT)

      terminate_helper
      @waiter.join(SHUTDOWN_TIMEOUT)
    end
  end

  class JavaBridge
    REQUEST_TIMEOUT = 60
    ERROR_CLASSES = {
      'missing' => FieldNotFoundError,
      'invalid' => InvalidArgumentError,
      'file' => FileOperationError
    }.freeze

    def initialize(path = nil)
      @lock = Mutex.new
      @runtime = JavaRuntime.new
      @io = @runtime.connect
      if path
        exchange(encode(path))
      else
        exchange('check', timeout: JavaRuntime::CONNECT_TIMEOUT)
      end
      opened = true
    ensure
      @runtime&.close(force: true) unless opened
    end

    def request(command, *arguments, output: nil)
      @lock.synchronize do
        raise FileOperationError, 'The Java PDF helper is closed' if closed?

        exchange(([command] + arguments.map { |argument| encode(argument) }).join("\t"), output)
      end
    end

    def closed?
      @io.nil? || @io.closed?
    end

    def close
      @lock.synchronize { @runtime.close }
    end

    private

    # Base64 keeps tabs and line breaks in field data separate from the protocol.
    def encode(value)
      [value.encode(Encoding::UTF_8)].pack('m0')
    end

    def exchange(line, output = nil, timeout: REQUEST_TIMEOUT)
      status, values = Timeout.timeout(timeout, FileOperationError, 'The Java PDF helper did not respond in time') do
        transmit(line, output)
      end
      complete = true
      return values if status == 'ok'

      raise_helper_error(status, values.first)
    rescue IOError, SystemCallError => e
      raise FileOperationError, "Unable to communicate with the Java PDF helper: #{e.message}"
    ensure
      @runtime.close(force: true) unless complete
    end

    def transmit(line, output)
      @io.write("#{line}\n")
      status, values = read_reply
      copy_pdf(output, values.first) if status == 'ok' && output
      [status, values]
    end

    def read_reply
      reply = @io.gets("\n")
      raise FileOperationError, 'The Java PDF helper ended unexpectedly' unless reply&.end_with?("\n")

      status, *tokens = reply.sub(/\r?\n\z/, '').split("\t", -1)
      [status, tokens.map { |token| token.unpack1('m0').force_encoding(Encoding::UTF_8) unless token == '-' }]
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
  end

  private_constant :JavaBridge, :JavaRuntime
end
