require_relative 'support/pdf_test_base'

class PdfImageTest < PdfTestBase
  def test_set_image_with_invalid_path
    err = assert_raises FillablePDF::FileOperationError do
      @pdf.set_image(:signature, 'nonexistent.png')
    end
    assert_match 'is not found', err.message
  end

  def test_set_image_rejects_an_edit_when_close_finishes_during_path_resolution
    path, path_requested, resume_edit = pausable_image_path
    editor = Thread.new do
      assert_raises(FillablePDF::FileOperationError) { @pdf.set_image(:signature, path) }
    end
    Timeout.timeout(5) { path_requested.pop }
    @pdf.close
    resume_edit << true

    editor.value
  ensure
    resume_edit&.push(true)
    editor&.join
  end

  def test_set_image_follows_a_symlink_before_resolving_parent_traversal
    Dir.mktmpdir do |directory|
      FileUtils.mkdir_p(File.join(directory, 'actual', 'nested'))
      File.symlink(File.join('actual', 'nested'), File.join(directory, 'link'))
      FileUtils.cp('test/files/signature.png', File.join(directory, 'actual', 'image.png'))

      path = File.join(directory, 'link', '..', 'image.png')

      assert_same @pdf, @pdf.set_image(:signature, path)
    end
  end

  def test_set_image_base64_with_invalid_data
    invalid_base64 = 'invalid_base64_data'
    err = assert_raises FillablePDF::InvalidArgumentError do
      @pdf.set_image_base64(:photo, invalid_base64)
    end
    assert_match 'Invalid base64', err.message
  end

  def test_save_uses_the_replacement_image
    pdf = FillablePDF.new('test/files/image-field-edge-cases.pdf')
    pdf.set_image(:photo, 'test/files/signature.png')
    pdf.set_image_base64('photo', @base64)
    pdf.save_as(@tmp)

    assert_saved_photo(width: 1, height: 1)
  ensure
    pdf&.close
  end

  def test_set_image_raises_when_field_has_no_rectangle
    pdf = FillablePDF.new('test/files/image-field-edge-cases.pdf')

    err = assert_raises FillablePDF::FileOperationError do
      pdf.set_image(:signature, 'test/files/signature.png')
    end
    assert_match 'no visible area', err.message
  ensure
    pdf&.close
  end

  def test_set_image_works_when_field_has_no_widget_annotation
    pdf = FillablePDF.new('test/files/image-field-edge-cases.pdf')
    pdf.set_image('photo', 'test/files/signature.png')
    pdf.save_as(@tmp)

    assert_saved_photo(width: 262, height: 37)
  ensure
    pdf&.close
  end

  private

  def assert_saved_photo(width:, height:)
    pdf = File.binread(@tmp)
    appearance = pdf[%r{^<<[^\r\n]*/AP<</N (\d+) 0 R[^\r\n]*/T\(photo\)}, 1]

    assert appearance, 'Missing appearance for photo'

    image = dictionary(pdf, appearance)[%r{/XObject<</\w+ (\d+) 0 R}, 1]

    assert image, 'Missing image resource for photo'

    image_dictionary = dictionary(pdf, image)

    assert_match %r{/Subtype/Image\b}, image_dictionary
    assert_equal([width, height], %w[Width Height].map { |key| image_dictionary[%r{/#{key} (\d+)\b}, 1].to_i })
  end

  def dictionary(pdf, object_number)
    # The PDF writer emits these dictionaries as plain indirect objects.
    pdf[/^#{object_number} 0 obj\r?\n(<<[^\r\n]*)/, 1] || ''
  end

  def pausable_image_path
    path_requested = Queue.new
    resume_edit = Queue.new
    path = Object.new
    path.define_singleton_method(:to_path) do
      path_requested << true
      resume_edit.pop
      'test/files/signature.png'
    end
    [path, path_requested, resume_edit]
  end
end
