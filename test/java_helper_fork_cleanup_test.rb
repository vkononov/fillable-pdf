require 'minitest/autorun'
require 'open3'
require 'rbconfig'

class JavaHelperForkCleanupTest < Minitest::Test
  REOPEN_AFTER_ABANDONMENT = <<~RUBY
    source = 'test/files/filled-out.pdf'
    GC.disable
    IO.pipe do |reader, writer|
      child, bridge = Thread.new do
        pdf = FillablePDF.new(source)
        child_pid = fork do
          writer.close
          reader.read
          abort 'Inherited PDF was open' unless pdf.closed?
        end
        bridge = pdf.instance_variable_get(:@bridge)
        # The fork block captures this local. Clear the parent's copy before forcing GC.
        pdf = nil
        [child_pid, bridge]
      end.value
      reader.close
      begin
        reopened = FillablePDF.new(source)
        abort 'Abandoned document left its socket open' unless bridge.instance_variable_get(:@io).closed?
        puts reopened.field(:first_name)
      ensure
        writer.close
        abort 'Child failed' unless Process.wait2(child).last.success?
        reopened&.close
      end
    end
  RUBY

  COLLECT_IN_CHILD = <<~RUBY
    documents = []
    descriptor = Thread.new do
      documents << FillablePDF.new('test/files/filled-out.pdf')
      documents.first.instance_variable_get(:@bridge).instance_variable_get(:@io).fileno
    end.value

    Socket.pair(:UNIX, :STREAM, 0) do |parent_socket, child_socket|
      child = fork do
        parent_socket.close
        documents.clear
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        loop do
          GC.start
          begin
            IO.for_fd(descriptor, autoclose: false)
          rescue Errno::EBADF
            break
          end
          abort 'Child kept its inherited socket open' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

          sleep 0.05
        end
        child_socket.puts 'Collected'
        child_socket.read
      end
      child_socket.close
      begin
        abort 'Child did not collect the inherited PDF' unless parent_socket.gets&.chomp == 'Collected'

        puts documents.first.field(:first_name)
      ensure
        parent_socket.close
        abort 'Child failed' unless Process.wait2(child).last.success?

        documents.first.close
      end
    end
  RUBY

  def test_abandoned_document_releases_its_slot_while_a_forked_child_holds_it
    assert_fork_cleanup(REOPEN_AFTER_ABANDONMENT)
  end

  def test_child_collects_the_inherited_socket_without_shutting_down_the_parent_helper
    assert_fork_cleanup(COLLECT_IN_CHILD)
  end

  private

  def assert_fork_cleanup(script)
    skip 'Process forking is unavailable' unless Process.respond_to?(:fork)

    lib = File.expand_path('../lib', __dir__)
    env = {'RUBYOPT' => nil, 'BUNDLER_SETUP' => nil, 'FILLABLE_PDF_MAX_HELPERS' => '1'}
    output, error, status = Open3.capture3(
      env, RbConfig.ruby, '-I', lib, '-r', 'fillable-pdf', '-e', script
    )

    assert_predicate status, :success?, error
    assert_equal "Test\n", output
  end
end
