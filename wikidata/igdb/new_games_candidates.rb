# frozen_string_literal: true

##
# Lists released games that are on Steam and IGDB but not on Wikidata, as
# candidates for new Wikidata items, most-reviewed on Steam first.
#
# Nothing is edited. The inputs are files:
#
# 1. The IGDB dump, igdb_games.json (see igdb_dumper.rb).
# 2. wd-new-games-ids.tsv: the result of wd-new-games-ids.rq (every IGDB and
#    Steam ID on Wikidata, of any rank, on any item).
# 3. data/steam_store_details.jsonl: Steam's type, release, reviews,
#    developers and publishers for each candidate's Steam app, fetched with
#    steam_store_details_fetch.rb for the app IDs this script writes to
#    new-games-steam-ids-to-check.txt.
#
# USAGE:
#
#   ruby new_games_candidates.rb data/wd-new-games-ids.tsv [--min-reviews N] [out-dir]
#
# An IGDB game is a candidate when:
# - it's a main game (game_type 0) with a first release date that has passed,
#   and its status isn't alpha, beta, cancelled or rumored,
# - it links to exactly one Steam app, and no other IGDB game links to that
#   app (shared apps usually mean editions, bundles or DLC),
# - no Wikidata item has its IGDB ID or the Steam app ID, of any rank.
#
# Then, from Steam:
# - Steam returns the app, it's visible, and its type is game (not DLC,
#   software, a demo, etc.),
# - it isn't "coming soon", and its Steam release date has passed,
# - it has at least --min-reviews reviews (default 200), as a stand-in for
#   notability. Early access games are kept, and flagged.
# - its Steam name only has Latin letters (see latin_name?),
# - neither its Steam nor its IGDB name has the word "beta" or "playtest".
#
# Writes to out-dir (default: data/):
# - new-games-candidates.tsv: the candidates, most Steam reviews first.
#   name_match is "no" when Steam's name doesn't match IGDB's (see
#   names_match?), which is worth a look before creating an item.
# - new-games-skipped.tsv: games that passed the IGDB and Wikidata checks but
#   not the Steam ones, and why.
# - new-games-steam-ids-to-check.txt: candidate Steam app IDs that aren't in
#   the Steam cache yet, for steam_store_details_fetch.rb.

require 'json'
require 'set'
require 'time'
require_relative './game_names.rb'
require_relative './sparql_tsv.rb'
require_relative './steam_store_details.rb'

DEFAULT_MIN_REVIEWS = 200

# IGDB external_games.external_game_source and websites.type for Steam (both
# copied into `category` by igdb_dumper.rb).
EXTERNAL_STEAM = 1
WEBSITE_STEAM = 13

# IGDB game_status values that mean the game isn't out.
UNRELEASED_STATUSES = {
  2 => 'alpha',
  3 => 'beta',
  6 => 'cancelled',
  7 => 'rumored'
}.freeze
EARLY_ACCESS_STATUS = 4

# Steam apps for test builds, e.g. "The SKIES - BETA" or "Foo Playtest".
TEST_BUILD_NAME = /\b(?:beta|playtest)\b/i

STEAM_TYPES = {
  0 => 'game', 1 => 'demo', 2 => 'mod', 3 => 'movie', 4 => 'DLC', 5 => 'guide',
  6 => 'software', 7 => 'video', 8 => 'series', 9 => 'episode', 10 => 'hardware',
  11 => 'music', 12 => 'beta', 13 => 'tool', 14 => 'advertising'
}.freeze

def steam_id_from_url(url)
  url.to_s[%r{\Ahttps?://store\.steampowered\.com/app/(\d+)}i, 1]
end

# @return [Array<String>] every distinct Steam app ID an IGDB game links to.
def steam_ids(game)
  ids = []
  game['external_games'].each do |ext|
    next unless ext['category'] == EXTERNAL_STEAM

    ids << ext['uid'].to_s if ext['uid'].to_s.match?(/\A\d+\z/)
    ids << steam_id_from_url(ext['url'])
  end
  game['websites'].each do |site|
    ids << steam_id_from_url(site['url']) if site['category'] == WEBSITE_STEAM
  end
  ids.compact.map { |id| id.sub(/\A0+/, '') }.reject(&:empty?).uniq
end

# True if every letter in the name is Latin (accents are fine), so names with
# Chinese, Japanese, Korean, Cyrillic, etc. characters are left out. Digits,
# punctuation and symbols are ignored.
def latin_name?(name)
  !name.to_s.match?(/[^\p{Latin}\p{Common}\p{Inherited}]/)
end

def date_from_unix(seconds)
  seconds.nil? || seconds.to_i.zero? ? nil : Time.at(seconds.to_i).utc.to_date.iso8601
end

args = ARGV.dup
min_reviews = DEFAULT_MIN_REVIEWS
if (i = args.index('--min-reviews'))
  min_reviews = Integer(args[i + 1] || '', exception: false)
  abort '--min-reviews needs a number' if min_reviews.nil?
  args.slice!(i, 2)
end
ids_path, out_dir = args
abort "Usage: ruby #{File.basename(__FILE__)} data/wd-new-games-ids.tsv [--min-reviews N] [out-dir]" if ids_path.nil?
out_dir ||= File.join(__dir__, 'data')
dump_path = File.join(__dir__, 'igdb_games.json')
abort "#{dump_path} doesn't exist. Run igdb_dumper.rb first." unless File.exist?(dump_path)

now = Time.now.to_i

puts 'Reading Wikidata IDs...'
wd_igdb = Set.new
wd_steam = Set.new
read_sparql_tsv(ids_path).each do |row|
  igdb = literal_from(row['igdb'])
  steam = literal_from(row['steam'])
  wd_igdb << igdb unless igdb.empty?
  wd_steam << steam.sub(/\A0+/, '') unless steam.empty?
end
abort "#{ids_path} has no IGDB or Steam IDs, check the query result." if wd_igdb.empty? || wd_steam.empty?
puts "#{wd_igdb.count} IGDB IDs and #{wd_steam.count} Steam IDs on Wikidata."

puts 'Reading the IGDB dump...'
igdb_games = JSON.parse(File.read(dump_path))
puts "#{igdb_games.count} IGDB games."

# Every IGDB game linking to each Steam app, before any filtering, so apps
# shared with an unreleased edition or a non-main game still count as shared.
games_by_steam_id = Hash.new { |h, k| h[k] = [] }
igdb_games.each do |game|
  game['steam_ids'] = steam_ids(game)
  game['steam_ids'].each { |id| games_by_steam_id[id] << game['slug'] }
end

counts = Hash.new(0)
candidates = igdb_games.select do |game|
  reason = if game['category'] != 0
             'not a main game'
           elsif game['first_release_date'].nil? || game['first_release_date'] > now
             'no IGDB release date, or not released yet'
           elsif UNRELEASED_STATUSES.key?(game['status'])
             "IGDB status is #{UNRELEASED_STATUSES[game['status']]}"
           elsif game['steam_ids'].empty?
             'no Steam ID on IGDB'
           elsif game['steam_ids'].count > 1
             'several Steam IDs on IGDB'
           elsif games_by_steam_id[game['steam_ids'].first].count > 1
             'Steam ID shared with another IGDB game'
           elsif wd_igdb.include?(game['slug'])
             'IGDB ID on Wikidata'
           elsif wd_steam.include?(game['steam_ids'].first)
             'Steam ID on Wikidata'
           end
  counts[reason || 'candidate'] += 1
  reason.nil?
end
igdb_games = nil # rubocop:disable Lint/UselessAssignment
GC.start

puts 'IGDB and Wikidata checks:'
counts.sort_by { |_, n| -n }.each { |reason, n| puts "  #{reason}: #{n}" }

steam = SteamStoreDetails.load
unfetched = candidates.map { |g| g['steam_ids'].first }.reject { |id| steam.key?(id) }
File.write(File.join(out_dir, 'new-games-steam-ids-to-check.txt'), unfetched.map { |id| "#{id}\n" }.join)

columns = %w[
  steam_reviews percent_positive steam_id steam_name igdb_id igdb_name name_match
  steam_release_date early_access developers publishers steam_url igdb_url
  igdb_numeric_id igdb_release_date
]
rows = []
skipped = []
steam_counts = Hash.new(0)

candidates.each do |game|
  id = game['steam_ids'].first
  app = steam[id]
  next if app.nil?

  release = app['release'] || {}
  reviews = app.dig('reviews', 'review_count').to_i
  # The first Steam release, including early access.
  released_at = release['original_steam_release_date'] || release['steam_release_date']
  early_access = release['is_early_access'] == true || game['status'] == EARLY_ACCESS_STATUS

  reason = if !app['found']
             'Steam did not return the app'
           elsif !app['visible']
             'not visible on Steam'
           elsif app['type'] != SteamStoreDetails::TYPE_GAME
             "Steam type is #{STEAM_TYPES.fetch(app['type'], app['type'])}"
           elsif release['is_coming_soon']
             'coming soon on Steam'
           elsif released_at.nil? || released_at.to_i > now
             'no Steam release date, or not released yet'
           elsif reviews < min_reviews
             "fewer than #{min_reviews} Steam reviews"
           elsif !latin_name?(app['name'])
             'Steam name is not in the Latin alphabet'
           elsif [app['name'], game['name']].any? { |name| name.to_s.match?(TEST_BUILD_NAME) }
             'name says beta or playtest'
           end
  steam_counts[reason || 'candidate'] += 1

  if reason
    skipped << [id, app['name'], game['slug'], game['name'], reviews, reason]
    next
  end

  rows << [
    reviews,
    app.dig('reviews', 'percent_positive'),
    id,
    app['name'],
    game['slug'],
    game['name'],
    names_match?([app['name']], game['name']) ? 'yes' : 'no',
    date_from_unix(released_at),
    early_access ? 'yes' : 'no',
    app['developers'].to_a.join('; '),
    app['publishers'].to_a.join('; '),
    "https://store.steampowered.com/app/#{id}/",
    "https://www.igdb.com/games/#{game['slug']}",
    game['id'],
    date_from_unix(game['first_release_date'])
  ]
end

rows.sort_by! { |row| [-row[0], row[2].to_i] }
skipped.sort_by! { |row| [-row[4], row[0].to_i] }

File.write(File.join(out_dir, 'new-games-candidates.tsv'), ([tsv_row(columns)] + rows.map { |r| tsv_row(r) }).join("\n") + "\n")
File.write(
  File.join(out_dir, 'new-games-skipped.tsv'),
  ([tsv_row(%w[steam_id steam_name igdb_id igdb_name steam_reviews reason])] + skipped.map { |r| tsv_row(r) }).join("\n") + "\n"
)

puts 'Steam checks:'
steam_counts.sort_by { |_, n| -n }.each { |reason, n| puts "  #{reason}: #{n}" }
puts "Wrote #{rows.count} candidates to #{File.join(out_dir, 'new-games-candidates.tsv')}."
unless unfetched.empty?
  puts
  puts "#{unfetched.count} candidates' Steam apps haven't been fetched, so they're left out."
  puts 'Run `ruby steam_store_details_fetch.rb`, then run this again.'
end
