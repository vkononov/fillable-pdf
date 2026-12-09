require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class JavaHelperFailureTest < Minitest::Test
  STARTUP_WITH_EXITED_HELPER = <<~RUBY
    module WaitForLauncherExit
      def detach(pid)
        super.tap(&:join)
      end
    end

    Process.singleton_class.prepend(WaitForLauncherExit)
    require 'fillable-pdf'
    FillablePDF.new('test/files/filled-out.pdf')
  RUBY

  SAVE_WITH_PAUSED_METADATA_REQUEST = <<~RUBY
    require 'fillable-pdf'

    source = 'test/files/filled-out.pdf'
    Dir.mktmpdir do |directory|
      output = File.join(directory, 'output.pdf')
      File.binwrite(output, 'Previous contents')
      pdf = FillablePDF.new(source)
      runtime = pdf.instance_variable_get(:@bridge).instance_variable_get(:@runtime)
      waiter = runtime.instance_variable_get(:@waiter)
      bridge = FillablePDF.const_get(:JavaBridge)
      bridge.send(:remove_const, :REQUEST_TIMEOUT)
      bridge.const_set(:REQUEST_TIMEOUT, 0.2)
      begin
        Process.kill('STOP', waiter.pid)
        Timeout.timeout(5) { pdf.save_as(output) }
        raise 'Saving unexpectedly succeeded'
      rescue FillablePDF::FileOperationError => error
        raise unless error.message.include?('did not respond in time')
        raise 'Document stayed open' unless pdf.closed?
        raise 'Java helper was not reaped' if waiter.alive?
        puts File.binread(output)
      ensure
        Process.kill('KILL', waiter.pid) if waiter.alive?
      end
    end
  RUBY

  def test_opening_a_pdf_fails_when_loopback_is_unavailable
    script = <<~RUBY
      require 'socket'
      TCPServer.define_singleton_method(:open) { |*| raise Errno::EACCES, 'loopback bind denied' }
      require 'fillable-pdf'
      FillablePDF.new('test/files/filled-out.pdf')
    RUBY
    _, error, status = run_ruby({}, script)

    refute_predicate status, :success?
    assert_match(/FillablePDF::JavaRuntimeError/, error)
    assert_match(/loopback bind denied/, error)
  end

  def test_opening_a_pdf_times_out_when_java_never_connects
    with_java_launcher('exec sleep 5') do |java_home|
      assert_startup_times_out(java_home)
    end
  end

  def test_opening_a_pdf_reports_when_java_exits_before_connecting
    with_java_launcher('exit 2') do |java_home|
      _, error, status = run_ruby({'JAVA_HOME' => java_home}, STARTUP_WITH_EXITED_HELPER)

      refute_predicate status, :success?
      assert_match(/FillablePDF::JavaRuntimeError/, error)
      assert_match(/exited before connecting.*exit 2/, error)
    end
  end

  def test_saving_times_out_when_java_cannot_read_metadata
    skip 'Process suspension is unavailable' unless Signal.list.key?('STOP')

    output, error, status = run_ruby({}, SAVE_WITH_PAUSED_METADATA_REQUEST)

    assert_predicate status, :success?, error
    assert_equal "Previous contents\n", output
  end

  private

  def with_java_launcher(command)
    skip 'Requires a shell launcher' if File::ALT_SEPARATOR

    Dir.mktmpdir do |java_home|
      launcher = File.join(java_home, 'bin', 'java')
      FileUtils.mkdir_p(File.dirname(launcher))
      File.write(launcher, "#!/bin/sh\n#{command}\n")
      File.chmod(0o700, launcher)
      yield java_home
    end
  end

  def assert_startup_times_out(java_home)
    script = <<~RUBY
      require 'fillable-pdf/java_bridge'
      runtime = FillablePDF.const_get(:JavaRuntime)
      runtime.send(:remove_const, :CONNECT_TIMEOUT)
      runtime.const_set(:CONNECT_TIMEOUT, 0.2)
      require 'fillable-pdf'
      FillablePDF.new('test/files/filled-out.pdf')
    RUBY
    _, error, status = run_ruby({'JAVA_HOME' => java_home}, script)

    refute_predicate status, :success?
    assert_match(/FillablePDF::JavaRuntimeError/, error)
    assert_match(/The Java PDF helper did not connect/, error)
  end

  def run_ruby(environment, script)
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}.merge(environment)
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-e', script)
  end
end
