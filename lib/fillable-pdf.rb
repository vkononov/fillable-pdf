require_relative 'fillable-pdf/java_bridge'
require_relative 'fillable-pdf/field'
require 'tempfile'

class FillablePDF # rubocop:disable Metrics/ClassLength
  JavaBridge.verify_runtime!
  ##
  # Opens a given fillable-pdf PDF file and prepares it for modification.
  #
  #   @param [String|Symbol] file_path the name of the PDF file or file path
  #   @raise [FileOperationError] if the file is not found or cannot be opened
  #
  def initialize(file_path)
    @file_path = file_path
    @source_path = existing_path(file_path)
    @bridge = open_bridge
  end

  ##
  # Determines whether the form has any fields.
  #
  #   @return [Boolean] true if form has fields, false otherwise
  #
  def any_fields?
    field_count.positive?
  end

  ##
  # Returns the total number of fillable form fields.
  #
  #   @return [Integer] the number of fields
  #
  def field_count
    bridge = @bridge
    return names.size unless bridge

    bridge.request('count').first.to_i
  end

  ##
  # @deprecated Use {#field_count} instead
  def num_fields
    warn '[DEPRECATION] `num_fields` is deprecated. Use `field_count` instead.'
    field_count
  end

  ##
  # Retrieves the value of a field given its unique field name.
  #
  #   @param [String|Symbol] key the field name
  #   @return [String] the value of the field
  #   @raise [FieldNotFoundError] if the field does not exist
  #
  def field(key)
    bridge = @bridge
    return closed_field_value(key).dup unless bridge

    bridge.request('value', key.to_s).first
  end

  ##
  # Retrieves the string type of a field given its unique field name.
  #
  #   @param [String|Symbol] key the field name
  #   @return [String, nil] the type of the field (e.g., '/Btn', '/Tx', '/Ch', '/Sig')
  #   @raise [FieldNotFoundError] if the field does not exist
  #
  def field_type(key)
    bridge = @bridge
    return closed_field_type(key).dup unless bridge

    bridge.request('type', key.to_s).first
  end

  ##
  # Retrieves a hash of all fields and their values.
  #
  #   @return [Hash{Symbol => String}] hash of field keys (as symbols) and values
  #
  def fields
    bridge = @bridge
    return closed_field_values.transform_values(&:dup) unless bridge

    unpack_field_pairs(bridge.request('fields'))
  end

  ##
  # Sets the value of a field given its unique field name and value.
  #
  #   @param [String|Symbol] key the field name
  #   @param [String|Symbol] value the field value
  #   @param [Boolean, nil] generate_appearance true to generate appearance, false to let the PDF viewer application generate form field appearance, nil (default) to let iText decide what's appropriate
  #   @return [self] returns self for method chaining
  #   @raise [InvalidArgumentError] if key or value are invalid
  #   @raise [FieldNotFoundError] if the field does not exist
  #
  def set_field(key, value, generate_appearance: nil)
    bridge = ensure_document_open
    validate_input(key, value)
    unless [nil, true, false].include?(generate_appearance)
      raise InvalidArgumentError, 'Generate appearance must be true, false, or nil'
    end

    appearance = generate_appearance.nil? ? 'default' : generate_appearance.to_s
    bridge.request('set', key.to_s, value.to_s, appearance)
    self
  end

  ##
  # Sets an image within the bounds of the given form field. It doesn't matter
  # what type of form field it is (signature, image, etc). The image will be scaled
  # to fill the available space while preserving its aspect ratio. All previous
  # content will be removed, which means you cannot have both text and image.
  #
  #   @param [String|Symbol] key the field name
  #   @param [String|Symbol] file_path the name of the image file or image path
  #   @return [self] returns self for method chaining
  #   @raise [FileOperationError] if the image file or field cannot be used
  #
  def set_image(key, file_path)
    bridge = ensure_document_open
    place_image(bridge, 'image', key, existing_path(file_path))
  end

  ##
  # Sets an image within the bounds of the given form field. It doesn't matter
  # what type of form field it is (signature, image, etc). The image will be scaled
  # to fill the available space while preserving its aspect ratio. All previous
  # content will be removed, which means you cannot have both text and image.
  #
  #   @param [String|Symbol] key the field name
  #   @param [String] base64_image_data base64 encoded image data
  #   @return [self] returns self for method chaining
  #   @raise [InvalidArgumentError] if the base64 data is invalid
  #   @raise [FileOperationError] if the image data or field cannot be used
  #
  def set_image_base64(key, base64_image_data)
    bridge = ensure_document_open
    unless base64_image_data.is_a?(String) && base64_image_data.ascii_only? &&
           %r{\A[A-Za-z0-9+/=]*\z}.match?(base64_image_data)
      raise InvalidArgumentError, 'Invalid base64 data'
    end

    place_image(bridge, 'image_base64', key, encoded_image: base64_image_data)
  end

  ##
  # Sets the values of multiple fields given a set of unique field names and values.
  #
  #   @param [Hash{String, Symbol => String}] fields the set of field names and values
  #   @param [Boolean, nil] generate_appearance true to generate appearance, false to let the PDF viewer application generate form field appearance,  nil (default) to let iText decide what's appropriate
  #   @return [self] returns self for method chaining
  #   @raise [InvalidArgumentError] if any key or value is invalid
  #   @raise [FieldNotFoundError] if any field does not exist
  #
  def set_fields(fields, generate_appearance: nil)
    ensure_document_open
    fields.each { |key, value| set_field(key, value, generate_appearance: generate_appearance) }
    self
  end

  ##
  # Renames a field given its unique field name and the new field name.
  #
  #   @param [String|Symbol] old_key the current field name
  #   @param [String|Symbol] new_key the new field name
  #   @return [self] returns self for method chaining
  #   @raise [FieldNotFoundError] if the field does not exist
  #   @raise [InvalidArgumentError] if the new field name already exists
  #
  def rename_field(old_key, new_key)
    bridge = ensure_document_open
    validate_field_name(old_key)
    validate_field_name(new_key)
    bridge.request('rename', old_key.to_s, new_key.to_s)
    self
  rescue FileOperationError => e
    raise FileOperationError, "Unable to rename field `#{old_key}` to `#{new_key}`: #{e.message}"
  end

  ##
  # Removes a field from the document given its unique field name.
  #
  #   @param [String|Symbol] key the field name
  #   @return [self] returns self for method chaining
  #   @raise [FieldNotFoundError] if the field does not exist
  #
  def remove_field(key)
    bridge = ensure_document_open
    validate_field_name(key)
    bridge.request('remove', key.to_s)
    self
  end

  ##
  # Returns a list of all field keys used in the document.
  #
  #   @return [Array<Symbol>] array of field names as symbols
  #
  def names
    bridge = @bridge
    return bridge.request('names').map(&:to_sym) if bridge

    closed_field_types.keys
  end

  ##
  # Returns a list of all field values used in the document.
  #
  #   @return [Array<String>] array of field values
  #
  def values
    fields.values
  end

  ##
  # Overwrites the previously opened PDF document and flattens it if requested.
  #
  #   @param [Boolean] flatten true if PDF should be flattened, false otherwise
  #   @return [self] returns self for method chaining
  #   @raise [FileOperationError] if the save operation fails
  #
  def save(flatten: false)
    ensure_document_open
    write_document(@source_path, flatten: flatten)
    self
  rescue StandardError => e
    raise FileOperationError, "Failed to save file `#{@file_path}`: #{e.message}"
  end

  ##
  # Saves the filled out PDF document in a given path and flattens it if requested.
  # The destination is replaced only after the document has been finalized.
  #
  #   @param [String] file_path the name of the PDF file or file path
  #   @param [Boolean] flatten true if PDF should be flattened, false otherwise
  #   @return [self] returns self for method chaining
  #   @raise [FileOperationError] if the save operation fails
  #
  def save_as(file_path, flatten: false)
    ensure_document_open
    write_document(destination_path(file_path), flatten: flatten)
    self
  rescue StandardError => e
    raise FileOperationError, "Failed to save file `#{file_path}`: #{e.message}"
  end

  ##
  # Saves the filled out PDF document in a given path and flattens it if requested.
  # Raises an error if the path matches the current file path (use save() instead).
  #
  #   @param [String] file_path the name of the PDF file or file path
  #   @param [Boolean] flatten true if PDF should be flattened, false otherwise
  #   @return [self] returns self for method chaining
  #   @raise [InvalidArgumentError] if file_path matches the current file path
  #   @raise [FileOperationError] if the save operation fails
  #
  def save_as!(file_path, flatten: false)
    ensure_document_open
    destination = destination_path(file_path)
    if same_source_file?(destination)
      raise InvalidArgumentError,
            'Cannot save_as! to the same file path. Use save() instead.'
    end

    write_document(destination, flatten: flatten)
    self
  rescue InvalidArgumentError
    raise
  rescue StandardError => e
    raise FileOperationError, "Failed to save file `#{file_path}`: #{e.message}"
  end

  ##
  # Closes the PDF document discarding all unsaved changes.
  #
  # @return [Boolean] true if document is closed
  #
  def close
    @bridge&.close { |bridge| cache_fields_before_close(bridge) }
    true
  ensure
    @bridge = nil
    @helper_owner = nil
  end

  ##
  # Checks if the PDF document is closed.
  #
  # @return [Boolean] true if document is closed, false otherwise
  #
  def closed?
    bridge = @bridge
    bridge.nil? || bridge.closed?
  end

  private

  def open_bridge
    bridge = JavaBridge.new(@source_path)
    @helper_owner = Object.new
    bridge.release_with(@helper_owner)
    opened = true
    bridge
  rescue HelperLimitError
    raise
  rescue StandardError => e
    handle_pdf_open_error(e)
  ensure
    bridge&.close unless opened
  end

  def existing_path(file_path)
    File.realpath(file_path)
  rescue Errno::ENOENT, Errno::ENOTDIR
    raise FileOperationError, "File <#{file_path}> is not found"
  rescue SystemCallError => e
    raise FileOperationError, "Unable to resolve file <#{file_path}>: #{e.message}"
  end

  def place_image(bridge, command, key, *arguments, **options)
    bridge.request(command, key.to_s, *arguments, **options)
    self
  rescue FieldNotFoundError => e
    raise FileOperationError, "Failed to set image for field '#{key}': #{e.message}"
  end

  def same_source_file?(destination)
    @source_path == destination || File.identical?(@source_path, destination)
  end

  def destination_path(file_path)
    home_prefix = File::ALT_SEPARATOR ? %r{\A~[^/\\]*} : %r{\A~[^/]*}
    path = file_path.to_s.sub(home_prefix) { |home| File.expand_path(home) }
    return File.realpath(path) if File.exist?(path) || File.symlink?(path)

    File.join(File.realpath(File.dirname(path)), File.basename(path))
  end

  # Keep the existing destination intact until finalization and writing succeed.
  def write_document(destination, flatten:)
    mode = File.stat(destination).mode & 0o777 if File.exist?(destination)
    temporary = Tempfile.new(['.fillable-pdf-', '.pdf'], File.dirname(destination))
    temporary.binmode
    finalize(output: temporary, flatten: flatten)
    temporary.flush
    temporary.fsync
    temporary.chmod(mode) if mode
    temporary.close
    File.rename(temporary.path, destination)
  ensure
    temporary&.close!
  end

  def finalize(output:, flatten:)
    ensure_document_open.close do |bridge|
      cache_closed_fields(bridge)
      bridge.request('save', flatten ? 'true' : 'false', output: output)
    end
  rescue StandardError => e
    raise FileOperationError, "Failed to finalize document: #{e.message}"
  ensure
    @bridge = nil
    @helper_owner = nil
  end

  def cache_fields_before_close(bridge)
    cache_closed_fields(bridge) unless bridge.closed?
  rescue FileOperationError
    raise unless bridge.closed?
  end

  def cache_closed_fields(bridge)
    @closed_field_types = unpack_field_pairs(bridge.request('metadata'))
    @closed_field_values = snapshot_field_values(bridge)
  end

  def snapshot_field_values(bridge)
    unpack_field_pairs(bridge.snapshot)
  rescue FileOperationError
    raise if bridge.closed?

    nil
  end

  def unpack_field_pairs(entries)
    entries.each_slice(2).with_object({}) do |(name, value), fields|
      fields[name.to_sym] = value
    end
  end

  def closed_field_types
    @closed_field_types || raise(FileOperationError, 'Closed PDF field metadata is unavailable')
  end

  def closed_field_type(key)
    closed_field_types.fetch(key.to_s.to_sym) do
      raise FieldNotFoundError, "Unknown key name `#{key}'"
    end
  end

  def closed_field_value(key)
    name = key.to_s.to_sym
    raise FieldNotFoundError, "Unknown key name `#{key}'" unless closed_field_types.key?(name)

    (@closed_field_values || {}).fetch(name) do
      raise FileOperationError, "Closed PDF field value is unavailable for `#{key}'"
    end
  end

  def closed_field_values
    count = closed_field_types.size
    return @closed_field_values if @closed_field_values&.size == count
    return {} if count.zero?

    raise FileOperationError, 'Closed PDF field values are unavailable'
  end

  def validate_input(key, value)
    validate_field_name(key)
    raise InvalidArgumentError, 'Field value cannot be nil' if value.nil?
  end

  def validate_field_name(key)
    raise InvalidArgumentError, 'Field name must be a string or symbol' unless key.is_a?(String) || key.is_a?(Symbol)
  end

  def ensure_document_open
    bridge = @bridge
    raise FileOperationError, 'Cannot perform operation on a closed PDF document' if bridge.nil? || bridge.closed?

    bridge
  end

  def handle_pdf_open_error(err)
    raise FileOperationError, "#{err.message} (Input file may be corrupt, incompatible, read-only, write-protected, encrypted, or may not have any form fields)" # rubocop:disable Layout/LineLength
  end
end
