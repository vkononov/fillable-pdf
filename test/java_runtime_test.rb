require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class JavaRuntimeTest < Minitest::Test
  READ_AND_RELEASE = <<~RUBY
    def read_pdf
      pdf = FillablePDF.new('test/files/filled-out.pdf')
      puts pdf.field(:first_name)
      pdf.instance_variable_get(:@bridge).instance_variable_get(:@waiter).pid
    end

    def wait_for_reaping(pid)
      Timeout.timeout(5) do
        loop do
          GC.start
          Process.kill(0, pid)
          sleep 0.01
        end
      end
    rescue Errno::ESRCH
      puts 'Helper reaped'
    end

    wait_for_reaping(read_pdf)
  RUBY

  def test_requiring_gem_fails_when_java_is_missing
    Dir.mktmpdir do |empty_dir|
      _, error, status = require_gem('JAVA_HOME' => nil, 'PATH' => empty_dir)

      refute_predicate status, :success?
      assert_match(/FillablePDF::JavaRuntimeError/, error)
      assert_match(/Set JAVA_HOME to its installation directory or put java on PATH/, error)
    end
  end

  def test_failed_java_startup_omits_launcher_options
    options = '-Djavax.net.ssl.keyStorePassword=example-password -XX:FillablePdfInvalidOption'
    _, error, status = require_gem('JAVA_TOOL_OPTIONS' => options)

    refute_predicate status, :success?
    assert_match(/Java helper startup check failed/, error)
    refute_includes error, 'example-password'
  end

  def test_java_logging_does_not_interfere_with_saving_a_pdf
    edit_and_read = <<~RUBY
      Tempfile.create(['java-logging', '.pdf']) do |output|
        pdf = FillablePDF.new('test/files/filled-out.pdf')
        pdf.set_field(:first_name, 'Edited').save_as(output.path)
        reopened = FillablePDF.new(output.path)
        puts reopened.field(:first_name)
        reopened.close
      end
    RUBY

    output, error, status = require_gem({'JAVA_TOOL_OPTIONS' => '-verbose:class'}, edit_and_read)

    assert_predicate status, :success?, error
    assert_equal "Edited\n", output
  end

  def test_abandoned_document_reaps_its_java_helper
    output, error, status = require_gem({}, READ_AND_RELEASE)

    assert_predicate status, :success?, error
    assert_equal "Test\nHelper reaped\n", output
  end

  private

  def require_gem(environment, script = '')
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}.merge(environment)
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', script)
  end
end
