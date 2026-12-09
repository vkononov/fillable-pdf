require_relative 'support/pdf_test_base'

class PdfClosedFieldsTest < PdfTestBase
  UNREADABLE_FIELD_PDF = 'test/files/unreadable-field-value.pdf'.freeze

  def test_save_preserves_values_that_together_exceed_the_snapshot_budget
    value = 'é' * 200_000
    names = @pdf.names
    @pdf.set_fields({first_name: value, last_name: value}, generate_appearance: false)
    @pdf.save_as(@tmp)

    assert_one_large_value_retained(names, value)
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

    assert_closed_with_metadata(pdf, first_name: 'Edited')
    reopened = FillablePDF.new(@tmp)

    assert_equal 'Edited', reopened.field(:first_name)
    assert_raises(FillablePDF::FileOperationError) { reopened.field(:last_name) }
  ensure
    pdf&.close
    reopened&.close
  end

  def test_save_preserves_a_stream_backed_field
    Tempfile.create(['stream-field', '.pdf']) do |source|
      # Keep the byte offsets in the PDF's cross-reference table valid.
      contents = File.binread(UNREADABLE_FIELD_PDF)
                     .sub('/Filter /UnknownFilter', ' ' * '/Filter /UnknownFilter'.bytesize)
                     .sub("\x00nreadable value", 'Readable stream!')
      File.binwrite(source.path, contents)

      assert_stream_field_survives_save(source.path)
    end
  end

  def test_close_succeeds_when_a_field_value_cannot_be_read
    pdf = FillablePDF.new(UNREADABLE_FIELD_PDF)

    assert pdf.close
    assert_closed_with_metadata(pdf, first_name: 'Original')
  ensure
    pdf&.close
  end

  private

  def assert_one_large_value_retained(names, value)
    first, second = names & %i[first_name last_name]

    assert_equal names, @pdf.names
    assert_equal value, @pdf.field(first)
    assert_raises(FillablePDF::FileOperationError) { @pdf.field(second) }
  end

  def assert_stream_field_survives_save(path)
    pdf = FillablePDF.new(path)

    assert_equal 'Readable stream!', pdf.fields.fetch(:last_name)

    pdf.set_field(:first_name, 'Edited').save_as(@tmp)

    assert_closed_with_metadata(pdf, first_name: 'Edited')
    reopened = FillablePDF.new(@tmp)

    assert_equal({first_name: 'Edited', last_name: 'Readable stream!'}, reopened.fields)
  ensure
    pdf&.close
    reopened&.close
  end

  def assert_closed_with_metadata(pdf, first_name:)
    assert_predicate pdf, :closed?
    assert_equal %i[first_name last_name], pdf.names.sort
    assert_equal 2, pdf.field_count
    assert_equal FillablePDF::Field::TEXT, pdf.field_type(:last_name)
    assert_equal first_name, pdf.field(:first_name)
    assert_raises(FillablePDF::FileOperationError) { pdf.field(:last_name) }
    assert_raises(FillablePDF::FieldNotFoundError) { pdf.field(:missing) }
    assert_raises(FillablePDF::FileOperationError) { pdf.fields }
  end
end
