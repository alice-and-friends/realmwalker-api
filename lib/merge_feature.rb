# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'set'

# Merges a finished branch into main in both repos, pushes, restarts the dev servers and cleans up.
# Prints a few lines. The rest is in ~/code/review/merge-feature/logs. Run it with bin/merge-feature.
class MergeFeature
  Stop = Class.new(StandardError)
  Repo = Struct.new(:name, :folder, :commit, :worktrees, :changed, keyword_init: true)

  FOLDERS = { 'API' => 'realmwalker-api', 'client' => 'realmwalker' }.freeze
  LONG_LIVED = %w[main development staging production turnbased turnbased-take2].freeze
  LEFT_TO_DO = {
    %r{\Adb/migrate/} => 'bin/rails db:migrate',
    /\AGemfile\.lock\z/ => 'bundle install',
    /\Apackage-lock\.json\z/ => 'npm install',
    %r{\Alib/seeds/[^/]+\.csv\z} => 'rake content:preview, then rake content:apply',
  }.freeze
  API_TEST_PARTS = 4
  QUIET_SECONDS = 10

  def initialize(branch, root:, state:, output: $stdout, check_only: false)
    @branch = branch
    @root = root
    @state = state
    @output = output
    @check_only = check_only
    @logs = File.join(state, 'logs')
    @stamp = "#{Time.now.strftime('%Y%m%d-%H%M%S')}-#{branch.tr('/', '-')}" # rubocop:disable Rails/TimeZone
  end

  # True when everything went well. Safe to run again after a stop: it carries on from there.
  def call
    FileUtils.mkdir_p(@logs)
    locked { merge_feature }
    true
  rescue Stop => e
    say "Stopped: #{e.message}"
    say "Log: #{log_file}"
    false
  end

  private

  def merge_feature
    raise Stop, "#{@branch} is a long-lived branch" if LONG_LIVED.include?(@branch)

    repos = FOLDERS.filter_map { |name, folder| find_branch(name, File.join(@root, folder)) }
    raise Stop, "No branch #{@branch} in either repo" if repos.empty?

    waiting = repos.reject { |repo| merged?(repo) }
    waiting.each { |repo| check(repo) }
    test(waiting)
    return say("Ready to merge: #{describe(waiting)}") if @check_only

    merge(waiting)
    left_to_do(waiting) # Before the restart, which can fail because of it
    servers = repos.map { |repo| restart_server(repo.name, repo.worktrees) }
    say "Servers: #{servers.join('; ')}"
    repos.each { |repo| clean_up(repo) }
  end

  def find_branch(name, folder)
    return unless git?(folder, 'show-ref', '--verify', '--quiet', "refs/heads/#{@branch}")

    git(folder, 'fetch', '-q', 'origin', 'main')
    commit = sha(folder, "refs/heads/#{@branch}")
    Repo.new(name: name, folder: folder, commit: commit, worktrees: worktrees(folder),
             changed: git(folder, 'diff', '--name-only', '-z', "main...#{commit}").split("\0"),)
  end

  def worktrees(folder)
    git(folder, 'worktree', 'list', '--porcelain').split("\n\n").map(&:lines).map { |lines| lines.map(&:chomp) }
                                                  .select { |lines| lines.include?("branch refs/heads/#{@branch}") }
                                                  .map { |lines| lines.first.delete_prefix('worktree ') }
  end

  def merged?(repo)
    ancestor?(repo.folder, repo.commit, 'refs/heads/main') && ancestor?(repo.folder, repo.commit, 'refs/remotes/origin/main')
  end

  # Everything that can be known before the tests, so that a problem costs seconds and not minutes.
  def check(repo)
    check_main(repo)
    unless ancestor?(repo.folder, 'refs/heads/main', repo.commit)
      raise Stop, "#{repo.name}: #{@branch} doesn't contain the latest main. Merge main into it first"
    end

    dirty = repo.worktrees.reject { |worktree| clean?(worktree) }
    raise Stop, "#{repo.name}: uncommitted changes in #{dirty.join(', ')}" if dirty.any?

    check_files_in_main(repo)
  end

  def check_main(repo)
    current = git(repo.folder, 'branch', '--show-current').strip
    raise Stop, "#{repo.folder} is on #{current.empty? ? 'no branch' : current}, not on main" unless current == 'main'
    return if sha(repo.folder, 'refs/heads/main') == sha(repo.folder, 'refs/remotes/origin/main')

    raise Stop, "#{repo.name}: main isn't the same as origin/main"
  end

  # Git overwrites ignored files without asking, so added files are checked separately.
  def check_files_in_main(repo)
    uncommitted = git(repo.folder, 'diff', '--name-only', '-z', 'HEAD').split("\0") & repo.changed
    added = git(repo.folder, 'diff', '--name-only', '-z', '--no-renames', '--diff-filter=A', 'main', repo.commit).split("\0")
    in_the_way = uncommitted | added.select { |file| there?(File.join(repo.folder, file)) }
    return if in_the_way.empty?

    raise Stop, "#{repo.name}: #{@branch} changes files that are uncommitted in #{repo.folder}: #{in_the_way.join(', ')}"
  end

  def there?(path)
    File.exist?(path) || File.symlink?(path)
  end

  def test(repos)
    passed = File.exist?(passed_file) ? File.readlines(passed_file, chomp: true) : []
    known, new = repos.partition { |repo| passed.include?("#{repo.name} #{repo.commit}") }
    problems = new.map { |repo| Thread.new { test_problem(repo) } }.filter_map(&:value)
    raise Stop, problems.join("\n") if problems.any?

    say "Tests passed: #{describe(new)}" if new.any?
    say "Tests had already passed: #{describe(known)}" if known.any?
  end

  def test_problem(repo)
    run_suite(repo, repo.commit)
    File.write(passed_file, "#{repo.name} #{repo.commit}\n", mode: 'a')
    nil
  rescue StandardError => e
    e.message
  end

  # Pushes first: if someone else pushed in the meantime, GitHub says no and nothing has changed here.
  def merge(repos)
    return if repos.empty?

    wait_for_battle
    repos.each do |repo|
      git(repo.folder, 'fetch', '-q', 'origin', 'main')
      raise Stop, "#{repo.name}: #{@branch} moved during the tests" if sha(repo.folder, "refs/heads/#{@branch}") != repo.commit

      check(repo)
    end
    repos.each do |repo| # rubocop:disable Style/CombinableLoops -- Both are checked before either is merged
      git(repo.folder, 'push', '-q', 'origin', "#{repo.commit}:refs/heads/main")
      git(repo.folder, 'merge', '-q', '--ff-only', repo.commit)
      say "Merged and pushed: #{describe([repo])}"
    end
  end

  # Merging changes the code that the dev server runs, so not in the middle of someone's turn.
  def wait_for_battle
    30.times do
      return if seconds_since_last_round > QUIET_SECONDS

      pause
    end
    raise Stop, 'Someone is in a battle. Run this again in a while, the tests are remembered'
  end

  def pause
    sleep 2
  end

  def seconds_since_last_round
    query = "select coalesce(extract(epoch from now() at time zone 'utc' - max(created_at)), 1000000)::int from battle_rounds"
    Integer(run(@root, 'psql', '-d', 'realmwalker', '-Atc', query).strip)
  end

  def restart_server(name, folders)
    DevServers.new(root: @root, state: @state).restart(name, folders)
  end

  def clean_up(repo)
    repo.worktrees.each do |worktree|
      reason = clean?(worktree) ? used_by(worktree) : 'uncommitted changes'
      return say("Kept #{worktree} and its branch: #{reason}") if reason

      git(repo.folder, 'worktree', 'remove', worktree)
    end
    git(repo.folder, 'branch', '-d', @branch)
    say "Removed from #{repo.name}: #{[*repo.worktrees, "branch #{@branch}"].join(', ')}"
  rescue Stop => e
    say "Kept branch #{@branch} in #{repo.name}: #{e.message}"
  end

  def used_by(folder)
    output, = Open3.capture2('lsof', '-nP', '-Fpcn', err: File::NULL)
    raise Stop, "couldn't check which programs use #{folder}" if output.empty?

    folder = File.realpath(folder)
    pid = command = nil
    users = Set.new
    output.each_line(chomp: true) do |line|
      case line[0]
      when 'p' then pid = line[1..]
      when 'c' then command = line[1..]
      when 'n' then users << [command, pid] if line[1..] == folder || line[1..].start_with?("#{folder}/")
      end
    end
    users = users.reject { |name, id| name == 'git' && file_watcher?(id) }
    "in use by #{users.map { |name, id| "#{name} (#{id})" }.join(', ')}" if users.any?
  end

  # Git's own watcher only reads, and stops by itself when the folder is gone.
  def file_watcher?(pid)
    Open3.capture2('ps', '-o', 'command=', '-p', pid).first.include?('fsmonitor--daemon')
  end

  def left_to_do(repos)
    changed = repos.flat_map(&:changed)
    steps = LEFT_TO_DO.select { |pattern, _| changed.any? { |file| file.match?(pattern) } }.values
    say "Left to do: #{steps.join('; ')}" if steps.any?
  end

  # Tests exactly this commit, in a folder of its own.
  def run_suite(repo, commit)
    folder = File.join(@state, "test-#{repo.name}")
    git(repo.folder, 'worktree', 'remove', '--force', folder) if File.exist?(folder)
    git(repo.folder, 'worktree', 'add', '-q', '--detach', folder, commit)
    repo.name == 'API' ? test_api(repo, folder) : test_client(repo, folder)
  ensure
    FileUtils.rm_f(File.join(folder, 'node_modules')) # The link, not what it points to
    git(repo.folder, 'worktree', 'remove', '--force', folder) if File.exist?(folder)
  end

  def test_api(repo, folder)
    key = File.join(repo.folder, 'config/master.key')
    FileUtils.ln_s(key, File.join(folder, 'config/master.key')) if File.exist?(key)
    files = Dir.glob('test/**/*_test.rb', base: folder).sort_by { |file| -File.size(File.join(folder, file)) }
    parts = files.each_with_index.group_by { |_, index| index % API_TEST_PARTS }.values.map { |part| part.map(&:first) }
    results = parts.each_with_index.map { |part, index| Thread.new { test_api_part(folder, part, index) } }.map(&:value)
    raise Stop, results.compact.join("\n") if results.any?
  end

  def test_api_part(folder, files, index)
    database = "merge_feature_test_#{index}"
    environment = { 'RAILS_ENV' => 'test', 'REDIS_URL' => 'redis://localhost:6379/13',
                    'DATABASE_URL' => "postgis://#{ENV.fetch('USER', nil)}@localhost/#{database}", }
    script = "dropdb --if-exists #{database} && createdb #{database} && bin/rails db:schema:load && bin/rails test \"$@\""
    suite("API-#{index + 1}", folder, environment, 'zsh', '-c', script, 'tests', *files)
    nil
  rescue Stop => e
    e.message
  ensure
    run(@root, 'dropdb', '--if-exists', database)
  end

  def test_client(repo, folder)
    FileUtils.ln_s(File.join(repo.folder, 'node_modules'), File.join(folder, 'node_modules'))
    suite('client', folder, {}, 'zsh', '-c', "#{DevServers::NODE} && npx ng test --watch=false --browsers=ChromeHeadless")
  end

  def suite(name, folder, environment, *command)
    log = File.join(@logs, "#{@stamp}-#{name}-tests.log")
    return if system(environment, *command, chdir: folder, in: File::NULL, out: log, err: %i[child out])

    lines = File.readlines(log, chomp: true).map { |line| line.scrub.gsub(/\e\[[\d;]*[A-Za-z]/, '') }
    start = lines.index { |line| line.match?(/^(Failure|Error):|FAILED$|^Error: /) }
    excerpt = start ? lines[start, 15] : lines.last(10)
    raise Stop, "#{name} tests failed, see #{log}\n#{excerpt.join("\n")}"
  end

  def describe(repos)
    repos.map { |repo| "#{repo.name} #{repo.commit[0, 7]}" }.join(', ')
  end

  def locked
    File.open(File.join(@state, 'lock'), File::RDWR | File::CREAT) do |file|
      raise Stop, 'Another merge is running' unless file.flock(File::LOCK_EX | File::LOCK_NB)

      yield
    end
  end

  def clean?(worktree)
    git(worktree, 'status', '--porcelain').empty?
  end

  def ancestor?(folder, older, newer)
    git?(folder, 'merge-base', '--is-ancestor', older, newer)
  end

  def sha(folder, name)
    git(folder, 'rev-parse', '--verify', name).strip
  end

  def git?(folder, *arguments)
    Open3.capture2e('git', '-C', folder, *arguments).last.success?
  end

  def git(folder, *arguments)
    run(folder, 'git', *arguments)
  end

  def run(folder, *command)
    output, errors, status = Open3.capture3(*command, chdir: folder)
    File.write(log_file, "#{folder}$ #{command.join(' ')}\n#{output}#{errors}", mode: 'a')
    raise Stop, "#{command.join(' ')}: #{errors.strip}" unless status.success?

    output
  end

  def log_file
    File.join(@logs, "#{@stamp}.log")
  end

  def passed_file
    File.join(@state, 'passed')
  end

  def say(text)
    File.write(log_file, "#{text}\n", mode: 'a')
    @output.puts text
  end

  # The dev servers: the API on 3000 and 3001 with Sidekiq, and the client on 8100. Found by port and folder,
  # not by pid files, so it doesn't matter who started them.
  class DevServers
    NODE = 'source ~/.nvm/nvm.sh && nvm use 22 > /dev/null'
    PORTS = { 'API' => [3000, 3001], 'client' => [8100] }.freeze
    ADDRESSES = { 'API' => ['https://localhost:3001/api/v1/users/me', '401'], # Up, but not logged in
                  'client' => ['https://localhost:8100/main.js', '200'], }.freeze
    CLIENT = "#{NODE} && exec npx ng serve --configuration development --port 8100 " \
             '--ssl-cert localhost+3.pem --ssl-key localhost+3-key.pem'
    # Settings that a test run may have left in the terminal
    ENVIRONMENT = %w[RAILS_ENV DATABASE_URL REDIS_URL PGOPTIONS PORT].to_h { |name| [name, nil] }.freeze # rubocop:disable Rails/IndexWith

    def initialize(root:, state:)
      @root = root
      @state = state
    end

    # Leaves a server alone if it shows another branch, because Alice may be trying that one.
    def restart(name, own_folders)
      own = [main(name), *own_folders]
      running = listeners(name)
      other = running.values - own
      return "#{name} left alone, it runs from #{other.uniq.join(', ')}" if other.any?

      pids = running.keys
      pids += sidekiq_processes.select { |_, folder| own.include?(folder) }.keys if name == 'API'
      stop(pids)
      start(name)
    end

    private

    def main(name)
      File.join(@root, FOLDERS.fetch(name))
    end

    def listeners(name)
      ports = PORTS.fetch(name).map { |port| "-iTCP:#{port}" }
      with_folders(`lsof -tnP #{ports.join(' ')} -sTCP:LISTEN`)
    end

    def sidekiq_processes
      with_folders(`pgrep -f '^sidekiq [0-9]'`)
    end

    def with_folders(pids)
      pids.split.uniq.to_h { |pid| [pid.to_i, `lsof -a -p #{pid} -d cwd -Fn`[/^n(.*)/, 1]] }
    end

    def stop(pids)
      pids.each { |pid| signal('TERM', pid) }
      80.times do
        return if pids.none? { |pid| signal(0, pid) }

        sleep 0.5
      end
      raise Stop, "The old servers didn't stop: #{pids.select { |pid| signal(0, pid) }.join(', ')}"
    end

    def signal(name, pid)
      Process.kill(name, pid)
    rescue Errno::ESRCH
      nil
    end

    def start(name)
      if name == 'API'
        launch(name, 'api', 'bundle', 'exec', 'rails', 'server')
        sidekiq = launch(name, 'sidekiq', 'bundle', 'exec', 'sidekiq')
      else
        launch(name, 'client', 'zsh', '-c', CLIENT)
      end
      wait_until_up(name)
      raise Stop, "Sidekiq didn't start, see #{@state}/sidekiq.log" if sidekiq&.join(0)

      name == 'API' ? 'API and Sidekiq restarted on main' : 'client restarted on main'
    end

    def launch(name, log, *command)
      pid = Process.spawn(ENVIRONMENT, *command, chdir: main(name), pgroup: true, in: File::NULL,
                                                 out: File.join(@state, "#{log}.log"), err: %i[child out],)
      Process.detach(pid)
    end

    def wait_until_up(name)
      address, expected = ADDRESSES.fetch(name)
      answer = nil
      90.times do
        answer = `curl -skm 5 -o /dev/null -w '%{http_code}' #{address}`
        return if answer == expected

        sleep 1
      end
      raise Stop, "#{name} answers #{answer} instead of #{expected}, see #{@state}"
    end
  end
end
