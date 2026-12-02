# frozen_string_literal: true

# Generates a QuickStatements batch that adds developer (P178) statements to
# items with an IGDB game ID (P5794) and no developer, from the companies IGDB
# lists as the game's developers.
#
# A game is only edited when every one of its IGDB developers has an item with
# that IGDB company ID (P9650), so no game gets a partial list. Games with
# several IGDB IDs are skipped unless all of them list the same developers.
#
# Usage:
#   ruby igdb_developers_quickstatements.rb igdb_companies.json data/wd-igdb-company-ids.tsv data/wd-igdb-games-no-developer.tsv
#
# Writes:
# - data/igdb-developers.qs.tsv: the batch.
# - data/igdb-developers-skipped.tsv: games that weren't edited, with the reason.
# - data/igdb-developers-unmapped-companies.tsv: the IGDB companies with no
#   item that kept games out of the batch, most games first. These are the ones
#   worth matching next, in Mix'n'match or with
#   igdb_company_ids_quickstatements.rb.
#
# Each statement is referenced with stated in (P248) IGDB (Q20056333), the IGDB
# game ID, and retrieved (P813) set to the day igdb_companies.json was dumped:
#
#   Q123	P178	Q456	S248	Q20056333	S5794	"some-game"	S813	+2026-12-02T00:00:00Z/11

require 'json'
require 'set'
require_relative 'sparql_tsv'

companies_path, company_ids_path, games_path = ARGV
unless companies_path && company_ids_path && games_path
  abort "Usage: ruby #{File.basename(__FILE__)} igdb_companies.json data/wd-igdb-company-ids.tsv data/wd-igdb-games-no-developer.tsv"
end

retrieved = File.mtime(companies_path).utc.strftime('+%Y-%m-%dT00:00:00Z/11')

# IGDB: game slug => slugs of its developers.
company_names = {}
igdb_devs_by_game = Hash.new { |h, k| h[k] = Set.new }
JSON.parse(File.read(companies_path)).each do |company|
  company_names[company['slug']] = company['name']
  company['developed_slugs'].each { |game| igdb_devs_by_game[game] << company['slug'] }
end

# Wikidata: IGDB company ID => items. An ID on several items is ambiguous.
items_by_company = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(company_ids_path).each do |row|
  item = qid_from(row['item'])
  items_by_company[literal_from(row['igdb'])] << item if item
end

# Wikidata: game QID => its IGDB slugs.
slugs_by_game = Hash.new { |h, k| h[k] = Set.new }
read_sparql_tsv(games_path).each do |row|
  game = qid_from(row['game'])
  slugs_by_game[game] << literal_from(row['igdb']) if game
end

batch = []
skipped = []
unmapped_games = Hash.new { |h, k| h[k] = 0 }
edited_games = 0

slugs_by_game.sort_by { |game, _| game[1..].to_i }.each do |game, slugs|
  slugs = slugs.sort
  dev_sets = slugs.map { |slug| igdb_devs_by_game.fetch(slug, Set.new) }
  devs = dev_sets.reduce(Set.new, :|)

  if devs.empty?
    skipped << [game, slugs.join(' '), 'no developer on IGDB', '']
    next
  end
  if dev_sets.uniq.size > 1
    skipped << [game, slugs.join(' '), 'IGDB IDs list different developers', devs.sort.join(' ')]
    next
  end

  unmapped = devs.reject { |dev| items_by_company[dev].size == 1 }
  if unmapped.any?
    unmapped.each { |dev| unmapped_games[dev] += 1 }
    reasons = unmapped.sort.map { |dev| items_by_company[dev].empty? ? dev : "#{dev} (on #{items_by_company[dev].to_a.join(', ')})" }
    skipped << [game, slugs.join(' '), 'developer without a single item', reasons.join(' ')]
    next
  end

  # Two IGDB entries for one company map to the same item, so dedupe.
  dev_items = devs.map { |dev| items_by_company[dev].first }.uniq
  if dev_items.include?(game)
    skipped << [game, slugs.join(' '), 'developer is the game itself', devs.sort.join(' ')]
    next
  end

  edited_games += 1
  dev_items.each do |item|
    batch << [game, 'P178', item, 'S248', 'Q20056333', 'S5794', %("#{slugs.first}"), 'S813', retrieved]
  end
end

data_dir = File.join(__dir__, 'data')
File.write(File.join(data_dir, 'igdb-developers.qs.tsv'), batch.map { |r| tsv_row(r) }.join("\n") + "\n")
File.write(
  File.join(data_dir, 'igdb-developers-skipped.tsv'),
  ([tsv_row(%w[item igdb reason companies])] + skipped.map { |r| tsv_row(r) }).join("\n") + "\n"
)
unmapped_rows = unmapped_games.sort_by { |dev, n| [-n, dev] }.map do |dev, n|
  [dev, company_names[dev], n, "https://www.igdb.com/companies/#{dev}"]
end
File.write(
  File.join(data_dir, 'igdb-developers-unmapped-companies.tsv'),
  ([tsv_row(%w[igdb_company name games url])] + unmapped_rows.map { |r| tsv_row(r) }).join("\n") + "\n"
)

puts "#{slugs_by_game.size} games without a developer."
puts "#{batch.size} developer statements for #{edited_games} games in data/igdb-developers.qs.tsv."
puts "#{skipped.size} games skipped, in data/igdb-developers-skipped.tsv:"
skipped.group_by { |r| r[2] }.each { |reason, rs| puts "  #{rs.size} #{reason}" }
puts "#{unmapped_rows.size} IGDB companies without an item, in data/igdb-developers-unmapped-companies.tsv."
