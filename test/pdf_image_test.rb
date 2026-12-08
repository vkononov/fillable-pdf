require_relative 'support/pdf_test_base'

class PdfImageTest < PdfTestBase
  def test_that_an_image_can_be_placed_in_signature_field
    assert @pdf.set_image(:signature, 'test/files/signature.png')
  end

  def test_that_a_base64_can_be_placed_in_photo_field
    assert @pdf.set_image_base64(:photo, @base64)
  end

  def test_set_image_base64_with_tempfile
    Tempfile.create(['image', '.png']) do |_temp|
      image_data = [File.binread('test/files/signature.png')].pack('m0')
      @pdf.set_image_base64(:signature, image_data)

      assert @pdf.set_image_base64(:signature, image_data)
    end
  end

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

      @pdf.set_image(:signature, File.join(directory, 'link', '..', 'image.png')).save_as(@tmp)
    end
    reloaded = FillablePDF.new(@tmp)

    assert_predicate reloaded, :any_fields?
  ensure
    reloaded&.close
  end

  def test_set_image_base64_with_invalid_data
    invalid_base64 = 'invalid_base64_data'
    err = assert_raises FillablePDF::InvalidArgumentError do
      @pdf.set_image_base64(:photo, invalid_base64)
    end
    assert_match 'Invalid base64', err.message
  end

  def test_set_multiple_images
    assert @pdf.set_image(:signature, 'test/files/signature.png')
    assert @pdf.set_image_base64(:photo, @base64)
  end

  def test_set_image_overwrites_previous_image
    @pdf.set_image(:signature, 'test/files/signature.png')

    assert @pdf.set_image(:signature, 'test/files/signature.png')
  end

  def test_set_image_base64_overwrites_previous_value
    @pdf.set_image_base64(:photo, @base64)

    assert @pdf.set_image_base64(:photo, @base64)
  end

  def test_set_image_with_string_key
    assert @pdf.set_image('signature', 'test/files/signature.png')
  end

  def test_set_image_base64_with_string_key
    assert @pdf.set_image_base64('photo', @base64)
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
    pdf.set_image(:photo, 'test/files/signature.png')
    pdf.save_as(@tmp)

    assert_operator File.size(@tmp), :positive?
  ensure
    pdf&.close
  end

  private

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
