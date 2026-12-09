require 'securerandom'
require 'timeout'
require_relative 'support/pdf_test_base'

class PdfErrorTest < PdfTestBase
  def test_set_field_with_invalid_key
    err = assert_raises FillablePDF::FieldNotFoundError do
      @pdf.set_field(:invalid_key, 'Value')
    end
    assert_match 'Unknown key name', err.message
  end

  def test_field_with_invalid_key
    err = assert_raises FillablePDF::FieldNotFoundError do
      @pdf.field(:invalid_key)
    end
    assert_match 'Unknown key name', err.message
  end

  def test_field_type_with_invalid_key
    err = assert_raises FillablePDF::FieldNotFoundError do
      @pdf.field_type(:invalid_key)
    end
    assert_match 'Unknown key name', err.message
  end

  def test_continue_after_error
    assert_raises FillablePDF::FieldNotFoundError do
      @pdf.field(:nonexistent)
    end

    @pdf.set_field(:first_name, 'Still Works')

    assert_equal 'Still Works', @pdf.field(:first_name)
  end

  def test_multiple_errors_dont_corrupt_state
    3.times do
      assert_raises FillablePDF::FieldNotFoundError do
        @pdf.field(:nonexistent)
      end
    end

    assert_predicate @pdf, :any_fields?
    assert_predicate @pdf.field_count, :positive?
  end

  def test_interrupted_reply_prevents_reusing_the_document
    socket = @pdf.instance_variable_get(:@bridge).instance_variable_get(:@io)
    interrupted = false
    socket.define_singleton_method(:gets) do |*args|
      unless interrupted
        interrupted = true
        raise Timeout::Error
      end

      super(*args)
    end

    assert_raises(Timeout::Error) { @pdf.set_field(:first_name, 'Updated') }
    assert_predicate @pdf, :closed?
    assert_raises(FillablePDF::FileOperationError) { @pdf.set_field(:invalid_key, 'Value') }
  end

  def test_closing_a_document_after_helper_exit_preserves_the_application_error
    stop_java_helper

    assert_predicate @pdf, :closed?
    error = assert_raises(RuntimeError) do
      begin
        raise 'Application failed'
      ensure
        @pdf.close
      end
    end

    assert_equal 'Application failed', error.message
  end

  def test_field_queries_raise_after_closing_a_document_with_an_exited_helper
    stop_java_helper
    @pdf.close

    assert_raises(FillablePDF::FileOperationError) { @pdf.field_count }
    assert_raises(FillablePDF::FileOperationError) { @pdf.names }
    assert_raises(FillablePDF::FileOperationError) { @pdf.fields }
  end

  def test_helper_exit_closes_its_socket_while_the_document_is_still_referenced
    socket = @pdf.instance_variable_get(:@bridge).instance_variable_get(:@io)
    stop_java_helper

    Timeout.timeout(5) { sleep 0.05 until socket.closed? }

    assert_predicate @pdf, :closed?
  end

  def test_save_as_into_missing_directory_raises
    missing_path = File.join(Dir.tmpdir, SecureRandom.uuid, 'out.pdf')

    err = assert_raises(FillablePDF::FileOperationError) { @pdf.save_as(missing_path) }
    assert_match missing_path, err.message
    assert_raises(FillablePDF::FileOperationError) { @pdf.save_as!(missing_path) }
  end

  def test_document_stays_usable_after_failed_save
    @pdf.set_field(:first_name, 'Still Here')
    assert_raises(FillablePDF::FileOperationError) { @pdf.save_as(File.join(Dir.tmpdir, SecureRandom.uuid, 'out.pdf')) }

    @pdf.save_as(@tmp)
    reloaded_pdf = FillablePDF.new(@tmp)

    assert_equal 'Still Here', reloaded_pdf.field(:first_name)
  ensure
    reloaded_pdf&.close
  end

  private

  def stop_java_helper
    runtime = @pdf.instance_variable_get(:@bridge).instance_variable_get(:@runtime)
    waiter = runtime.instance_variable_get(:@waiter)
    Process.kill('KILL', waiter.pid)

    assert waiter.join(5), 'Java helper did not exit'
  end
end
