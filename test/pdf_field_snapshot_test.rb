require_relative 'support/pdf_test_base'

class PdfFieldSnapshotTest < PdfTestBase
  def test_close_discards_an_oversized_field_value
    names = @pdf.names
    @pdf.set_field(:first_name, 'a' * 1_100_000, generate_appearance: false)

    @pdf.close

    assert_field_metadata(names)
    assert_raises(FillablePDF::FileOperationError) { @pdf.field(:first_name) }
    assert FileUtils.compare_file(@original_pdf, @temp_pdf.path)
  end

  def test_save_preserves_values_that_together_exceed_the_snapshot_budget
    value = 'é' * 200_000
    names = @pdf.names
    @pdf.set_fields({first_name: value, last_name: value}, generate_appearance: false)
    @pdf.save_as(@tmp)

    assert_field_metadata(names)
    assert_raises(FillablePDF::FileOperationError) { @pdf.fields }

    reopened = FillablePDF.new(@tmp)

    assert_equal [value, value], reopened.fields.values_at(:first_name, :last_name)
  ensure
    reopened&.close
  end

  private

  def assert_field_metadata(names)
    assert_equal names, @pdf.names
    assert_equal names.size, @pdf.field_count
    assert_predicate @pdf, :any_fields?
  end
end
