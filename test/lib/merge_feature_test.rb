# frozen_string_literal: true

# Plain Minitest without Rails, so that it also runs alone in a second: ruby test/lib/merge_feature_test.rb
require 'minitest/autorun'
require 'open3'
require 'stringio'
require 'tmpdir'
require_relative '../../lib/merge_feature'

# rubocop:disable Rails/RefuteMethods
class MergeFeatureTest < Minitest::Test
  parallelize_me! # Mostly waiting for git

  # Real git repositories, but no real test suites, battles or servers.
  class Script < MergeFeature
    attr_accessor :failing, :battle_age, :during_tests, :broken_server
    attr_reader :tested, :restarted

    def run_suite(repo, _commit)
      (@tested ||= []) << repo.name
      during_tests&.call
      raise MergeFeature::Stop, "#{repo.name} tests failed" if failing == repo.name
    end

    def seconds_since_last_round
      battle_age || 1000
    end

    def pause; end

    def restart_server(name, _folders)
      raise MergeFeature::Stop, "#{name} answers 500" if broken_server

      (@restarted ||= []) << name
      "#{name} restarted"
    end
  end

  def setup
    @root = File.realpath(Dir.mktmpdir)
    @state = File.join(@root, 'state')
    [api, client].each do |folder|
      git @root, 'init', '-q', '--bare', "#{folder}.git"
      git @root, 'init', '-q', folder
      git folder, 'checkout', '-q', '-b', 'main'
      git folder, 'config', 'user.email', 'test@example.com'
      git folder, 'config', 'user.name', 'Test'
      git folder, 'remote', 'add', 'origin', "#{folder}.git"
      File.write(File.join(folder, '.gitignore'), "worktrees\nignored.txt\n")
      commit folder, 'monsters.csv', 'Rat'
      git folder, 'push', '-q', '-u', 'origin', 'main'
    end
  end

  def teardown
    FileUtils.rm_rf(@root)
  end

  def test_merges_pushes_restarts_and_cleans_up_both_repos
    worktrees = [api, client].map { |folder| feature(folder) }
    commits = [api, client].map { |folder| sha(folder, 'feature') }

    assert merge, @output
    assert_equal(commits, [api, client].map { |folder| sha(folder, 'main') })
    assert_equal(commits, [api, client].map { |folder| sha("#{folder}.git", 'main') })
    assert_equal %w[API client], @script.tested.sort
    assert_equal %w[API client], @script.restarted
    worktrees.each { |worktree| refute_path_exists worktree }
    [api, client].each { |folder| refute branch?(folder) }
    assert_operator @output.lines.size, :<=, 8, @output
  end

  def test_a_branch_in_one_repo_leaves_the_other_alone
    feature(client)

    assert merge, @output
    assert_equal ['client'], @script.tested
    assert_equal ['client'], @script.restarted
  end

  def test_an_unknown_branch_stops
    refute merge
    assert_match(/No branch feature/, @output)
  end

  def test_long_lived_branches_are_refused
    git api, 'branch', 'staging'

    refute merge('staging')
    refute merge('main')
    assert branch?(api, 'staging')
  end

  def test_failing_tests_in_one_repo_merge_nothing
    [api, client].each { |folder| feature(folder) }

    assert_nothing_merged { merge { |script| script.failing = 'client' } }
    assert_match(/client tests failed/, @output)
  end

  def test_a_commit_that_passed_is_not_tested_again
    feature(api)
    assert merge(check_only: true), @output
    refute_equal sha(api, 'main'), sha(api, 'feature')

    assert merge, @output
    assert_nil @script.tested
  end

  def test_a_new_commit_is_tested_again
    worktree = feature(api)
    merge(check_only: true)
    commit worktree, 'new.txt', 'new'

    assert merge, @output
    assert_equal ['API'], @script.tested
  end

  def test_a_failed_run_is_not_remembered_as_passed
    feature(api)
    merge { |script| script.failing = 'API' }

    assert merge, @output
    assert_equal ['API'], @script.tested
  end

  def test_stops_when_main_has_unpushed_commits
    commit api, 'local.txt', 'local'
    feature(api)

    assert_nothing_merged { merge }
    assert_match(%r{main isn't the same as origin/main}, @output)
  end

  def test_stops_when_the_branch_lacks_the_latest_main
    feature(api)
    commit api, 'other.txt', 'other'
    git api, 'push', '-q', 'origin', 'main'

    assert_nothing_merged { merge }
    assert_match(/doesn't contain the latest main/, @output)
  end

  def test_stops_when_main_moves_during_the_tests
    [api, client].each { |folder| feature(folder) }
    other = File.join(@root, 'other')
    git @root, 'clone', '-q', '-b', 'main', "#{client}.git", other
    git other, 'config', 'user.email', 'test@example.com'
    git other, 'config', 'user.name', 'Test'
    moved = false
    move = lambda do
      next if moved

      moved = true
      commit other, 'other.txt', 'other'
      git other, 'push', '-q', 'origin', 'main'
    end
    before = sha(api, 'main')

    refute(merge { |script| script.during_tests = move })
    assert_equal [before, before], [sha(api, 'main'), sha("#{api}.git", 'main')]
    refute_equal sha(client, 'feature'), sha("#{client}.git", 'main')
  end

  def test_merges_only_the_commit_that_was_tested
    worktree = feature(api)
    tested = sha(api, 'feature')

    refute(merge { |script| script.during_tests = -> { commit worktree, 'late.txt', 'late' } })
    assert_match(/moved during the tests/, @output)
    refute_equal tested, sha(api, 'main')
  end

  def test_uncommitted_files_in_main_that_the_branch_leaves_alone_are_kept
    feature(api)
    File.write(File.join(api, 'monsters.csv'), 'Rat of doom')

    assert merge, @output
    assert_equal 'Rat of doom', File.read(File.join(api, 'monsters.csv'))
  end

  def test_uncommitted_files_that_the_branch_changes_stop_before_the_tests
    worktree = feature(api)
    commit worktree, 'monsters.csv', 'Snake'
    File.write(File.join(api, 'monsters.csv'), 'Rat of doom')

    assert_nothing_merged { merge }
    assert_match(/monsters\.csv/, @output)
    assert_nil @script.tested
    assert_equal 'Rat of doom', File.read(File.join(api, 'monsters.csv'))
  end

  def test_an_ignored_file_that_the_branch_adds_is_not_overwritten
    worktree = feature(api)
    File.write(File.join(worktree, 'ignored.txt'), 'from the branch')
    git worktree, 'add', '-f', 'ignored.txt'
    git worktree, 'commit', '-q', '-m', 'Ignored'
    File.write(File.join(api, 'ignored.txt'), 'mine')

    assert_nothing_merged { merge }
    assert_equal 'mine', File.read(File.join(api, 'ignored.txt'))
  end

  def test_uncommitted_changes_on_the_branch_stop_the_merge
    worktree = feature(api)
    File.write(File.join(worktree, 'forgotten.txt'), 'forgotten')

    assert_nothing_merged { merge }
    assert_match(/uncommitted changes/, @output)
    assert_path_exists File.join(worktree, 'forgotten.txt')
  end

  def test_stops_during_a_battle
    feature(api)

    assert_nothing_merged { merge { |script| script.battle_age = 2 } }
    assert_match(/battle/, @output)
  end

  def test_a_worktree_in_use_is_kept_and_named
    worktree = feature(api)
    pid = Process.spawn('sleep', '30', chdir: worktree)

    assert merge, @output
    assert_path_exists worktree
    assert branch?(api)
    assert_match(/Kept.*sleep/, @output)
  ensure
    Process.kill('TERM', pid)
    Process.wait(pid)
  end

  # The Claude app starts one in every worktree it shows. It stops by itself when the folder is gone.
  def test_a_git_file_watcher_does_not_count_as_use
    worktree = feature(api)
    git worktree, 'fsmonitor--daemon', 'start'

    assert merge, @output
    refute_path_exists worktree
    refute branch?(api)
  ensure
    Open3.capture2e('git', '-C', worktree, 'fsmonitor--daemon', 'stop') if File.exist?(worktree)
  end

  def test_running_again_after_the_merge_finishes_the_clean_up
    worktree = feature(api)
    pid = Process.spawn('sleep', '30', chdir: worktree)
    merge
    Process.kill('TERM', pid)
    Process.wait(pid)

    assert merge, @output
    assert_nil @script.tested
    refute_path_exists worktree
    refute branch?(api)
  end

  def test_says_what_is_left_to_do
    worktree = feature(api)
    FileUtils.mkdir_p(File.join(worktree, 'db/migrate'))
    commit worktree, 'db/migrate/1_new.rb', 'new'

    assert merge, @output
    assert_match(/Left to do: .*db:migrate/, @output)
  end

  def test_says_what_is_left_to_do_when_that_keeps_the_server_from_starting
    worktree = feature(api)
    FileUtils.mkdir_p(File.join(worktree, 'db/migrate'))
    commit worktree, 'db/migrate/1_new.rb', 'new'

    refute(merge { |script| script.broken_server = true })
    assert_match(/Left to do: .*db:migrate/, @output)
  end

  def test_two_merges_never_run_at_once
    feature(api)
    FileUtils.mkdir_p(@state)
    File.open(File.join(@state, 'lock'), 'w') do |lock|
      lock.flock(File::LOCK_EX)

      assert_nothing_merged { merge }
      assert_match(/Another merge/, @output)
    end
  end

  # Only the choice of what to stop. Starting and stopping is tried for real.
  class Servers < MergeFeature::DevServers
    attr_accessor :running, :sidekiqs
    attr_reader :stopped, :started

    def listeners(name)
      running.fetch(name, {})
    end

    def sidekiq_processes
      sidekiqs || {}
    end

    def stop(pids)
      @stopped = pids
    end

    def start(name)
      @started = name
    end
  end

  def test_servers_on_main_or_the_merged_branch_are_restarted
    [api, '/worktrees/feature'].each do |folder|
      servers = Servers.new(root: @root, state: @state)
      servers.running = { 'API' => { 11 => folder } }
      servers.sidekiqs = { 12 => api, 13 => '/worktrees/other' }
      servers.restart('API', ['/worktrees/feature'])

      assert_equal [11, 12], servers.stopped
      assert_equal 'API', servers.started
    end
  end

  def test_a_server_that_shows_another_branch_is_left_alone
    servers = Servers.new(root: @root, state: @state)
    servers.running = { 'client' => { 11 => '/worktrees/other' } }
    message = servers.restart('client', ['/worktrees/feature'])

    assert_nil servers.stopped
    assert_nil servers.started
    assert_match(%r{/worktrees/other}, message)
  end

  private

  def api
    File.join(@root, 'realmwalker-api')
  end

  def client
    File.join(@root, 'realmwalker')
  end

  def merge(branch = 'feature', check_only: false)
    output = StringIO.new
    @script = Script.new(branch, root: @root, state: @state, output: output, check_only: check_only)
    yield @script if block_given?
    result = @script.call
    @output = output.string
    result
  end

  def assert_nothing_merged
    before = [api, client].flat_map { |folder| [sha(folder, 'main'), sha("#{folder}.git", 'main')] }
    refute yield
    after = [api, client].flat_map { |folder| [sha(folder, 'main'), sha("#{folder}.git", 'main')] }
    assert_equal before, after
  end

  def feature(folder)
    worktree = File.join(folder, 'worktrees', 'feature')
    git folder, 'worktree', 'add', '-q', '-b', 'feature', worktree
    commit worktree, 'feature.txt', 'feature'
    worktree
  end

  def commit(folder, file, content)
    File.write(File.join(folder, file), content)
    git folder, 'add', '.'
    git folder, 'commit', '-q', '-m', "Change #{file}"
  end

  def sha(folder, branch)
    git(folder, 'rev-parse', branch).strip
  end

  def branch?(folder, branch = 'feature')
    !git(folder, 'branch', '--list', branch).empty?
  end

  def git(folder, *arguments)
    output, status = Open3.capture2e('git', '-C', folder, *arguments)
    raise output unless status.success?

    output
  end
end
# rubocop:enable Rails/RefuteMethods
