require 'minitest/autorun'
require 'open3'
require 'rbconfig'

class JavaHelperForkCleanupTest < Minitest::Test
  REOPEN_AFTER_ABANDONMENT = <<~RUBY
    source = 'test/files/filled-out.pdf'
    GC.disable
    IO.pipe do |reader, writer|
      child, bridge = Thread.new do
        pdf = FillablePDF.new(source)
        child_pid = fork do
          writer.close
          reader.read
          abort 'Inherited PDF was open' unless pdf.closed?
        end
        [child_pid, pdf.instance_variable_get(:@bridge)]
      ensure
        # The fork block captures this local. Clear the parent's copy before forcing GC.
        pdf = nil
      end.value
      reader.close
      begin
        reopened = FillablePDF.new(source)
        abort 'Abandoned document left its socket open' unless bridge.instance_variable_get(:@io).closed?
        puts reopened.field(:first_name)
      ensure
        writer.close
        abort 'Child failed' unless Process.wait2(child).last.success?
        reopened&.close
      end
    end
  RUBY

  def test_abandoned_document_releases_its_slot_while_a_forked_child_holds_it
    skip 'Process forking is unavailable' unless Process.respond_to?(:fork)

    lib = File.expand_path('../lib', __dir__)
    env = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil, 'FILLABLE_PDF_MAX_HELPERS' => '1'}
    output, error, status = Open3.capture3(
      env, RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', REOPEN_AFTER_ABANDONMENT
    )

    assert_predicate status, :success?, error
    assert_equal "Test\n", output
  end
end
