# look-again-names.rb LOOK-AGAIN-FILE... -- WORKFLOW-FILE...
#
# The dep-review gate's second caller, dep-review-look-again.yaml, starts
# when a workflow it names finishes on one of Dependabot's branches. GitHub
# matches those names against the names of the repository's workflows and
# says nothing about a name that matches none: after a workflow is renamed
# the caller simply never starts again, and merges wait for the scheduled
# run as they did before it existed. This fails lint instead.
#
# The rules, and nothing else is checked. For every name in
# on.workflow_run.workflows of a look-again file:
#
#   1. It is a plain name: none of the characters GitHub reads as a
#      pattern there (* ? + ! [ ] \), since a pattern can also match the
#      gate's own workflows, whose runs would then start each other.
#   2. It is the name of one of the workflow files given: the `name:` of
#      the file, or its path where it has none, which is what GitHub calls
#      such a workflow.
#   3. That file is not one of the gate's two callers.
#   4. That file starts on pull_request. Only a pull request's run
#      finishes on a Dependabot branch; a workflow that is only called by
#      others (workflow_call) or only runs on the default branch never
#      does, and the caller would wait for it for good.
#
# A list that is missing, empty or not a sequence of names fails too.
#
# The workflow files are the caller's to choose: lint passes the tracked
# .yml and .yaml files directly in .github/workflows, the ones GitHub
# reads. Everything is read from the YAML syntax tree, never from the
# text and never as loaded values: a name is its scalar's text, with
# quotes and comments already gone, and `on` is a key, not YAML 1.1's
# boolean.
require "psych"

GATE_CALLERS = %w[dep-review.yaml dep-review.yml dep-review-look-again.yaml dep-review-look-again.yml].freeze
PATTERN = /[*?+!\[\]\\]/

$failed = false

def err(file, message)
  puts "::error file=#{file}::#{message}"
  $failed = true
end

# The root mapping of a file's first document, or nil with an error.
def root(file)
  doc = Psych.parse_file(file)
  node = doc && doc.root
  return node if node.is_a?(Psych::Nodes::Mapping)

  err(file, "is not a YAML mapping")
  nil
rescue Psych::SyntaxError, SystemCallError => e
  err(file, "cannot be read as YAML: #{e.message}")
  nil
end

# The value node under key in a mapping node, or nil.
def value(mapping, key)
  return nil unless mapping.is_a?(Psych::Nodes::Mapping)

  mapping.children.each_slice(2) do |k, v|
    return v if k.is_a?(Psych::Nodes::Scalar) && k.value == key
  end
  nil
end

# The events a workflow starts on, from the three forms `on:` takes: one
# name, a sequence of names, or a mapping keyed by name.
def events(on)
  case on
  when Psych::Nodes::Scalar then [on.value]
  when Psych::Nodes::Sequence then on.children.grep(Psych::Nodes::Scalar).map(&:value)
  when Psych::Nodes::Mapping then on.children.each_slice(2).map { |k, _| k.value if k.is_a?(Psych::Nodes::Scalar) }.compact
  else []
  end
end

split = ARGV.index("--")
abort "usage: look-again-names.rb LOOK-AGAIN-FILE... -- WORKFLOW-FILE..." unless split
again, files = ARGV[0...split], ARGV[(split + 1)..]

# name => the workflow files that have it
named = Hash.new { |h, k| h[k] = [] }
files.each do |file|
  next unless (r = root(file))

  name = value(r, "name")
  name = name.is_a?(Psych::Nodes::Scalar) && !name.value.empty? ? name.value : file
  named[name] << { file: file, events: events(value(r, "on")) }
end

again.each do |file|
  next unless (r = root(file))

  list = value(value(value(r, "on"), "workflow_run"), "workflows")
  names = list.is_a?(Psych::Nodes::Sequence) ? list.children : []
  if names.empty? || !names.all? { |n| n.is_a?(Psych::Nodes::Scalar) }
    err(file, "on.workflow_run.workflows is not a list of workflow names")
    next
  end
  names.map(&:value).each do |name|
    if name =~ PATTERN
      err(file, "waits for #{name.inspect}, which GitHub reads as a pattern: name each workflow in full")
      next
    end
    found = named[name]
    if found.empty?
      err(file, "waits for a workflow named #{name.inspect}, and no workflow of this repository has that name")
      next
    end
    found.each do |w|
      if GATE_CALLERS.include?(File.basename(w[:file]))
        err(file, "waits for #{name.inspect}, which is the gate's own workflow #{w[:file]}: their runs would start each other")
      elsif !w[:events].include?("pull_request")
        err(file, "waits for #{name.inspect}, and #{w[:file]} does not start on pull_request, so no run of it finishes on a Dependabot branch")
      end
    end
  end
end

exit($failed ? 1 : 0)
