# frozen_string_literal: true

# Generates a QuickStatements batch that adds IGDB company IDs (P9650) to video
# game developers on Wikidata, by comparing games' developers on Wikidata and
# IGDB.
#
# A game "votes" for a pair when it has exactly one developer on Wikidata and
# exactly one on IGDB. A pair goes in the batch when:
# - at least MIN_VOTES games vote for it,
# - at least MIN_SHARE of the games that vote for the Wikidata developer vote
#   for this IGDB company, and at least MIN_SHARE of the games that vote for
#   the IGDB company vote for this developer. A few strays are usually ports or
#   mistakes; more mean the developer is split across several IGDB companies
#   (Konami and its studios) or the other way around.
# - the developer has no IGDB company ID yet, and no other item has the slug,
# - the IGDB company's name matches one of the developer's labels or aliases,
#   in any language. Names are compared without case, accents, punctuation,
#   spaces or legal suffixes like "Inc." and "Ltd.", and without "Games" or
#   "Studio" at the end ("Sukeban" matches "Sukeban Games", but "Games
#   Incubator" doesn't match "Incubator Games"). Failing that, they're
#   compared without words like "Entertainment" and "Digital" too. A match like
#   that only goes in the review file, since it also matches a parent company
#   with its subsidiary ("Konami Digital Entertainment").
#
# Usage:
#   ruby igdb_company_ids_quickstatements.rb igdb_companies.json data/wd-igdb-game-developers-all.tsv data/wd-igdb-developer-names.tsv
#
# Writes:
# - data/igdb-company-ids.qs.tsv: the batch.
# - data/igdb-company-ids-review.tsv: pairs that didn't pass, with the reason.

require 'json'
require 'set'
require_relative 'sparql_tsv'

MIN_VOTES = 2
MIN_SHARE = 0.9

LEGAL_WORDS = %w[
  the inc incorporated llc llp lp ltd limited co corp corporation company
  gmbh ug ag sa sas sarl srl spa sl kk pty plc ab oy bv nv
].to_set.freeze
STUDIO_WORDS = %w[games game studio studios].to_set.freeze
LOOSE_WORDS = (STUDIO_WORDS + %w[
  entertainment interactive software productions production digital media team
]).to_set.freeze

# "Ripknot Systems, Inc." => "ripknotsystems". Dots are dropped first, so
# "S.p.A." is one word. Also drops the words in drop, anywhere or, with
# trailing, only at the end. Never drops every word.
def name_key(name, drop: Set.new, trailing: false)
  words = name.unicode_normalize(:nfkd).gsub(/\p{Mn}/, '').downcase.gsub('&', ' and ').delete('.')
              .scan(/[\p{L}\p{N}]+/).reject { |w| LEGAL_WORDS.include?(w) }
  kept =
    if trailing
      words.dup.tap { |ws| ws.pop while ws.size > 1 && drop.include?(ws.last) }
    else
      words.reject { |w| drop.include?(w) }
    end
  (kept.any? ? kept : words).join
end

# :exact (only legal suffixes differ), :studio (also "Games" or "Studio" at
# the end), :loose (also LOOSE_WORDS anywhere) or nil.
def name_match(igdb_name, wd_names)
  return nil if igdb_name.nil?

  levels = {
    exact: { drop: Set.new },
    studio: { drop: STUDIO_WORDS, trailing: true },
    loose: { drop: LOOSE_WORDS }
  }
  levels.each do |level, options|
    key = name_key(igdb_name, **options)
    return level if wd_names.any? { |n| name_key(n, **options) == key }
  end
  nil
end

companies_path, wd_path, names_path = ARGV
unless companies_path && wd_path && names_path
  abort "Usage: ruby #{File.basename(__FILE__)} igdb_companies.json data/wd-igdb-game-developers-all.tsv data/wd-igdb-developer-names.tsv"
end

retrieved = File.mtime(companies_path).utc.strftime('+%Y-%m-%dT00:00:00Z/11')

# IGDB: game slug => slugs of its developers.
companies = JSON.parse(File.read(companies_path))
company_names = {}
igdb_devs_by_game = Hash.new { |h, k| h[k] = Set.new }
companies.each do |company|
  company_names[company['slug']] = company['name']
  company['developed_slugs'].each { |game| igdb_devs_by_game[game] << company['slug'] }
end

# Wikidata: game QID => its IGDB slugs and developer QIDs, and developer QID =>
# its IGDB company IDs.
wd_igdb_by_game = Hash.new { |h, k| h[k] = Set.new }
wd_devs_by_game = Hash.new { |h, k| h[k] = Set.new }
wd_company_ids = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(wd_path).each do |row|
  game = qid_from(row['game'])
  dev = qid_from(row['dev'])
  next if game.nil?

  wd_igdb_by_game[game] << literal_from(row['igdb'])
  # "Unknown value" developers come back as blank nodes and have no QID.
  next if dev.nil?

  wd_devs_by_game[game] << dev
  wd_company_ids[dev] << literal_from(row['devIgdb']) unless row['devIgdb'].to_s.empty?
end
wd_names = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(names_path).each do |row|
  dev = qid_from(row['dev'])
  wd_names[dev] << literal_from(row['name']) if dev
end

items_by_company_id = Hash.new { |h, k| h[k] = Set.new }
wd_company_ids.each { |dev, ids| ids.each { |id| items_by_company_id[id] << dev } }

# Votes, as [dev QID, company slug] => game QIDs.
votes = Hash.new { |h, k| h[k] = [] }
wd_devs_by_game.each do |game, devs|
  next unless devs.size == 1

  igdb_devs = wd_igdb_by_game[game].map { |slug| igdb_devs_by_game.fetch(slug, Set.new) }.reduce(Set.new, :|)
  next unless igdb_devs.size == 1

  votes[[devs.first, igdb_devs.first]] << game
end

votes_by_dev = Hash.new { |h, k| h[k] = {} }
votes_by_company = Hash.new { |h, k| h[k] = {} }
votes.each do |(dev, company), games|
  votes_by_dev[dev][company] = games.size
  votes_by_company[company][dev] = games.size
end

batch = []
review = []
# Developers and companies that are paired already, on Wikidata or in the
# batch. Their other votes are strays, which aren't worth reviewing.
settled_devs = Set.new
settled_companies = Set.new
votes.sort_by { |(dev, company), games| [-games.size, dev, company] }.each do |(dev, company), games|
  existing = wd_company_ids[dev]
  # Pairs Wikidata already has are confirmations, not news.
  if existing.include?(company)
    settled_devs << dev
    settled_companies << company
    next
  end

  other_companies = votes_by_dev[dev].reject { |c, _| c == company }
  other_devs = votes_by_company[company].reject { |d, _| d == dev }
  reason =
    if existing.any? then "developer already has #{existing.to_a.join(', ')}"
    elsif items_by_company_id[company].any? then "slug already on #{items_by_company_id[company].to_a.join(', ')}"
    elsif games.size < MIN_SHARE * votes_by_dev[dev].values.sum then "developer's games also point to #{other_companies.map { |c, n| "#{c} (#{n})" }.join(', ')}"
    elsif games.size < MIN_SHARE * votes_by_company[company].values.sum then "company's games also point to #{other_devs.map { |d, n| "#{d} (#{n})" }.join(', ')}"
    elsif games.size < MIN_VOTES then "only #{games.size} game"
    end
  match = name_match(company_names[company], wd_names[dev])
  reason ||= 'name mismatch' if match.nil?
  reason ||= 'loose name match' if match == :loose
  review_row = [dev, company, company_names[company], wd_names[dev].first(3).join(' / '), match, games.size, reason, games.first(5).join(' ')]

  if reason
    review << review_row
  else
    batch << [dev, 'P9650', %("#{company}"), 'S248', 'Q20056333', 'S813', retrieved]
    settled_devs << dev
    settled_companies << company
  end
end
review.reject! { |dev, company, *| settled_devs.include?(dev) || settled_companies.include?(company) }

data_dir = File.join(__dir__, 'data')
File.write(File.join(data_dir, 'igdb-company-ids.qs.tsv'), batch.map { |r| tsv_row(r) }.join("\n") + "\n")
File.write(
  File.join(data_dir, 'igdb-company-ids-review.tsv'),
  ([tsv_row(%w[item igdb_company igdb_name wikidata_names name_match votes reason example_games])] + review.map { |r| tsv_row(r) }).join("\n") + "\n"
)

single_dev_games = wd_devs_by_game.count { |_, devs| devs.size == 1 }
puts "#{wd_devs_by_game.size} games with a developer, #{single_dev_games} with exactly one."
puts "#{votes.values.sum(&:size)} of those have exactly one IGDB developer, voting for #{votes.size} pairs."
puts "#{batch.size} IGDB company IDs in data/igdb-company-ids.qs.tsv."
puts "#{review.size} rows in data/igdb-company-ids-review.tsv:"
review.group_by { |r| r[6].sub(/ (has|on|to|\d) .*/, ' \\1 ...') }.each { |k, rs| puts "  #{rs.size} #{k}" }
