require 'ipaddr'
require 'json'
require 'socket'
require 'uri'
require 'koholint'
require 'koholint/viewer/explorer'
require 'koholint/archive'
require 'koholint/viewer/feed'
require 'koholint/viewer/machines'
require 'koholint/viewer/registry'
require 'koholint/viewer/story'

module Koholint
  module Viewer
    class Server
      PAGE_PATH = File.join(__dir__, 'page.html')
      PAGES = { app: File.join(__dir__, 'app.html'), runs: File.join(__dir__, 'runs.html'), compare: File.join(__dir__, 'compare.html'), atlas: File.join(__dir__, 'atlas.html') }.freeze
      MAX_LINE = 8192
      MAX_HEADERS = 100
      MAX_BODY = 32_768
      INSIGHTS = { '/map.json' => :map, '/timeline.json' => :timeline, '/cockpit.json' => :cockpit }.freeze
      READ_TIMEOUT = 5

      attr_reader :listener
      attr_writer :follower, :feed, :explorer, :run_dir

      def initialize(follower: nil, feed: nil, explorer: nil, machines: Machines.new, port: 0, host: '127.0.0.1', read_timeout: READ_TIMEOUT)
        @follower = follower
        @feed = feed
        @explorer = explorer
        @machines = machines
        @port = port
        @read_timeout = read_timeout
        @host = host
        @connections = []
        @clients = []
        @lock = Mutex.new
      end

      def bind
        @page = File.binread(PAGE_PATH)
        @pages = PAGES.transform_values { |path| File.binread(path) }
        @listener ||= TCPServer.new(@host, @port)
        @listener.local_address.ip_port
      rescue Errno::EADDRINUSE
        raise Error, "port #{@port} is already in use; choose another port with --port"
      end

      def start
        port = bind
        @acceptor = Thread.new { accept_loop }
        port
      end

      def viewed_within?(seconds) = !@viewed_at.nil? && Process.clock_gettime(Process::CLOCK_MONOTONIC) - @viewed_at < seconds

      def stop
        @listener&.close
        @acceptor&.join(2)
        threads, clients = @lock.synchronize { [@connections.dup, @clients.dup] }
        clients.each { |client| client.close unless client.closed? rescue nil }
        threads.each { |thread| thread.join(1) || thread.kill }
      end

      private

      def accept_loop
        loop do
          socket = @listener.accept
          @lock.synchronize do
            @clients.reject!(&:closed?)
            @clients << socket
          end
          thread = Thread.new(socket) { |client| serve(client) }
          @lock.synchronize do
            @connections.select!(&:alive?)
            @connections << thread
          end
        end
      rescue IOError, Errno::EBADF
        nil
      end

      def serve(client)
        line = read_line(client)
        return unless line

        headers = read_headers(client) or return
        method, target, = line.split(' ')
        path, query = target.to_s.split('?', 2)
        body = method == 'POST' ? read_body(client, headers['content-length']) : ''
        status, type, body, extra = body ? respond(method, path, query.to_s, headers, body) : too_large
        head = "HTTP/1.1 #{status}\r\nContent-Type: #{type}\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n"
        COMMON.merge(type.start_with?('text/html') ? HTML : {}, extra).each { |name, value| head << "#{name}: #{value}\r\n" }
        client.write("#{head}\r\n", body)
      rescue IOError, SystemCallError
        nil
      ensure
        client.close unless client.closed?
      end

      def read_line(client)
        return nil unless client.wait_readable(@read_timeout)

        client.gets("\n", MAX_LINE)
      end

      def read_headers(client)
        headers = {}
        MAX_HEADERS.times do
          header = read_line(client) or return nil
          return headers if header.strip.empty?

          name, value = header.split(':', 2)
          headers[name.strip.downcase] = value.to_s.strip if value
        end
        nil
      end

      def read_body(client, length)
        return nil unless length.to_s.match?(/\A\d{1,5}\z/) && length.to_i <= MAX_BODY

        data = +''
        while data.bytesize < length.to_i
          return nil unless client.wait_readable(@read_timeout)

          data << client.readpartial(length.to_i - data.bytesize)
        end
        data
      end

      def too_large = ['413 Content Too Large', 'text/plain', "request body missing or too large\n", {}]

      def respond(method, path, query, headers, body)
        return post(path, query, headers, body) if method == 'POST'
        return not_allowed('GET') unless method == 'GET'

        get(path, params(query))
      rescue Explorer::NotFound
        ['404 Not Found', 'text/plain', "not found\n", {}]
      rescue Registry::Expired, Explorer::Unreadable => e
        [e.is_a?(Registry::Expired) ? '410 Gone' : '422 Unprocessable Content', 'application/json', JSON.generate(error: e.message), NO_STORE]
      rescue Explorer::BadRequest, ArgumentError, EncodingError => e
        ['400 Bad Request', 'application/json', JSON.generate(error: e.message), NO_STORE]
      rescue StandardError => e
        ['500 Internal Server Error', 'application/json', JSON.generate(error: e.message), NO_STORE]
      end

      def get(path, params)
        @viewed_at = Process.clock_gettime(Process::CLOCK_MONOTONIC) if %w[/frame.png /state.json].include?(path) && !params['run']
        case path
        when '/' then html(@pages[:app])
        when '/live' then html(@page)
        when '/island.json' then island
        when '/direct.json' then json(live: !@run_dir.nil? && Archive.locked?(@run_dir), run: @run_dir && File.basename(@run_dir), latest: @explorer&.latest)
        when '/machines.json' then json(machines)
        when '/story.json' then json(Story.for(dir_of(only(params, %w[run])['run'])))
        when '/census.json' then json(explorer.census(dir_of(only(params, %w[run])['run'])))
        when '/laps.json' then json(explorer.laps)
        when '/frame.png' then ['200 OK', 'image/png', params['run'] ? explorer.frame_png(params['run']) : @follower.frame_png, NO_STORE]
        when '/state.json' then json(params['run'] ? explorer.state(params['run']) : @feed.call)
        when '/runs' then html(@pages[:runs])
        when '/runs.json' then json(explorer.runs)
        when '/atlas' then html(@pages[:atlas])
        when '/atlas.json' then json(explorer.atlas)
        when '/compare.json' then json(explorer.compare(*only(params, %w[a b], required: %w[a b]).values_at('a', 'b')))
        when *INSIGHTS.keys then json(insight(INSIGHTS[path], only(params, %w[run])['run']))
        when '/header.json' then json(header(only(params, %w[run])['run']))
        when '/control' then json(control(only(params, %w[run speed pause seek], required: %w[run])))
        when %r{\A/screens/(\d{1,3}-\d{1,3})\.png\z} then screen(::Regexp.last_match(1), only(params, %w[run])['run'])
        when '/star', '/notes' then not_allowed('POST')
        when %r{\A/run/([^/]+)\z}
          explorer.open(segment(::Regexp.last_match(1)))
          html(@page)
        when %r{\A/compare/([^/]+)/([^/]+)\z}
          [::Regexp.last_match(1), ::Regexp.last_match(2)].each { |id| run_dir(segment(id)) }
          html(@pages[:compare])
        else ['404 Not Found', 'text/plain', "not found\n", {}]
        end
      end

      def post(path, query, headers, body)
        return not_allowed('GET') unless %w[/star /notes].include?(path)
        return ['403 Forbidden', 'text/plain', "cross-origin request refused\n", {}] unless same_origin?(headers)

        run = only(params(query), %w[run], required: %w[run])['run']
        return json(explorer.star(run, only(params(body), %w[why], required: %w[why])['why'])) if path == '/star'

        json(explorer.save_notes(run, only(params(body), %w[text], required: %w[text])['text']))
      end

      def control(params)
        speed = params['speed']
        pause = params['pause']
        seek = params['seek']
        raise Explorer::BadRequest, 'give speed, pause or seek' unless speed || pause || seek
        raise Explorer::BadRequest, 'speed must be 1, 4 or 16' unless speed.nil? || Registry::SPEEDS.map(&:to_s).include?(speed)
        raise Explorer::BadRequest, 'pause must be 0 or 1' unless pause.nil? || %w[0 1].include?(pause)
        raise Explorer::BadRequest, 'seek must be a frame number' unless seek.nil? || seek.match?(/\A\d{1,9}\z/)

        explorer.control(params['run'], speed: speed&.to_i, paused: pause && pause == '1', seek: seek&.to_i)
      end

      def island
        value = explorer.island
        value.key?(:building) ? ['202 Accepted', 'application/json', JSON.generate(value), NO_STORE] : json(value)
      end

      def machines
        @machines.list.map { |row| row.except(:dir).merge(open: row[:dir] && @explorer&.notes_run(row[:dir])) }
      end

      def insight(kind, run)
        return explorer.insight(run, kind) if run
        raise Explorer::NotFound, 'no live run' unless @run_dir

        Feed.insight(kind, @run_dir, @follower)
      end

      def screen(place, run)
        path = File.join(dir_of(run), 'screens', "#{place}.png")
        raise Explorer::NotFound, 'no screenshot' unless File.file?(path) && !File.symlink?(path)

        ['200 OK', 'image/png', File.binread(path), SHORT_CACHE]
      end

      def dir_of(run) = run ? run_dir(run) : (@run_dir || raise(Explorer::NotFound, 'no live run'))

      def header(run)
        return explorer.header(run) if run
        raise Explorer::NotFound, 'no live run' unless @run_dir

        Explorer.header(@run_dir, notes_run: @explorer&.notes_run(@run_dir))
      end

      def params(query)
        pairs = URI.decode_www_form(query)
        raise Explorer::BadRequest, 'repeated parameter' unless pairs.map(&:first).uniq.size == pairs.size

        pairs.to_h.each_value { |value| raise Explorer::BadRequest, 'invalid encoding' unless value.valid_encoding? }
      end

      def only(params, allowed, required: [])
        raise Explorer::BadRequest, "unknown parameter #{(params.keys - allowed).first.inspect}" unless (params.keys - allowed).empty?
        raise Explorer::BadRequest, "missing parameter #{(required - params.keys).first}" unless (required - params.keys).empty?

        params
      end

      def segment(text)
        decoded = URI.decode_www_form_component(text)
        raise Explorer::NotFound, 'no such run' unless decoded.valid_encoding?

        decoded
      end

      def explorer = @explorer || raise(Explorer::NotFound, 'no runs root')

      def run_dir(id) = explorer.resolve(id)

      def same_origin?(headers)
        host = headers['host'].to_s
        name, port = host.match(/\A(\[[0-9a-fA-F:.]+\]|[^:\[\]]+):(\d{1,5})\z/)&.captures
        return false unless name && port.to_i == @listener.local_address.ip_port && trusted_name?(name.delete('[]'))

        origin = headers['origin']
        origin.nil? || origin == "http://#{host}"
      end

      def trusted_name?(name)
        return true if name == @host
        return true if (LOOPBACK + WILDCARD).include?(@host) && LOOPBACK.include?(name)

        WILDCARD.include?(@host) && ip_literal?(name)
      end

      def ip_literal?(name)
        IPAddr.new(name) && true
      rescue IPAddr::Error
        false
      end

      def html(page) = ['200 OK', 'text/html; charset=utf-8', page, {}]

      def json(value) = ['200 OK', 'application/json', JSON.generate(value), NO_STORE]

      def not_allowed(allow) = ['405 Method Not Allowed', 'text/plain', "method not allowed\n", { 'Allow' => allow }]

      LOOPBACK = %w[127.0.0.1 localhost ::1].freeze
      WILDCARD = %w[0.0.0.0 ::].freeze
      COMMON = { 'X-Content-Type-Options' => 'nosniff' }.freeze
      HTML = { 'Content-Security-Policy' => "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; " \
                                           "img-src 'self' blob:; frame-ancestors 'none'" }.freeze
      SHORT_CACHE = { 'Cache-Control' => 'max-age=30' }.freeze
      NO_STORE = { 'Cache-Control' => 'no-store' }.freeze
    end
  end
end
