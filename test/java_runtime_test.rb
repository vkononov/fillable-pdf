require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class JavaRuntimeTest < Minitest::Test
  READ_AND_RELEASE = <<~RUBY
    source = 'test/files/filled-out.pdf'
    bridge = Thread.new do
      pdf = FillablePDF.new(source)
      puts pdf.field(:first_name)
      opened_bridge = pdf.instance_variable_get(:@bridge)
      pdf = nil
      opened_bridge
    end.value
    waiter = bridge.instance_variable_get(:@runtime).instance_variable_get(:@waiter)

    Timeout.timeout(10, RuntimeError, 'Java helper did not exit after the document was abandoned') do
      while waiter.alive?
        GC.start
        waiter.join(0.05)
      end
    end
    raise 'Java helper did not exit successfully' unless waiter.value.success?
    raise 'Abandoned document left its socket open' unless bridge.instance_variable_get(:@io).closed?

    reopened = FillablePDF.new(source)
    raise 'The reclaimed slot could not serve a new document' unless reopened.field(:first_name) == 'Test'
    reopened.close
  RUBY

  CLOSE_AFTER_FORK = <<~RUBY
    pdf = FillablePDF.new('test/files/filled-out.pdf')
    IO.pipe do |reader, writer|
      child = fork do
        writer.close
        reader.read
      end
      reader.close
      begin
        Timeout.timeout(5) { pdf.close }
      ensure
        writer.close
        Process.wait(child)
      end
    end
  RUBY

  SAVE_UNDER_HOME = <<~RUBY
    pdf = FillablePDF.new('test/files/filled-out.pdf')
    pdf.set_field(:first_name, 'Saved').save_as('~/link/../output.pdf')
    reopened = FillablePDF.new(File.join(Dir.home, 'actual', 'output.pdf'))
    puts reopened.field(:first_name)
    reopened.close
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
    output, error, status = require_gem({'FILLABLE_PDF_MAX_HELPERS' => '1'}, READ_AND_RELEASE)

    assert_predicate status, :success?, error
    assert_equal "Test\n", output
  end

  def test_close_finishes_while_a_forked_child_is_still_running
    skip 'Process forking is unavailable' unless Process.respond_to?(:fork)

    _, error, status = require_gem({}, CLOSE_AFTER_FORK)

    assert_predicate status, :success?, error
  end

  def test_save_as_expands_home_before_resolving_symlinks
    Dir.mktmpdir do |directory|
      Dir.mkdir(File.join(directory, 'actual'))
      Dir.mkdir(File.join(directory, 'actual', 'nested'))
      File.symlink(File.join('actual', 'nested'), File.join(directory, 'link'))

      output, error, status = require_gem({'HOME' => directory}, SAVE_UNDER_HOME)

      assert_predicate status, :success?, error
      assert_equal "Saved\n", output
    end
  end

  private

  def require_gem(environment, script = '')
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}.merge(environment)
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', script)
  end
end
