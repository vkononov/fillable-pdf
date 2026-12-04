require_relative 'support/pdf_test_base'

class PdfFieldSnapshotTest < PdfTestBase
  UNREADABLE_FIELD_PDF = 'test/files/unreadable-field-value.pdf'.freeze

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

  def test_save_succeeds_when_an_untouched_field_value_cannot_be_read
    pdf = FillablePDF.new(UNREADABLE_FIELD_PDF)
    pdf.set_field(:first_name, 'Edited')
    pdf.save_as(@tmp)

    assert_closed_with_unreadable_fields(pdf)
    reopened = FillablePDF.new(@tmp)

    assert_equal 'Edited', reopened.field(:first_name)
    assert_raises(FillablePDF::FileOperationError) { reopened.field(:last_name) }
  ensure
    pdf&.close
    reopened&.close
  end

  def test_close_succeeds_when_a_field_value_cannot_be_read
    pdf = FillablePDF.new(UNREADABLE_FIELD_PDF)

    assert pdf.close
    assert_closed_with_unreadable_fields(pdf)
  ensure
    pdf&.close
  end

  private

  def assert_closed_with_unreadable_fields(pdf)
    assert_predicate pdf, :closed?
    assert_equal %i[first_name last_name], pdf.names.sort
    assert_equal 2, pdf.field_count
    assert_raises(FillablePDF::FileOperationError) { pdf.fields }
  end

  def assert_field_metadata(names)
    assert_equal names, @pdf.names
    assert_equal names.size, @pdf.field_count
    assert_predicate @pdf, :any_fields?
  end
end
