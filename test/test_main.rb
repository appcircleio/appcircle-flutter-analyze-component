# frozen_string_literal: true

# ─── Coverage (must start before loading main.rb) ─────────────────────────────
unless defined?(Coverage) && Coverage.running?
  require 'coverage'
  Coverage.start
end

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'open3'
require 'fileutils'
require 'tmpdir'

MAIN_RB      = File.expand_path('../main.rb', __dir__)
PROJECT_ROOT = File.dirname(MAIN_RB)

require MAIN_RB

# ─── Custom Formatter ─────────────────────────────────────────────────────────
class ReadableFormatter < RSpec::Core::Formatters::BaseFormatter
  RSpec::Core::Formatters.register(
    self,
    :example_group_started,
    :example_group_finished,
    :example_passed,
    :example_failed,
    :example_pending,
    :dump_summary
  )

  PASS  = "\e[32;1m[ PASS ]\e[0m"
  FAIL  = "\e[31;1m[ FAIL ]\e[0m"
  ERROR = "\e[31;1m[ERROR ]\e[0m"
  SKIP  = "\e[33;1m[ SKIP ]\e[0m"

  DIVIDER     = "\e[90m#{'─' * 72}\e[0m"
  DIVIDER_FAT = "\e[90m#{'═' * 72}\e[0m"

  def initialize(output)
    super
    @depth    = 0
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

  # Top-level describe groups cycle through distinct colors
  GROUP_COLORS = [
    "\e[34;1m",  # bold blue
    "\e[35;1m",  # bold magenta
    "\e[36;1m",  # bold cyan
    "\e[33;1m",  # bold yellow
  ].freeze

  def example_group_started(notification)
    group = notification.group
    if group.parent_groups.size <= 1
      output.puts if @depth.zero?
      color = GROUP_COLORS[@depth % GROUP_COLORS.size]
      output.puts "  #{color}#{group.description}\e[0m"
    else
      output.puts "    #{'  ' * (@depth - 1)}\e[90m▸ \e[0m\e[37m#{group.description}\e[0m"
    end
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1 if @depth > 0
  end

  def example_passed(notification)
    @counts[:passed] += 1
    print_example(PASS, notification.example)
  end

  def example_failed(notification)
    @counts[:failed] += 1
    ex    = notification.example
    exc   = ex.execution_result.exception
    badge = exc.is_a?(RSpec::Expectations::ExpectationNotMetError) ? FAIL : ERROR
    print_example(badge, ex)
    @failures << notification
  end

  def example_pending(notification)
    @counts[:pending] += 1
    ex = notification.example
    output.puts "    #{'  ' * [0, @depth - 1].max}#{SKIP}  #{ex.description}"
  end

  def dump_summary(notification)
    output.puts
    output.puts DIVIDER_FAT

    unless @failures.empty?
      output.puts "\n  \e[1;31mFailures:\e[0m\n"
      @failures.each_with_index do |n, i|
        ex  = n.example
        exc = ex.execution_result.exception
        output.puts "  \e[1m#{i + 1}) #{ex.full_description}\e[0m"
        exc.message.lines.first(6).each do |line|
          output.puts "     \e[31m#{line.rstrip}\e[0m"
        end
        output.puts "     \e[90m# #{ex.location}\e[0m"
        output.puts
      end
      output.puts DIVIDER
    end

    t   = notification.examples.size
    p   = @counts[:passed]
    f   = @counts[:failed]
    s   = @counts[:pending]
    sec = format('%.3fs', notification.duration)

    parts = ["\e[32m#{p} passed\e[0m"]
    parts << "\e[31m#{f} failed\e[0m"  if f > 0
    parts << "\e[33m#{s} pending\e[0m" if s > 0

    overall = f.zero? ? "\e[32;1m✔  All #{t} tests passed\e[0m" : "\e[31;1m✖  #{f} of #{t} tests failed\e[0m"
    output.puts "\n  #{overall}"
    output.puts "  #{parts.join('  |  ')}  \e[90m(#{sec})\e[0m"
    output.puts DIVIDER_FAT
  end

  private

  def print_example(badge, example)
    indent = '  ' * [0, @depth - 1].max
    time   = format('%.3fs', example.execution_result.run_time)
    output.puts "    #{indent}#{badge}  #{example.description}  \e[90m(#{time})\e[0m"
  end
end

# ─── Helpers ──────────────────────────────────────────────────────────────────

# Every ENV key main.rb reads. Subprocess tests unset all of them by default so
# the ambient shell environment can never leak into a "missing variable" test.
MAIN_ENV_KEYS = %w[
  AC_FLUTTER_PROJECT_DIR
  AC_FLUTTER_ANALYZE_EXTRA_ARGS
].freeze

# Creates a fake `flutter` inside `<base>/bin` that records its arguments to
# `<base>/toolchain.log` and never runs the real Flutter SDK.
# Returns { bin:, log: }.
def build_fake_toolchain(base)
  bin = File.join(base, 'bin')
  log = File.join(base, 'toolchain.log')
  FileUtils.mkdir_p(bin)

  write_executable(File.join(bin, 'flutter'), <<~SH)
    #!/bin/sh
    echo "flutter $*" >> "#{log}"
    echo "fake flutter $*"
  SH

  { bin: bin, log: log }
end

def write_executable(path, content)
  File.write(path, content)
  File.chmod(0o755, path)
end

# Run main.rb in a subprocess with the given ENV hash.
# Unset keys by passing nil as value (Open3 removes nil-valued keys from the
# child environment). PATH is restricted to the fake toolchain plus the minimal
# system dirs needed for `sh` / `cd`, so the real Flutter SDK is never reachable.
def run_main(env, fake_bin:)
  clean_env = MAIN_ENV_KEYS.to_h { |k| [k, nil] }
  clean_env['PATH'] = "#{fake_bin}:/usr/bin:/bin"
  Open3.capture3(clean_env.merge(env), "ruby #{MAIN_RB}")
end

def commands_in(stdout)
  stdout.lines.grep(/^@@\[command\] /).map { |l| l.sub('@@[command] ', '').chomp }
end

# ─── Tests ────────────────────────────────────────────────────────────────────

RSpec.describe 'loading main.rb' do
  it 'defines the step helpers without executing the step' do
    expect(respond_to?(:get_env_variable, true)).to be(true)
    expect(respond_to?(:run_command, true)).to be(true)
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#get_env_variable' do
  around do |example|
    old = ENV['_TEST_VAR']
    example.run
    if old.nil?
      ENV.delete('_TEST_VAR')
    else
      ENV['_TEST_VAR'] = old
    end
  end

  it 'returns the value when the key is set' do
    ENV['_TEST_VAR'] = 'hello'
    expect(get_env_variable('_TEST_VAR')).to eq('hello')
  end

  it 'returns nil when the key is missing' do
    ENV.delete('_TEST_VAR')
    expect(get_env_variable('_TEST_VAR')).to be_nil
  end

  it 'returns nil when the value is an empty string' do
    ENV['_TEST_VAR'] = ''
    expect(get_env_variable('_TEST_VAR')).to be_nil
  end

  it 'lets callers fall back to a default with ||' do
    ENV.delete('_TEST_VAR')
    expect(get_env_variable('_TEST_VAR') || '').to eq('')
  end

  it 'lets callers abort on a missing required variable' do
    ENV.delete('_TEST_VAR')
    allow($stderr).to receive(:write)
    expect { get_env_variable('_TEST_VAR') || abort('Missing _TEST_VAR.') }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(1) }
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#run_command' do
  context 'happy path' do
    it 'does not raise for a zero-exit command' do
      allow($stdout).to receive(:puts)
      expect { run_command('true') }.not_to raise_error
    end

    it 'echoes the command with the @@[command] prefix' do
      expect { run_command('true') }.to output(/@@\[command\] true/).to_stdout
    end

    it 'streams the command stdout' do
      expect { run_command('echo captured_output') }.to output(/captured_output/).to_stdout
    end
  end

  context 'empty / nil input' do
    it 'raises with context when the command is nil' do
      expect { run_command(nil) }.to raise_error(RuntimeError, /must not be nil or empty/)
    end

    it 'raises with context when the command is an empty string' do
      expect { run_command('') }.to raise_error(RuntimeError, /must not be nil or empty/)
    end

    it 'raises with context when the command is only whitespace' do
      expect { run_command('   ') }.to raise_error(RuntimeError, /must not be nil or empty/)
    end

    it 'does not spawn anything for an invalid command' do
      expect(Open3).not_to receive(:popen3)
      expect { run_command(nil) }.to raise_error(RuntimeError)
    end
  end

  context 'error branch – command exits non-zero' do
    before { allow($stdout).to receive(:puts) }

    it 'raises a RuntimeError' do
      expect { run_command('false') }.to raise_error(RuntimeError)
    end

    it 'carries the command stderr in the error message' do
      expect { run_command('sh -c "echo err_output >&2; exit 1"') }
        .to raise_error(RuntimeError, /err_output/)
    end

    it 'prints the command stderr before raising' do
      expect($stdout).to receive(:puts).with(/err_output/)
      expect { run_command('sh -c "echo err_output >&2; exit 1"') }.to raise_error(RuntimeError)
    end
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe 'ENV validation' do
  let(:tmpdir)    { Dir.mktmpdir('ac_flutter_analyze_env_test') }
  let(:toolchain) { build_fake_toolchain(tmpdir) }

  after { FileUtils.rm_rf(tmpdir) }

  shared_examples 'a failing validation' do |expected_pattern|
    it "exits non-zero and stderr matches #{expected_pattern.inspect}" do
      _out, err, status = run_main(env, fake_bin: toolchain[:bin])
      expect(status.exitstatus).to eq(1)
      expect(err).to match(expected_pattern)
    end

    it 'does not invoke flutter' do
      run_main(env, fake_bin: toolchain[:bin])
      expect(File).not_to exist(toolchain[:log])
    end
  end

  context 'AC_FLUTTER_PROJECT_DIR is missing' do
    let(:env) { { 'AC_FLUTTER_PROJECT_DIR' => nil } }
    include_examples 'a failing validation', /Missing Flutter project directory/
  end

  context 'AC_FLUTTER_PROJECT_DIR is empty string' do
    let(:env) { { 'AC_FLUTTER_PROJECT_DIR' => '' } }
    include_examples 'a failing validation', /Missing Flutter project directory/
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe 'composed command (fake toolchain)' do
  let(:tmpdir)    { Dir.mktmpdir('ac_flutter_analyze_cmd_test') }
  let(:toolchain) { build_fake_toolchain(tmpdir) }
  let(:project)   { FileUtils.mkdir_p(File.join(tmpdir, 'project')).first }
  let(:base_env)  { { 'AC_FLUTTER_PROJECT_DIR' => project } }

  after { FileUtils.rm_rf(tmpdir) }

  it 'runs `flutter analyze` in the project dir and exits 0' do
    out, err, status = run_main(base_env, fake_bin: toolchain[:bin])
    expect(status.exitstatus).to eq(0), "stderr: #{err}"
    expect(commands_in(out)).to eq(["cd #{project} && flutter analyze "])
  end

  it 'invokes only the fake flutter executable' do
    run_main(base_env, fake_bin: toolchain[:bin])
    expect(File.read(toolchain[:log]).lines.map(&:chomp)).to eq(['flutter analyze'])
  end

  it 'treats an empty AC_FLUTTER_ANALYZE_EXTRA_ARGS like an unset one' do
    out, = run_main(base_env.merge('AC_FLUTTER_ANALYZE_EXTRA_ARGS' => ''), fake_bin: toolchain[:bin])
    expect(commands_in(out)).to eq(["cd #{project} && flutter analyze "])
  end

  it 'appends AC_FLUTTER_ANALYZE_EXTRA_ARGS to the command' do
    out, = run_main(base_env.merge('AC_FLUTTER_ANALYZE_EXTRA_ARGS' => '--no-fatal-infos --write=out.txt'),
                    fake_bin: toolchain[:bin])
    expect(commands_in(out)).to eq(["cd #{project} && flutter analyze --no-fatal-infos --write=out.txt"])
    expect(File.read(toolchain[:log]).lines.map(&:chomp)).to eq(['flutter analyze --no-fatal-infos --write=out.txt'])
  end

  context 'when flutter analyze fails' do
    it 'exits non-zero and surfaces the failure' do
      write_executable(File.join(toolchain[:bin], 'flutter'), <<~SH)
        #!/bin/sh
        echo "analyze found issues" >&2
        exit 1
      SH
      out, err, status = run_main(base_env, fake_bin: toolchain[:bin])
      expect(status.exitstatus).to eq(1)
      expect(out + err).to include('analyze found issues')
    end
  end
end

# ─── Coverage Report ──────────────────────────────────────────────────────────
def print_coverage_report
  return unless defined?(Coverage) && Coverage.running?

  result = begin
    Coverage.result(stop: false, clear: false)
  rescue ArgumentError
    Coverage.result
  end

  main_path = result.keys.find { |p| p&.end_with?('main.rb') }
  return puts("\nCoverage: main.rb not found in results") unless main_path

  data      = result[main_path]
  lines     = data.each_with_index.reject { |c, _| c.nil? }
  total     = lines.size
  covered   = lines.count { |c, _| c.to_i > 0 }
  pct       = total.positive? ? (covered * 100.0 / total).round(1) : 100.0
  uncovered = lines.select { |c, _| c.to_i == 0 }.map { |_, i| i + 1 }

  color = pct == 100 ? "\e[32;1m" : pct >= 80 ? "\e[33m" : "\e[31m"
  bar_filled = (pct / 5).round
  bar = "\e[32m" + '█' * bar_filled + "\e[90m" + '░' * (20 - bar_filled) + "\e[0m"

  puts "\n\e[90m#{'═' * 72}\e[0m"
  puts '  Coverage Report'
  puts "\e[90m#{'─' * 72}\e[0m"
  puts "  main.rb  #{bar}  #{color}#{pct}%\e[0m  (#{covered}/#{total} lines)"
  if uncovered.any? && uncovered.size <= 20
    puts "  Uncovered lines: \e[90m#{uncovered.join(', ')}\e[0m"
  elsif uncovered.any?
    puts "  Uncovered lines: \e[90m#{uncovered.first(15).join(', ')} … (+#{uncovered.size - 15} more)\e[0m"
  end
  puts "  \e[90m(in-process coverage only; the guarded main flow is exercised via subprocess tests)\e[0m"
  puts "\e[90m#{'═' * 72}\e[0m"
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color        = true
    config.order        = :defined
  end

  exit_code = RSpec::Core::Runner.run(['--order', 'defined'])
  print_coverage_report
  exit exit_code
end
