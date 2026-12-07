require 'test_helper'
require 'digest'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class PdfLargeFieldSaveTest < Minitest::Test
  SOURCE_PDF = 'test/files/unreadable-field-value.pdf'.freeze

  def test_save_with_a_large_existing_field_and_a_constrained_java_heap
    value = 'a' * 8_000_000
    Dir.mktmpdir do |directory|
      source = File.join(directory, 'source.pdf')
      destination = File.join(directory, 'saved.pdf')
      File.binwrite(source, pdf_with_large_value(value))

      save_with_constrained_heap(source, destination)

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
               .sub('(Original)', "(#{value})").sub('/V 7 0 R', '/V (Small value)')
    offsets = body.enum_for(:scan, /^\d+ 0 obj$/).map { Regexp.last_match.begin(0) }
    entries = offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
    "#{body}xref\n0 9\n0000000000 65535 f \n#{entries}trailer\n<</Size 9 /Root 1 0 R>>\n" \
      "startxref\n#{body.bytesize}\n%%EOF\n"
  end

  def save_with_constrained_heap(source, destination)
    script = <<~RUBY
      pdf = FillablePDF.new(ARGV.fetch(0))
      pdf.set_field(:last_name, 'Edited', generate_appearance: false).save_as(ARGV.fetch(1))
      abort 'Closed field names changed' unless pdf.names.sort == %i[first_name last_name]
    RUBY
    environment = {'JAVA_TOOL_OPTIONS' => '-Xmx56m', 'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil}
    lib = File.expand_path('../lib', __dir__)
    command = [RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', script, source, destination]
    _, error, status = Open3.capture3(environment, *command)

    assert_predicate status, :success?, error
  end
end
