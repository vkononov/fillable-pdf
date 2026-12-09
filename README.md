
# FillablePDF

[![Gem Version](https://img.shields.io/gem/v/fillable-pdf.svg?label=Gem&logo=rubygems&logoColor=white)](https://rubygems.org/gems/fillable-pdf)
[![Ruby](https://img.shields.io/badge/Ruby-2.4%20to%204.0-CC342D?logo=ruby&logoColor=white)](https://github.com/vkononov/fillable-pdf/blob/main/.github/workflows/test.yml)
[![JDK](https://img.shields.io/badge/JDK-8%20to%2026-007396?logo=openjdk&logoColor=white)](https://github.com/vkononov/fillable-pdf/blob/main/.github/workflows/test.yml)
[![Test Matrix](https://img.shields.io/github/actions/workflow/status/vkononov/fillable-pdf/test.yml?branch=main&label=Test%20Matrix&logo=github)](https://github.com/vkononov/fillable-pdf/actions/workflows/test.yml)
[![Lint](https://img.shields.io/github/actions/workflow/status/vkononov/fillable-pdf/lint.yml?branch=main&label=Lint&logo=github)](https://github.com/vkononov/fillable-pdf/actions/workflows/lint.yml)
[![License](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/license/MIT)

FillablePDF is a Ruby gem for reading, filling, and flattening existing PDF forms. Ruby provides the public API and starts a Java helper for each open document. The helper uses the bundled iText JARs for PDF operations.

- [Architecture](#architecture)
- [Known issues](#known-issues)
- [Installation](#installation)
- [Upgrading from 1.1.4](#upgrading-from-114)
- [Usage](#usage)
- [Error handling](#error-handling)
- [Troubleshooting](#troubleshooting-issues)
- [Deployment](#deployment)
- [Example](#example)
- [Contributing](#contributing)
- [License](#license)

## Architecture

```mermaid
flowchart LR
    App[Ruby application] --> Gem[FillablePDF]
    Gem <-->|Commands, results, and PDF bytes| Java[Java helper]
    Java --> Engine[iText]
    Gem -->|Atomic replacement| Destination[Destination PDF]
```

Ruby and the helper exchange commands and PDF data over a mutually authenticated connection on `127.0.0.1`. The environment must allow local TCP connections on ephemeral ports. Ruby checks that connection when the gem loads. After opening a document, each helper request has a 60-second deadline, including the transfer of saved PDF bytes. A timeout during a read, edit, or save closes the document and raises `FillablePDF::FileOperationError`. The helper keeps changes in memory until you save. Close the document when you're done to release the Java process. Ruby and Java versions covered by CI are listed in the [test matrix](.github/workflows/test.yml).

## Known Issues

1. Read-only, write-protected or encrypted PDF files are currently not supported.
2. Adobe generated field arrays (i.e. fields with names such as `array.0` or `array.1.0`) are not supported.

## Troubleshooting Issues

### Blank Fields

* **Actual Result:**

  ![Blank](images/blank.png)

* **Expected Result:**

  ![Blank](images/checked.png)

If all of the fields are blank, try setting the `generate_appearance` flag to `true` when calling `set_field` or `set_fields`.

### Invalid Checkbox Appearances

* **Actual Result:**

  ![Blank](images/checked.png)

* **Expected Result:**

  ![Blank](images/distinct.png)

If your checkboxes are showing incorrectly, it's likely because iText is overwriting your checkbox appearances. Try setting the `generate_appearance` flag to `false` when calling `set_field` or `set_fields`.

## Installation

Install a Java 8 or later runtime wherever the application runs. The gem bundles the Java helper and iText and has zero runtime gem dependencies.

| Variable | Where to set it | Purpose |
| --- | --- | --- |
| `JAVA_HOME` | Application environment or local shell | Points to the Java installation directory. FillablePDF runs Java from its `bin` directory when set. The helper build also uses this directory. |
| `PATH` | Application environment or local shell | Supplies `java` when `JAVA_HOME` is unset or empty. The helper build also looks here for `javac` and `jar`. |

Add this line to your application's Gemfile:

```ruby
gem 'fillable-pdf'
```

And then execute:

```bash
bundle
```

Or install it yourself as:

```bash
gem install fillable-pdf
```

FillablePDF checks Java as soon as the gem is required. With the Gemfile entry above, Rails loads the gem and reports any Java setup error during boot. If you use `require: false`, add an explicit require during boot to keep that check.

In a standalone script, load the gem explicitly.

```ruby
require 'fillable-pdf'
```

## Upgrading from 1.1.4

Each open PDF now holds a Java helper. A Ruby process can have four helpers at once. An open that waits two seconds without getting a slot raises `FillablePDF::HelperLimitError`. Process batches one PDF at a time and save or close each document before opening the next. In a concurrent application, bound PDF work across the whole Ruby process and release documents in an `ensure` block.

Requiring the gem now needs a working `java` executable and permission to bind and connect to a local TCP port. Check those requirements in the application environment before upgrading. Helper requests have a 60-second deadline. If a request times out, the document closes and unsaved edits are lost. Reopen the PDF and reapply any unsaved edits before retrying.

## Usage

First of all, you should open a fillable PDF file:

```ruby
pdf = FillablePDF.new 'input.pdf'
```

> **Always remember to close your document once you're finished working with it in order to release its Java process:**

```ruby
pdf.close
```

### Method Chaining

All setter methods return `self`, allowing you to chain operations:

```ruby
pdf.set_field(:first_name, 'Richard')
   .set_field(:last_name, 'Rahl')
   .set_field(:date, Time.now.strftime('%B %e, %Y'))
   .save
   .close
```

### Checking / Unchecking Checkboxes

Use the values `'Yes'` and `'Off'` to check and uncheck checkboxes, respectively. For example:

```ruby
pdf.set_field(:newsletter, 'Yes')
pdf.set_field(:newsletter, 'Off')
```

### Checking / Unchecking Radio Buttons

Suppose you have the following a radio button field name `language` with the following options:

  - Ruby (`ruby`)
  - Python (`python`)
  - Dart (`dart`)
  - Other (`other`)

To select one of these options (or change the current option) use:

```ruby
pdf.set_field(:language, 'dart')
```

To unset the radio button use the `'Off'` string:

```ruby
pdf.set_field(:language, 'Off')
```

### Adding Signatures or Images

Digital signatures are not supported, but you can place an image or a base64 encoded image within the bounds of any form field.

SVG images are not supported. You will have to convert them to a JPG or PNG first.

See methods `set_image` and `set_image_base64` below.

### Instance Methods

An instance of `FillablePDF` has the following methods at its disposal:

* `any_fields?`
    *Determines whether the form has any fields.*

    ```ruby
    pdf.any_fields?
    # output example: true
    ```

* `field_count`
    *Returns the total number of fillable form fields.*

    ```ruby
    pdf.field_count
    # output example: 10
    ```

* `field(key)`
    *Retrieves the value of a field given its unique field name.*

    ```ruby
    pdf.field(:full_name)
    pdf.field('full_name')
    # output example: 'Richard'
    ```

* `field_type(key)`
    *Retrieves the string type of a field given its unique field name.*

    ```ruby
    pdf.field_type(:football)
    pdf.field_type('football')
    # output example: '/Btn'

    # list of all field types
    FillablePDF::Field::BUTTON # => '/Btn'
    FillablePDF::Field::CHOICE # => '/Ch'
    FillablePDF::Field::SIGNATURE # => '/Sig'
    FillablePDF::Field::TEXT # => '/Tx'
    ```

    You can check the field type by using:

    ```ruby
    pdf.field_type(:football) == FillablePDF::Field::BUTTON
    pdf.field_type('football') == FillablePDF::Field::BUTTON
    ```

* `fields`
    *Retrieves a hash of all fields and their values.*

    ```ruby
    pdf.fields
    # output example: {first_name: "Richard", last_name: "Rahl"}
    ```

* `set_field(key, value, generate_appearance: nil)`
    *Sets the value of a field given its unique field name and value, with an optional `generate_appearance` directive.*

    ```ruby
    pdf.set_field(:first_name, 'Richard')
    pdf.set_field('first_name', 'Richard')
    # result: changes the value of 'first_name' to 'Richard'
    ```

  Optionally, you can choose to override iText's `generateAppearance` flag to take better control of your field's appearance, using `generate_appearance`. Passing `true` will force the field to generate its own appearance, while setting it to `false` would leave the appearance generation up to the PDF viewer application. Omitting the parameter would allow iText to decide what should happen.

    ```ruby
    pdf.set_field(:first_name, 'Richard', generate_appearance: true)
    pdf.set_field('first_name', 'Richard', generate_appearance: false)
    ```

* `set_fields(fields, generate_appearance: nil)`
    *Sets the values of multiple fields given a set of unique field names and values, with an optional `generate_appearance` directive.*

    ```ruby
    pdf.set_fields({first_name: 'Richard', last_name: 'Rahl'})
    # result: changes the values of 'first_name' and 'last_name'
    ```

  Optionally, you can choose to override iText's `generateAppearance` flag to take better control of your fields' appearance, using `generate_appearance`. Passing `true` will force the field to generate its own appearance, while setting it to `false` would leave the appearance generation up to the PDF viewer application. Omitting the parameter would allow iText to decide what should happen.

    ```ruby
    pdf.set_fields({first_name: 'Richard', last_name: 'Rahl'}, generate_appearance: true)
    pdf.set_fields({first_name: 'Richard', last_name: 'Rahl'}, generate_appearance: false)
    ```

* `set_image(key, file_path)`
  *Places an image file within the rectangular bounding box of the given form field.*

    ```ruby
    pdf.set_image(:signature, 'signature.png')
    pdf.set_image('signature', 'signature.png')
    # result: the image 'signature.png' is shown in the foreground of the form field
    ```

* `set_image_base64(key, base64_image_data)`
  *Places a base64 encoded image within the rectangular bounding box of the given form field.*

    ```ruby
    pdf.set_image_base64('signature', 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==')
    pdf.set_image_base64(:signature, 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==')
    # result: the base64 encoded image is shown in the foreground of the form field
    ```

* `rename_field(old_key, new_key)`
    *Renames a field given its unique field name and the new field name.*

    ```ruby
    pdf.rename_field(:last_name, :surname)
    pdf.rename_field('last_name', 'surname')
    # result: renames field name 'last_name' to 'surname'
    # NOTE: this action does not take effect until the document is saved
    ```

* `remove_field(key)`
    *Removes a field from the document given its unique field name.*

    ```ruby
    pdf.remove_field(:last_name)
    pdf.remove_field('last_name')
    # result: physically removes field 'last_name' from document
    ```

* `names`
    *Returns a list of all field keys used in the document.*

    ```ruby
    pdf.names
    # output example: [:first_name, :last_name]
    ```

* `values`
    *Returns a list of all field values used in the document.*

    ```ruby
    pdf.values
    # output example: ["Rahl", "Richard"]
    ```

* `save(flatten: false)`
    *Overwrites the previously opened PDF document and flattens it if requested.*

    ```ruby
    pdf.save
    # result: document is saved without flattening
    pdf.save(flatten: true)
    # result: document is saved with flattening
    ```

* `save_as(file_path, flatten: false)`
    *Saves the filled out PDF document in a given path and flattens it if requested. If the path matches the current file, calls save() instead.*

    ```ruby
    pdf.save_as('output.pdf')
    # result: document is saved in a given path without flattening
    pdf.save_as('output.pdf', flatten: true)
    # result: document is saved in a given path with flattening
    ```

    **NOTE:** Saving the file automatically closes the input file, so you would need to reinitialize the `FillablePDF` class before making any more changes or saving another copy.

    Field names, counts, and types remain available after saving or closing if the helper could read them. Field values also remain available when their raw and decoded representations fit the 1 MiB encoded snapshot budget. Read stream-backed, oversized, or otherwise unavailable values while the document is open. An unavailable value query on a closed document raises `FillablePDF::FileOperationError`.

* `save_as!(file_path, flatten: false)`
    *Saves the filled out PDF document in a given path and flattens it if requested. Raises an error if the path matches the current file (use save() instead).*

    ```ruby
    pdf.save_as!('output.pdf')
    # result: document is saved in a new path
    pdf.save_as!(pdf.path)
    # raises InvalidArgumentError
    ```

* `close`
    *Closes the PDF document discarding all unsaved changes.*

    ```ruby
    pdf.close
    # result: document is closed
    ```

* `closed?`
    *Checks if the PDF document is closed.*

    ```ruby
    pdf.closed?
    # output example: false
    pdf.close
    pdf.closed?
    # output example: true
    ```

## Error Handling

The gem raises custom error classes for different error conditions, making it easier to catch specific problems:

```ruby
begin
  pdf = FillablePDF.new('input.pdf')
  pdf.field(:nonexistent_field)
rescue FillablePDF::FieldNotFoundError => e
  puts "Field not found: #{e.message}"
rescue FillablePDF::InvalidArgumentError => e
  puts "Invalid input: #{e.message}"
rescue FillablePDF::FileOperationError => e
  puts "File error: #{e.message}"
rescue FillablePDF::Error => e
  puts "General error: #{e.message}"
ensure
  pdf&.close
end
```

### Error Classes

- **`FillablePDF::Error`** - Base class for all gem errors
- **`FillablePDF::JavaRuntimeError`** - Raised when the gem loads and the Java helper cannot start
- **`FillablePDF::FieldNotFoundError`** - Raised when a field doesn't exist in the PDF
- **`FillablePDF::InvalidArgumentError`** - Raised when invalid arguments are provided
- **`FillablePDF::FileOperationError`** - Raised when file operations fail (file not found, cannot save, etc.)
- **`FillablePDF::HelperLimitError`** - A `FileOperationError` raised when all four helper slots in a Ruby process stay occupied for two seconds while opening a document. Closing or saving an open document frees a slot.

### Common Error Scenarios

```ruby
# Field doesn't exist
pdf.field(:nonexistent) # raises FieldNotFoundError

# Invalid input
pdf.set_field(:name, nil) # raises InvalidArgumentError

# File not found
pdf = FillablePDF.new('missing.pdf') # raises FileOperationError

# Operations on closed document
pdf.close
pdf.set_field(:name, 'test') # raises FileOperationError
```

## Deployment

Make Java available to the application in each environment where FillablePDF loads, including during Rails boot. Puma and Passenger can preload the gem before forking workers. Open each PDF in the worker that uses it.

### Heroku

Add the JVM buildpack before the Ruby buildpack to provide the Java runtime.

```bash
heroku buildpacks:add heroku/jvm
heroku buildpacks:add heroku/ruby
```

## Example

The following [run.rb](example/run.rb) with [input.pdf](example/input.pdf) is located in the [example](example) directory. It uses most of the methods that are described above and generates the output files [output.pdf](example/output.pdf) and [output.flat.pdf](example/output.flat.pdf).

```ruby
require_relative '../lib/fillable-pdf'

# Get the directory where this script is located
EXAMPLE_DIR = __dir__

BASE64_PHOTO = 'iVBORw0KGgoAAAANSUhEUgAAAAUAAAAFCAYAAACNbyblAAAAHElEQVQI12P4//8/w38GIAXDIBKE0DHxgljNBAAO9TXL0Y4OHwAAAABJRU5ErkJggg==' # rubocop:disable Layout/LineLength

# opening a fillable PDF
pdf = FillablePDF.new(File.join(EXAMPLE_DIR, 'input.pdf'))

# total number of fields
if pdf.any_fields?
  puts "The form has a total of #{pdf.field_count} fields."
else
  puts 'The form is not fillable.'
end

puts

# setting form fields
pdf.set_fields({first_name: 'Richard', last_name: 'Rahl'})
pdf.set_fields(
  {football: 'Yes', baseball: 'Yes', basketball: 'Yes', nascar: 'Yes', hockey: 'Yes', rugby: 'Yes'},
  generate_appearance: false
)
pdf.set_field(:date, Time.now.strftime('%B %e, %Y'))
pdf.set_field(:newsletter, 'Off') # uncheck the checkbox
pdf.set_field(:language, 'dart') # select a radio button option
pdf.set_image_base64(:photo, BASE64_PHOTO)
pdf.set_image(:signature, File.join(EXAMPLE_DIR, 'signature.png'))

# list of fields
puts "Fields hash: #{pdf.fields}"

puts

# list of field names
puts "Keys: #{pdf.names}"

puts

# list of field values
puts "Values: #{pdf.values}"

puts

# Checking field type
if pdf.field_type(:rugby) == FillablePDF::Field::BUTTON
  puts "Field 'football' is of type BUTTON"
else
  puts "Field 'football' is not of type BUTTON"
end

puts

# Renaming field
pdf.rename_field :last_name, :surname
puts "Renamed field 'last_name' to 'surname'"

puts

# Removing field
pdf.remove_field :marketing
puts "Removed field 'marketing'"

# saving the filled out PDF in another file
pdf.save_as(File.join(EXAMPLE_DIR, 'output.pdf'))

# saving another copy of the filled out PDF in another file and making it non-editable
pdf = FillablePDF.new(File.join(EXAMPLE_DIR, 'output.pdf'))
pdf.save_as File.join(EXAMPLE_DIR, 'output.flat.pdf'), flatten: true

# closing the document
pdf.close
```

The example above produces the following output and also generates the output file [output.pdf](example/output.pdf).

```text
The form has a total of 14 fields.

Fields hash: {last_name: "Rahl", first_name: "Richard", football: "Yes", baseball: "Yes", basketball: "Yes", date: "August 12, 2026", newsletter: "Off", nascar: "Yes", language: "dart", signature: "", photo: "", rugby: "Yes", hockey: "Yes", marketing: ""}

Keys: [:last_name, :first_name, :football, :baseball, :basketball, :date, :newsletter, :nascar, :language, :signature, :photo, :rugby, :hockey, :marketing]

Values: ["Rahl", "Richard", "Yes", "Yes", "Yes", "August 12, 2026", "Off", "Yes", "dart", "", "", "Yes", "Yes", ""]

Field 'football' is of type BUTTON

Renamed field 'last_name' to 'surname'

Removed field 'marketing'
```

## Contributing

Install the development tools and run the form tests.

```bash
bundle install
bundle exec rake test
```

The [Test workflow](.github/workflows/test.yml) exercises the bundled helper and PDF operations across supported Ruby and Java versions. The [Lint workflow](.github/workflows/lint.yml) runs RuboCop.

```bash
bin/lint --no-fix
```

The helper source is in [java/FillablePdfBridge.java](java/FillablePdfBridge.java). When it changes, use a Java 8 JDK to rebuild the JAR and run the tests against it. CI compares the bundled classes against a fresh Java 8 build.

```bash
bin/build-java
bundle exec rake test
```

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/license/MIT).

However, you must also adhere to the [iText License](https://github.com/itext/itext-java) when using this gem in your project.
