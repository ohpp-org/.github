require 'yaml'
require 'rexml/document'
require 'uri'

PROFILE = 'profile/README.md'
BUG = '.github/ISSUE_TEMPLATE/bug.yml'
CONFIG = '.github/ISSUE_TEMPLATE/config.yml'
DISCUSS = 'https://github.com/orgs/ohpp-org/discussions'
PRIVATE = 'https://github.com/ohpp-org/.github/blob/main/SECURITY.md'
RAW = 'https://raw.githubusercontent.com/ohpp-org/.github/main/'

def check(condition, reason, line = 1)
  abort "#{@path}:#{line}: #{reason}" unless condition
end

def line_of(fragment)
  @text.lines.index { |line| line.include?(fragment) }.to_i + 1
end

def routes(links, expected)
  expected.each do |purpose, destination|
    matches = links.select { |label, _| purpose.match?(label) }
    check(!matches.empty?, "missing link for #{purpose.source}")
    matches.each do |label, url|
      check(url == destination, "#{label} must lead to #{destination}", line_of(label) + (@path == CONFIG ? 1 : 0))
    end
  end
end

def issue_template
  data = YAML.safe_load(@text)
  if @path == CONFIG
    contacts = data.fetch('contact_links').map { |item| item.values_at('name', 'url') }
    routes(contacts, /questions?|discussion|conversation/i => DISCUSS,
                     /vulnerabilit|private|security/i => PRIVATE)
    return
  end

  body = data.fetch('body')
  check(body.is_a?(Array) && !body.empty?, 'expected nonempty bug form')
  guidance, inputs = body.partition { |item| item['type'] == 'markdown' }
  notice = guidance.map { |item| item.dig('attributes', 'value') }.join(" ")
  check(notice.match?(/\breport is public\b/i) && notice.match?(/\bkeep details private\b/i) &&
        notice.include?('Security → Report a vulnerability'),
        'expected public warning and private vulnerability reporting instructions', line_of('body:'))
  # Keep private reporting as plain text. Only the public help link belongs here.
  help = "[OHPP Discussions](#{DISCUSS})"
  check(notice.include?(help) && !notice.sub(help, '').match?(/[\[\]<>]/),
        'expected only the public Discussions link in bug guidance', line_of('body:'))
  ids = inputs.map { |item| item['id'] }
  check(ids.all? { |id| id.is_a?(String) && !id.strip.empty? } && ids.uniq == ids,
        'expected unique input IDs', line_of('body:'))
  %w[steps result].each do |id|
    field = inputs.find { |item| item['id'] == id }
    check(field && field['type'] == 'textarea' && field.dig('validations', 'required') == true,
          "expected required #{id} textarea", line_of("id: #{id}"))
  end
end

def profile(links)
  routes(links, /discussion|conversation|questions/i => DISCUSS,
                /security|vulnerabilit|private report/i => PRIVATE,
                /how OHPP works|public guide|OHPP guide|^guide$/i => 'https://itsrobbie.github.io/open-human-participation-protocol/',
                /specification/i => 'https://github.com/itsrobbie/open-human-participation-protocol/blob/main/docs/04-specification/README.md')

  {'source' => ['srcset', 'dark'], 'img' => ['src', 'light']}.each do |tag, (attribute, theme)|
    elements = @text.scan(/<#{tag}\b[^>]*>/i)
    check(elements.size == 1, "expected one #{tag} in profile picture")
    element = elements.first
    urls = element.scan(/\s#{attribute}\s*=\s*["']([^"']+)["']/i).flatten
    check(urls == ["#{RAW}profile/wordmark-#{theme}.svg"], "incorrect #{theme} wordmark", line_of("<#{tag}"))
    if tag == 'source'
      check(element.match?(/media=["']\(prefers-color-scheme:\s*dark\)["']/), 'expected dark theme', line_of('<source'))
    end
  end
end

def reference_key(label)
  label.downcase(:fold).gsub(/[[:space:]]+/, ' ').strip
end

def markdown(files)
  links = []
  references = {}
  @text.scan(/^ {0,3}\[([^\]]+)\]:[ \t]*(?:\r?\n[ \t]*)?<?([^\s>]+)>?/) do |label, target|
    key = reference_key(label)
    check(!references.key?(key), "duplicate reference #{label}", line_of("[#{label}]:"))
    references[key] = target
  end
  @text.scan(/(!?)\[([^\]]+)\]\[([^\]]*)\]/) do |image, label, key|
    key = reference_key(key.empty? ? label : key)
    check(references.key?(key), "missing reference #{key}", line_of(label))
    links << [label, references[key]] if image.empty?
  end
  urls = references.values
  @text.scan(/(!?)\[([^\]]*)\]\(\s*(?:<([^>]+)>|([^\s)]*))(?:\s+["'][^"']*["'])?\)/) do |image, label, angled, plain|
    url = angled || plain
    links << [label, url] if image.empty?
    urls << url
  end
  urls.each do |url|
    next if url.match?(%r{\A(?:[a-z][\w+.-]*:|//|#)}i)

    path = URI::DEFAULT_PARSER.unescape(url.split(/[?#]/).first.to_s)
    target = File.expand_path(path, File.dirname(@path))
    check(!path.empty? && files.any? { |file| file == target || file.start_with?(target + '/') },
          "missing local target #{url}", line_of(url))
  end
  profile(links) if @path == PROFILE
end

tracked = `git ls-files -z`.split("\0")
abort 'cannot list tracked files' unless $?.success? && !tracked.empty?
files = tracked.select { |path| File.file?(path) && !File.symlink?(path) }
targets = files.map { |file| File.expand_path(file) }
required = %w[README.md CONTRIBUTING.md SECURITY.md CODE_OF_CONDUCT.md
              .github/PULL_REQUEST_TEMPLATE.md profile/wordmark-dark.svg profile/wordmark-light.svg]
(required + [PROFILE, BUG, CONFIG] + tracked.grep(/\.md$/i)).uniq.each do |path|
  @path = path
  check(files.include?(path), 'missing tracked file')
  @text = File.read(path, encoding: 'UTF-8')
  check(@text.valid_encoding? && !@text.strip.empty?, 'expected nonempty UTF-8')
  @text.each_line.with_index(1) do |line, number|
    check(!line.match?(/^(<<<<<<<|=======|>>>>>>>)(\s|$)/), 'conflict marker', number)
  end
  case path
  when BUG, CONFIG then issue_template
  when /\.svg$/
    check(!@text.include?('<!DOCTYPE'), 'SVG document types are unsupported')
    root = REXML::Document.new(@text).root
    check(root && root.name == 'svg' && root.namespace == 'http://www.w3.org/2000/svg', 'expected SVG')
  else markdown(targets)
  end
rescue StandardError => error
  check(false, error.message.lines.first.strip, error.respond_to?(:line) ? error.line : 1)
end
puts 'Docs verification passed'
