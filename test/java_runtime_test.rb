require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class JavaRuntimeTest < Minitest::Test
  def test_requiring_gem_fails_when_java_is_missing
    lib = File.expand_path('../lib', __dir__)
    Dir.mktmpdir do |empty_dir|
      _, error, status = Open3.capture3(
        {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil, 'JAVA_HOME' => nil, 'PATH' => empty_dir},
        RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', ''
      )

      refute_predicate status, :success?
      assert_match(/FillablePDF::JavaRuntimeError/, error)
      assert_match(/Set JAVA_HOME to its installation directory or put java on PATH/, error)
    end
  end
end
