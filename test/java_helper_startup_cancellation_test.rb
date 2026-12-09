require 'minitest/autorun'
require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class JavaHelperStartupCancellationTest < Minitest::Test
  CANCEL_DURING_STARTUP = <<~RUBY
    require 'fillable-pdf'

    java_home = ENV['JAVA_HOME']
    source = 'test/files/filled-out.pdf'
    existing = Array.new(3) { FillablePDF.new(source) }
    spawned = Queue.new
    resume = Queue.new
    Process.singleton_class.prepend(Module.new do
      define_method(:detach) do |pid|
        if Thread.current[:pause_helper_startup]
          spawned << pid
          resume.pop
        end
        super(pid)
      end
    end)

    begin
      ENV['JAVA_HOME'] = ENV.fetch('PAUSED_JAVA_HOME')
      opener = Thread.new do
        Thread.current[:pause_helper_startup] = true
        FillablePDF.new(source)
      end
      pid = Timeout.timeout(5) { spawned.pop }
      opener.kill
      resume << true
      Timeout.timeout(5) { opener.join }
      begin
        Process.kill(0, pid)
      rescue Errno::ESRCH
        pid = nil
      end
      abort 'Cancelled launcher was still running' if pid

      ENV['JAVA_HOME'] = java_home
      replacement = FillablePDF.new(source)
      puts replacement.field(:first_name)
    ensure
      opener&.kill
      resume << true
      opener&.join
      replacement&.close
      existing.each(&:close)
      if pid
        Process.kill('KILL', pid)
        Process.wait(pid)
      end
    end
  RUBY

  def test_cancelling_startup_reaps_the_launcher_and_releases_capacity
    with_paused_launcher do |java_home|
      environment = {'PAUSED_JAVA_HOME' => java_home}
      output, error, status = run_ruby(environment, CANCEL_DURING_STARTUP)

      assert_predicate status, :success?, error
      assert_equal "Test\n", output
    end
  end

  private

  def with_paused_launcher
    skip 'Requires a shell launcher' if File::ALT_SEPARATOR

    Dir.mktmpdir do |java_home|
      launcher = File.join(java_home, 'bin', 'java')
      FileUtils.mkdir_p(File.dirname(launcher))
      File.write(launcher, "#!/bin/sh\nexec sleep 30\n")
      File.chmod(0o700, launcher)
      yield java_home
    end
  end

  def run_ruby(environment, script)
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}.merge(environment)
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-e', script)
  end
end
