require 'test_helper'
require 'digest'
require 'tmpdir'

class PdfLargeFieldSaveTest < Minitest::Test
  SOURCE_PDF = 'test/files/unreadable-field-value.pdf'.freeze

  def test_save_preserves_a_field_whose_raw_pdf_value_exceeds_the_snapshot_budget
    value = 'a' * 600_000
    Dir.mktmpdir do |directory|
      source = File.join(directory, 'source.pdf')
      destination = File.join(directory, 'saved.pdf')
      File.binwrite(source, pdf_with_large_value('\141' * value.length))

      save_with_names_only(source, destination)

      assert_saved_values(destination, value)
    end
  end

  private

  def assert_saved_values(destination, value)
    reopened = FillablePDF.new(destination)

    assert_equal 'Edited', reopened.field(:last_name)
    assert_equal Digest::SHA256.hexdigest(value), Digest::SHA256.hexdigest(reopened.field(:first_name))
  ensure
    reopened&.close
  end

  def pdf_with_large_value(value)
    body = File.binread(SOURCE_PDF).split(/^xref\n/, 2).first
               .sub('(Original)') { "(#{value})" }.sub('/V 7 0 R', '/V (Small value)')
    offsets = body.enum_for(:scan, /^\d+ 0 obj$/).map { Regexp.last_match.begin(0) }
    entries = offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    "#{body}xref\n0 9\n0000000000 65535 f \n#{entries}trailer\n<</Size 9 /Root 1 0 R>>\n" \
      "startxref\n#{body.bytesize}\n%%EOF\n"
  end

  def save_with_names_only(source, destination)
    pdf = FillablePDF.new(source)
    pdf.set_field(:last_name, 'Edited', generate_appearance: false).save_as(destination)

    assert_equal %i[first_name last_name], pdf.names.sort
    assert_equal 2, pdf.field_count
    assert_raises(FillablePDF::FileOperationError) { pdf.field(:first_name) }
  ensure
    pdf&.close
  end
end
