require 'monitor'
require 'securerandom'
require 'socket'
require 'timeout'
require 'weakref'
require_relative 'errors'

class FillablePDF
  class HelperTimeout < StandardError; end

  class JavaHelpers
    CLASSPATH = File.expand_path('../../ext/*', __dir__)
    MAIN_CLASS = 'FillablePdfBridge'

    # Each open PDF keeps a JVM alive. Four slots allow two concurrent tasks
    # to open a pair of PDFs each while bounding JVM overhead per Ruby worker.
    MAX_HELPERS = 4

    # Two seconds covers the helper's one-second graceful shutdown window
    # and leaves time for a waiting open to pick up the slot. Raise
    # HelperLimitError if the worker is still at capacity.
    SLOT_TIMEOUT = 2

    # Each free-slot check takes the shared spawn lock. A 50 ms sleep limits
    # each waiter to about 20 checks per second while keeping slot reuse prompt.
    SLOT_POLL_INTERVAL = 0.05

    # An abandoned PDF can occupy a slot until Ruby collects it. Limit forced
    # collections to once a second per process to reduce GC pauses while
    # leaving time for a second collection during the two-second wait.
    SLOT_COLLECTION_INTERVAL = 1

    SPAWN_LOCK = Mutex.new

    class << self
      def spawn(port, helper_token, client_token, &register)
        IO.pipe do |reader, writer|
          writer.puts(port, helper_token, client_token, Process.pid)
          writer.close
          spawn_with_limit(reader, &register)
        end
      end

      def close_socket(socket, shutdown: true)
        # Send EOF even if a forked child still holds the socket.
        socket.shutdown(Socket::SHUT_WR) if shutdown && socket && !socket.closed?
      rescue IOError, SystemCallError
        nil
      ensure
        socket&.close
      end

      private

      def spawn_with_limit(reader, &register)
        deadline = monotonic_time + SLOT_TIMEOUT
        loop do
          waiter = try_spawn(reader, &register)
          return waiter if waiter

          GC.start if reserve_collection(deadline)
          wait_for_slot(deadline)
        end
      end

      def start(reader)
        # Record the PID before Thread#kill can interrupt startup. The detach thread must
        # start outside this mask so Ruby can stop waiting for it during process exit.
        pid = nil
        Thread.handle_interrupt(Object => :never) do
          pid = Process.spawn(*command, in: reader, out: File::NULL, err: File::NULL)
        end
        waiter = Process.detach(pid)
        yield waiter
        registered = true
        waiter
      ensure
        reap_unregistered(pid) if pid && !registered
      end

      def reap_unregistered(pid)
        Thread.handle_interrupt(Object => :never) do
          next if Process.waitpid(pid, Process::WNOHANG)

          Process.kill('KILL', pid)
          Process.waitpid(pid)
        end
      rescue Errno::ESRCH, Errno::ECHILD
        nil
      end

      def try_spawn(reader)
        SPAWN_LOCK.synchronize do
          @helpers ||= []
          @helpers.select!(&:alive?)
          return if @helpers.size >= MAX_HELPERS

          start(reader) do |waiter|
            @helpers << waiter
            yield waiter
          end
        end
      end

      def reserve_collection(deadline)
        SPAWN_LOCK.synchronize do
          now = monotonic_time
          return false if now >= deadline
          return false if @next_slot_collection && now < @next_slot_collection

          @next_slot_collection = now + SLOT_COLLECTION_INTERVAL
          true
        end
      end

      def wait_for_slot(deadline)
        remaining = deadline - monotonic_time
        unless remaining.positive?
          raise HelperLimitError, "Java PDF helper limit reached (#{MAX_HELPERS} per Ruby process)"
        end

        sleep [remaining, SLOT_POLL_INTERVAL].min
      end

      def monotonic_time
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def command
        java_home = ENV.fetch('JAVA_HOME', nil)
        executable = File::ALT_SEPARATOR ? 'java.exe' : 'java'
        executable = File.expand_path("bin/#{executable}", java_home) unless java_home.nil? || java_home.empty?
        [executable, '-cp', CLASSPATH, MAIN_CLASS]
      end
    end
  end

  class JavaRuntime
    LOOPBACK = '127.0.0.1'.freeze
    CONNECT_TIMEOUT = 15
    MAX_PENDING_CONNECTIONS = 64
    SHUTDOWN_TIMEOUT = 1
    OWNER_POLL_INTERVAL = 0.05

    attr_reader :owner_pid

    def initialize
      @owner_pid = Process.pid
      @io = nil
      @waiter = nil
    end

    def connect
      helper_token = SecureRandom.hex(32)
      client_token = SecureRandom.hex(32)
      TCPServer.open(LOOPBACK, 0) do |server|
        # Slot reclamation can trigger GC before Timeout starts its timer thread.
        JavaHelpers.spawn(server.addr[1], helper_token, client_token) { |waiter| @waiter = waiter }
        Timeout.timeout(CONNECT_TIMEOUT, HelperTimeout, 'The Java PDF helper did not connect') do
          await_connection(server, helper_token)
          @io.write(client_token)
        end
      end
      @io
    rescue HelperTimeout => e
      raise FileOperationError, e.message
    end

    def close(force: false)
      terminate_helper if force
    ensure
      JavaHelpers.close_socket(@io)
      reap_helper
    end

    def exited?
      @waiter&.alive? == false
    end

    def watch_owner(owner, lock)
      Thread.new do
        sleep OWNER_POLL_INTERVAL until @io.closed? || exited? || !owner.weakref_alive?
        lock.synchronize { close unless @io.closed? && exited? }
      end
    end

    private

    def await_connection(server, token)
      pending = {}
      until @io
        ready, = IO.select([*pending.keys, server], nil, nil, 0.1)
        if ready
          receive_connections(ready, server, pending, token)
        elsif exited?
          raise FileOperationError, "The Java PDF helper exited before connecting (#{@waiter.value})"
        end
      end
    ensure
      pending.each_key(&:close)
    end

    def receive_connections(ready, server, pending, token)
      ready.each do |socket|
        if socket == server
          accept_connection(server, pending)
        else
          authenticate(socket, pending, token)
          break if @io
        end
      end
    end

    def accept_connection(server, pending)
      connection = server.accept_nonblock(exception: false)
      return if connection == :wait_readable

      pending[connection] = ''.b
      pending.shift.first.close if pending.size > MAX_PENDING_CONNECTIONS
    end

    def authenticate(connection, pending, token)
      candidate = pending.fetch(connection)
      bytes = connection.read_nonblock(token.bytesize - candidate.bytesize, exception: false)
      return if bytes == :wait_readable
      return discard_connection(connection, pending) if bytes.nil?

      candidate << bytes
      return if candidate.bytesize < token.bytesize
      return discard_connection(connection, pending) unless candidate == token

      connection.binmode
      @io = connection
      pending.delete(connection)
    rescue IOError, SystemCallError
      discard_connection(connection, pending)
    end

    def discard_connection(connection, pending)
      pending.delete(connection)
      connection.close
    end

    def terminate_helper
      Process.kill('KILL', @waiter.pid) if @waiter&.alive?
    rescue Errno::ESRCH
      nil
    end

    def reap_helper
      return if @waiter.nil? || @waiter.join(SHUTDOWN_TIMEOUT)

      terminate_helper
      @waiter.join(SHUTDOWN_TIMEOUT)
    end
  end

  class JavaBridge
    REQUEST_TIMEOUT = 60
    SNAPSHOT_BYTE_LIMIT = 1024 * 1024
    ERROR_CLASSES = {
      'missing' => FieldNotFoundError,
      'invalid' => InvalidArgumentError,
      'file' => FileOperationError
    }.freeze

    def self.verify_runtime!
      new.close
    rescue FileOperationError, IOError, SocketError, SystemCallError => e
      raise JavaRuntimeError, 'FillablePDF requires a working Java 8 or later runtime. ' \
                              "Set JAVA_HOME to its installation directory or put java on PATH.\n" \
                              "Java helper startup check failed: #{e.message}"
    end

    def initialize(path = nil)
      @lock = Monitor.new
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

    def request(command, *arguments, output: nil, reply_limit: nil, encoded_image: nil)
      raise FileOperationError, 'The Java PDF helper belongs to another process' if inherited?

      @lock.synchronize do
        raise FileOperationError, 'The Java PDF helper is closed' if closed?

        tokens = [command] + arguments.map { |argument| encode(argument) }
        tokens << encoded_image if encoded_image
        exchange(tokens.join("\t"), output, reply_limit: reply_limit)
      end
    end

    def snapshot
      request('snapshot', SNAPSHOT_BYTE_LIMIT.to_s, reply_limit: SNAPSHOT_BYTE_LIMIT)
    end

    def release_with(owner)
      # Check owner liveness independently of Ruby's finalizer scheduling.
      @runtime.watch_owner(WeakRef.new(owner), @lock)
    end

    def closed?
      inherited? || @io.nil? || @io.closed? || @runtime.exited?
    end

    def close
      return JavaHelpers.close_socket(@io, shutdown: false) if inherited?

      @lock.synchronize do
        begin
          yield self if block_given?
        ensure
          @runtime.close
        end
      end
    end

    private

    def inherited?
      @runtime.owner_pid != Process.pid
    end

    # Base64 keeps tabs and line breaks in field data separate from the protocol.
    def encode(value)
      [value.encode(Encoding::UTF_8)].pack('m0')
    end

    def exchange(line, output = nil, timeout: REQUEST_TIMEOUT, reply_limit: nil)
      status, values = Timeout.timeout(timeout, HelperTimeout, 'The Java PDF helper did not respond in time') do
        transmit(line, output, reply_limit)
      end
      complete = true
      return values if status == 'ok'

      raise_helper_error(status, values.first)
    rescue HelperTimeout => e
      raise FileOperationError, e.message
    rescue IOError, SystemCallError => e
      raise FileOperationError, "Unable to communicate with the Java PDF helper: #{e.message}"
    ensure
      @runtime.close(force: true) unless complete
    end

    def transmit(line, output, reply_limit)
      @io.write("#{line}\n")
      status, values = read_reply(reply_limit)
      copy_pdf(output, values.first) if status == 'ok' && output
      [status, values]
    end

    def read_reply(limit)
      reply = limit ? @io.gets("\n", limit) : @io.gets("\n")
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

  private_constant :HelperTimeout, :JavaBridge, :JavaHelpers, :JavaRuntime
end
