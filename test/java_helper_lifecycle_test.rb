require 'minitest/autorun'
require 'open3'
require 'rbconfig'

class JavaHelperLifecycleTest < Minitest::Test
  CLOSE_IN_CHILD = <<~RUBY
    source = 'test/files/filled-out.pdf'
    pdf = FillablePDF.new(source)
    child = fork do
      begin
        pdf.field(:first_name)
        abort 'Inherited PDF accepted a request'
      rescue FillablePDF::FileOperationError
        abort 'Inherited PDF did not close' unless pdf.close
      end
      worker_pdf = FillablePDF.new(source)
      abort 'Worker could not read its own PDF' unless worker_pdf.field(:first_name) == 'Test'
      worker_pdf.close
    end
    abort 'Child failed' unless Process.wait2(child).last.success?
    puts pdf.field(:first_name)
    pdf.close
  RUBY

  CONCURRENT_OPENS = <<~RUBY
    source = 'test/files/filled-out.pdf'
    start = Queue.new
    attempts = Array.new(2) do
      Thread.new do
        begin
          start.pop
          Timeout.timeout(5) { FillablePDF.new(source) }
        rescue FillablePDF::HelperLimitError => error
          puts error.message
          nil
        end
      end
    end
    2.times { start << true }
    documents = attempts.map(&:value).compact
    abort 'Expected one open document' unless documents.size == 1
    documents.first.close
    reopened = FillablePDF.new(source)
    puts reopened.field(:first_name)
    reopened.close
  RUBY

  WAIT_FOR_SLOT = <<~RUBY
    source = 'test/files/filled-out.pdf'
    pdf = FillablePDF.new(source)
    opener = Thread.new { FillablePDF.new(source) }
    Timeout.timeout(5) { Thread.pass until opener.stop? }
    pdf.close
    opened = opener.value
    puts opened.field(:first_name)
    opened.close
  RUBY

  OPEN_FIVE_DOCUMENTS = <<~RUBY
    documents = []
    begin
      5.times { documents << FillablePDF.new('test/files/filled-out.pdf') }
    rescue FillablePDF::HelperLimitError => error
      puts error.message
    end
    puts documents.map { |pdf| pdf.field(:first_name) }.join(' ')
    documents.each(&:close)
  RUBY

  def test_default_configuration_limits_open_documents_to_four
    output, error, status = require_gem(OPEN_FIVE_DOCUMENTS, limit: nil)

    assert_predicate status, :success?, error
    assert_equal "Java PDF helper limit reached (4 per Ruby process)\nTest Test Test Test\n", output
  end

  def test_sequential_reads_reclaim_abandoned_documents_at_the_helper_limit
    output, error, status = require_gem(<<~RUBY, limit: nil)
      GC.disable
      5.times { puts FillablePDF.new('test/files/filled-out.pdf').field(:first_name) }
    RUBY

    assert_predicate status, :success?, error
    assert_equal "Test\n" * 5, output
  end

  def test_unlimited_configuration_allows_more_than_the_default_limit
    output, error, status = require_gem(OPEN_FIVE_DOCUMENTS, limit: 'unlimited')

    assert_predicate status, :success?, error
    assert_equal "Test Test Test Test Test\n", output
  end

  def test_open_waits_for_a_busy_helper_slot
    output, error, status = require_gem(WAIT_FOR_SLOT)

    assert_predicate status, :success?, error
    assert_equal "Test\n", output
  end

  def test_concurrent_opens_obey_the_helper_limit_and_close_releases_capacity
    output, error, status = require_gem(CONCURRENT_OPENS)

    assert_predicate status, :success?, error
    assert_equal "Java PDF helper limit reached (1 per Ruby process)\nTest\n", output
  end

  def test_closing_an_inherited_pdf_leaves_the_parent_helper_running
    skip 'Process forking is unavailable' unless Process.respond_to?(:fork)

    output, error, status = require_gem(CLOSE_IN_CHILD)

    assert_predicate status, :success?, error
    assert_equal "Test\n", output
  end

  private

  def require_gem(script, limit: '1')
    lib = File.expand_path('../lib', __dir__)
    environment = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil, 'FILLABLE_PDF_MAX_HELPERS' => limit}
    Open3.capture3(environment, RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', script)
  end
end
