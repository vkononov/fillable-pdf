require_relative 'support/pdf_test_base'

class PdfInterruptedSaveTest < PdfTestBase
  def test_incomplete_transfer_keeps_destination_and_releases_helper
    bridge = @pdf.instance_variable_get(:@bridge)
    bridge.singleton_class.prepend(Module.new do
      def copy_pdf(output, size)
        super(output, (Integer(size) + 1).to_s)
      end
    end)

    Dir.mktmpdir { |directory| assert_short_transfer_is_atomic(directory) }
    assert_all_helper_slots_available
  end

  private

  def assert_short_transfer_is_atomic(directory)
    destination = File.join(directory, 'existing.pdf')
    File.binwrite(destination, 'existing contents')

    error = assert_raises(FillablePDF::FileOperationError) { @pdf.save_as(destination) }

    assert_match 'incomplete PDF', error.message
    assert_equal 'existing contents', File.binread(destination)
    assert_equal ['existing.pdf'], Dir.entries(directory) - %w[. ..]
    assert_predicate @pdf, :closed?
  end

  def assert_all_helper_slots_available
    documents = []
    4.times { documents << FillablePDF.new(@original_pdf) }

    assert_equal(['Test'] * 4, documents.map { |pdf| pdf.field(:first_name) })
  ensure
    documents.each(&:close)
  end
end
