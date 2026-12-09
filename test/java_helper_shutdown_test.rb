require 'minitest/autorun'
require 'open3'
require 'rbconfig'

class JavaHelperShutdownTest < Minitest::Test
  EXIT_BEFORE_OWNER_REAP = <<~RUBY
    require 'fillable-pdf'

    IO.pipe do |reader, writer|
      owner = fork do
        reader.close
        pdf = FillablePDF.new('test/files/filled-out.pdf')
        socket = pdf.instance_variable_get(:@bridge).instance_variable_get(:@io)
        fork do
          abort 'Helper outlived the owning process' unless IO.select([socket], nil, nil, 5) && socket.eof?

          writer.puts 'Helper exited'
        end
        exit! 0
      end
      writer.close

      # Wait for socket EOF before reaping the owner.
      result = reader.gets
      abort 'Owner failed' unless Process.wait2(owner).last.success?
      abort 'Child did not observe helper shutdown' unless result

      print result
    end
  RUBY

  SAVE_AT_EXIT = <<~RUBY
    require 'tmpdir'

    pdf = nil
    at_exit do
      Dir.mktmpdir do |directory|
        output = File.join(directory, 'saved.pdf')
        pdf.save_as(output)
        reopened = FillablePDF.new(output)
        puts reopened.field(:first_name)
        reopened.close
      end
    end
    require 'fillable-pdf'
    pdf = FillablePDF.new('test/files/filled-out.pdf')
    pdf.set_field(:first_name, 'Saved at exit')
  RUBY

  CANCEL_CLOSE = <<~RUBY
    require 'fillable-pdf'

    source = 'test/files/filled-out.pdf'
    existing = Array.new(3) { FillablePDF.new(source) }
    pdf = FillablePDF.new(source)
    bridge = pdf.instance_variable_get(:@bridge)
    waiter = bridge.instance_variable_get(:@runtime).instance_variable_get(:@waiter)
    socket = bridge.instance_variable_get(:@io)
    shutdown_started = Queue.new
    socket.define_singleton_method(:shutdown) do |how|
      Process.kill('STOP', waiter.pid)
      super(how).tap { shutdown_started << true }
    end

    begin
      closer = Thread.new { pdf.close }
      Timeout.timeout(5) do
        shutdown_started.pop
        Thread.pass until closer.stop?
      end
      closer.kill.join
      abort 'Document stayed open' unless pdf.closed?
      reopened = FillablePDF.new(source)
      puts reopened.field(:first_name)
    ensure
      closer&.kill&.join
      reopened&.close
      Process.kill('KILL', waiter.pid) if waiter.alive?
      waiter.join
      existing.each(&:close)
    end
  RUBY

  def test_shutdown_handler_registered_before_requiring_the_gem_can_save
    output, error, status = run_ruby(SAVE_AT_EXIT)

    assert_predicate status, :success?, error
    assert_equal "Saved at exit\n", output, error
  end

  def test_helper_exits_before_a_supervisor_reaps_the_owner
    skip 'Process forking is unavailable' unless Process.respond_to?(:fork)

    output, error, status = run_ruby(EXIT_BEFORE_OWNER_REAP)

    assert_predicate status, :success?, error
    assert_equal "Helper exited\n", output, error
  end

  def test_cancelling_close_releases_the_helper_slot
    skip 'Process suspension is unavailable' unless Signal.list.key?('STOP')

    output, error, status = run_ruby(CANCEL_CLOSE)

    assert_predicate status, :success?, error
    assert_equal "Test\n", output, error
  end

  private

  def run_ruby(script)
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-e', script)
  end
end
