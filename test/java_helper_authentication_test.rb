require 'minitest/autorun'
require 'open3'
require 'socket'
require 'timeout'

class JavaHelperAuthenticationTest < Minitest::Test
  def test_helper_rejects_a_peer_without_the_client_token
    helper_token = 'a' * 64
    client_token = 'b' * 64
    TCPServer.open('127.0.0.1', 0) do |server|
      Open3.popen3(*java_command) do |input, _, _, waiter|
        input.puts(server.addr[1], helper_token, client_token, Process.pid)
        input.close

        assert_peer_rejected(server, helper_token)
        assert_predicate waiter.value, :success?
      end
    end
  end

  private

  def assert_peer_rejected(server, helper_token)
    connection = nil
    Timeout.timeout(10) do
      connection = server.accept

      assert_equal helper_token, connection.read(helper_token.bytesize)

      connection.puts('!' * (helper_token.bytesize - 1))

      assert_nil connection.gets
    end
  ensure
    connection&.close
  end

  def java_command
    java_home = ENV.fetch('JAVA_HOME', '')
    executable = File::ALT_SEPARATOR ? 'java.exe' : 'java'
    executable = File.join(java_home, 'bin', executable) unless java_home.empty?
    [executable, '-cp', File.expand_path('../ext/*', __dir__), 'FillablePdfBridge']
  end
end
