# frozen_string_literal: true

# Checks IGDB QuickStatements batches before they're run, and writes a copy of
# each batch without the statements that fail.
#
# - Developer (P178) statements: the subject must be a video game, the value an
#   organization or a human, and the IGDB game's name must match one of the
#   subject's English or multilingual labels or aliases. The IGDB game is the
#   one in the statement's IGDB game ID (S5794) reference. Names are compared
#   without case, accents, punctuation, spaces or trademark symbols, "&" counts
#   as "and", and the Roman numerals II to IX count as 2 to 9. "I" and "X"
#   don't, since "I" is also a word and "Mega Man X" isn't "Mega Man 10".
# - IGDB company ID (P9650) statements: the subject must be an organization or
#   a human.
#
# "Is a video game" etc. means one of the item's instance of (P31) values is
# that class or a subclass of it. If one developer statement for a game fails,
# all of that game's developer statements are dropped, so no game gets a
# partial list.
#
# The IGDB game names come from the developed_games in igdb_companies.json,
# which covers every game a batch from igdb_developers_quickstatements.rb uses.
#
# Usage:
#   ruby igdb_batch_check.rb data/wd-igdb-types.tsv data/wd-igdb-names.tsv igdb_companies.json BATCH.qs.tsv...
#
# Writes:
# - data/igdb-batch-check.tsv: every check that failed.
# - BATCH.checked.qs.tsv, next to each batch: the statements that passed.

require 'json'
require 'set'
require_relative 'sparql_tsv'

types_path, names_path, companies_path, *batch_paths = ARGV
if batch_paths.empty?
  abort "Usage: ruby #{File.basename(__FILE__)} data/wd-igdb-types.tsv data/wd-igdb-names.tsv igdb_companies.json BATCH.qs.tsv..."
end

ROMAN_NUMERALS = %w[ii iii iv v vi vii viii ix].each_with_index.to_h { |numeral, i| [numeral, (i + 2).to_s] }.freeze

def game_key(name)
  name.delete('™®©').unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').downcase.gsub('&', ' and ')
      .scan(/[\p{L}\p{N}]+/).map { |word| ROMAN_NUMERALS.fetch(word, word) }.join
end

types = Hash.new { |h, k| h[k] = Set.new }
kinds = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(types_path).each do |row|
  item = qid_from(row['item'])
  next if item.nil?

  types[item] << qid_from(row['type'])
  kinds[item] << :game unless row['game'].to_s.empty?
  kinds[item] << :company unless row['org'].to_s.empty? && row['human'].to_s.empty?
end

wd_names = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(names_path).each do |row|
  item = qid_from(row['item'])
  wd_names[item] << literal_from(row['name']) if item
end

igdb_names = {}
JSON.parse(File.read(companies_path)).each do |company|
  abort "#{companies_path} has no developed_games. Dump it again with igdb_company_dumper.rb." unless company.key?('developed_games')

  igdb_names.merge!(company['developed_games'])
end

def p31_list(types, item)
  types[item].empty? ? '-' : types[item].to_a.join(' ')
end

problems = []
batch_paths.each do |path|
  lines = File.readlines(path, chomp: true).reject(&:empty?)
  failed_subjects = Set.new
  failed_lines = Set.new

  lines.each_with_index do |line, index|
    subject, property, value, *reference = line.split("\t")
    failures = []
    case property
    when 'P178'
      failures << [subject, 'game is not a video game', p31_list(types, subject)] unless kinds[subject].include?(:game)
      failures << [value, 'developer is not an organization or human', p31_list(types, value)] unless kinds[value].include?(:company)
      slug = reference.each_slice(2).to_h['S5794']&.delete('"')
      igdb_name = igdb_names[slug]
      if igdb_name.nil?
        failures << [subject, 'IGDB game not in igdb_companies.json', slug.to_s]
      elsif wd_names[subject].none? { |name| game_key(name) == game_key(igdb_name) }
        failures << [subject, 'name mismatch', "#{igdb_name} | #{wd_names[subject].first(3).join(' / ')}"]
      end
    when 'P9650'
      failures << [subject, 'item is not an organization or human', p31_list(types, subject)] unless kinds[subject].include?(:company)
    end
    next if failures.empty?

    property == 'P178' ? failed_subjects << subject : failed_lines << index
    failures.each { |item, reason, detail| problems << [File.basename(path), subject, property, value.delete('"'), item, reason, detail] }
  end

  passed = lines.each_with_index.reject do |line, index|
    failed_lines.include?(index) || (line.split("\t")[1] == 'P178' && failed_subjects.include?(line.split("\t")[0]))
  end.map(&:first)
  checked_path = path.sub(/\.qs\.tsv\z/, '') + '.checked.qs.tsv'
  File.write(checked_path, passed.join("\n") + "\n")
  puts "#{path}: #{passed.size} of #{lines.size} statements passed, in #{checked_path}."
end

File.write(
  File.join(__dir__, 'data', 'igdb-batch-check.tsv'),
  ([tsv_row(%w[batch subject property value item reason detail])] + problems.map { |r| tsv_row(r) }).join("\n") + "\n"
)

puts "#{problems.size} failed checks in data/igdb-batch-check.tsv:"
problems.group_by { |r| [r[0], r[5]] }.each do |(batch, reason), rows|
  puts "  #{batch}: #{rows.size} #{reason} (#{rows.map { |r| r[4] }.uniq.size} items)"
  next if reason.include?('IGDB game') || reason.include?('name')

  rows.flat_map { |r| r[6].split }.tally.sort_by { |_, n| -n }.first(6).each { |t, n| puts "    #{n} #{t}" }
end
