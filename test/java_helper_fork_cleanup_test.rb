require 'minitest/autorun'
require 'open3'
require 'rbconfig'

class JavaHelperForkCleanupTest < Minitest::Test
  REOPEN_AFTER_ABANDONMENT = <<~'RUBY'
    source = 'test/files/filled-out.pdf'
    GC.disable
    documents = []
    bridge = Thread.new do
      documents << FillablePDF.new(source)
      documents.first.instance_variable_get(:@bridge)
    end.value

    IO.pipe do |reader, writer|
      child = fork do
        writer.close
        reader.read
        abort 'Inherited PDF was open' unless documents.first.closed?
      end
      reader.close
      # The child keeps its copy of the array after the parent drops the PDF.
      documents.clear
      begin
        reopened = FillablePDF.new(source)
        abort 'Abandoned document left its socket open' unless bridge.instance_variable_get(:@io).closed?
        puts reopened.field(:first_name)
      rescue FillablePDF::HelperLimitError => e
        socket_closed = bridge.instance_variable_get(:@io).closed?
        helper_exited = bridge.instance_variable_get(:@runtime).exited?
        abort "#{e.message}. Old socket closed: #{socket_closed}. Old helper exited: #{helper_exited}."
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

  EXIT_WITH_INHERITED_SOCKET = <<~RUBY
    pdf = FillablePDF.new('test/files/filled-out.pdf')
    unused_child = fork { exit }
    abort 'Child failed' unless Process.wait2(unused_child).last.success?
    abort 'Child exit closed the parent helper' unless pdf.field(:first_name) == 'Test'

    fork do
      socket = pdf.instance_variable_get(:@bridge).instance_variable_get(:@io)
      abort 'Helper outlived the owning process' unless IO.select([socket], nil, nil, 5) && socket.eof?
      puts 'Test'
    end
  RUBY

  def test_abandoned_document_releases_its_slot_while_a_forked_child_holds_it
    assert_fork_cleanup(REOPEN_AFTER_ABANDONMENT)
  end

  def test_child_collects_the_inherited_socket_without_shutting_down_the_parent_helper
    assert_fork_cleanup(COLLECT_IN_CHILD)
  end

  def test_only_the_owning_process_shuts_down_the_helper_at_exit
    assert_fork_cleanup(EXIT_WITH_INHERITED_SOCKET)
  end

  def test_helper_exits_after_the_owner_bypasses_shutdown_handlers
    assert_fork_cleanup("#{EXIT_WITH_INHERITED_SOCKET}\nexit! 0")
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
    assert_equal "Test\n", output, error
  end
end
