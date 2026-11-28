# frozen_string_literal: true

##
# Writes a QuickStatements batch that adds publication date (P577) statements
# to video games that have an IGDB game ID and a Steam application ID but no
# publication date, when IGDB's first release date and Steam's release date
# agree.
#
# Nothing is edited and no web service is called. The inputs are files:
#
# 1. items-tsv: the result of wd-igdb-steam-no-date.rq (item, igdb, steam).
# 2. igdb_games.json: the IGDB dump (see igdb_dumper.rb).
# 3. data/steam_release.jsonl: Steam's release information, fetched with
#    steam_release_fetch.rb. App IDs that aren't fetched yet are written to
#    data/release-dates-steam-ids-to-check.txt, and their items are skipped
#    until they are.
#
# USAGE:
#
#   ruby igdb_steam_release_quickstatements.rb items-tsv [out-dir]
#
# An item gets a date only when:
# - it has exactly one (non-deprecated) IGDB ID and one Steam ID
# - the IGDB game is in the dump, has a first release date, and links to that
#   Steam app
# - Steam returns the app, it isn't "coming soon", and it has a release date
# - neither date is in the future
# - Steam has no earlier "original release date" (a release outside Steam,
#   e.g. on consoles), since then the game came out before both dates
# - Steam has no "original Steam release date" (usually the start of early
#   access, for a game that has since left it). Those go to the review file.
# - IGDB's date is the same day as Steam's, in UTC or in US Pacific time
#
# Steam stores the release as a timestamp, which can fall on different days
# depending on the time zone, and IGDB's dates (midnight UTC) agree with
# Steam's UTC day for some games and its Pacific day for others. So either
# counts as agreeing, and the statement uses IGDB's date. Dates a day apart
# otherwise go to the review file.
#
# Games currently in early access on Steam get the qualifier object of
# statement has role (P3831) early access (Q17042291).
#
# Each statement gets two references, one per source, written as two
# commands for the same statement, which QuickStatements merges:
#
#   Q123	P577	+2018-07-09T00:00:00Z/11	S248	Q20056333	S5794	"slug"	S813	+2026-11-14T00:00:00Z/11
#   Q123	P577	+2018-07-09T00:00:00Z/11	S248	Q337535	S1733	"866180"	S813	+2026-11-28T00:00:00Z/11
#
# The IGDB reference's retrieved date is the day the dump was downloaded, and
# Steam's is the day the release information was fetched.
#
# Writes to out-dir (default: data/):
# - igdb-steam-release-dates.qs.tsv: the batch.
# - igdb-steam-release-dates-review.tsv: near misses to check by hand.
# - igdb-steam-release-dates-skipped.tsv: every other item, and why.
# - release-dates-steam-ids-to-check.txt: Steam app IDs to fetch.

require 'date'
require 'json'
require 'set'
require_relative './sparql_tsv.rb'
require_relative './steam_release.rb'

PUBLICATION_DATE_PID = 'P577'
ROLE_PID = 'P3831'
EARLY_ACCESS_QID = 'Q17042291'
STATED_IN_PID = 'P248'
RETRIEVED_PID = 'P813'
IGDB_QID = 'Q20056333'
IGDB_PID = 'P5794'
STEAM_QID = 'Q337535'
STEAM_PID = 'P1733'

# IGDB external_games.external_game_source and websites.type for Steam (both
# copied into `category` by igdb_dumper.rb).
EXTERNAL_STEAM = 1
WEBSITE_STEAM = 13

DUMP_PATH = File.join(__dir__, 'igdb_games.json')
PACIFIC = 'America/Los_Angeles'

def steam_id_from_url(url)
  url.to_s[%r{\Ahttps?://store\.steampowered\.com/app/(\d+)}i, 1]
end

# @return [Set<String>] every Steam app ID an IGDB game links to.
def steam_ids(game)
  ids = []
  (game['external_games'] || []).each do |ext|
    next unless ext['category'] == EXTERNAL_STEAM

    ids << ext['uid'].to_s if ext['uid'].to_s.match?(/\A\d+\z/)
    ids << steam_id_from_url(ext['url'])
  end
  (game['websites'] || []).each do |site|
    ids << steam_id_from_url(site['url']) if site['category'] == WEBSITE_STEAM
  end
  ids.compact.map { |id| id.sub(/\A0+/, '') }.reject(&:empty?).to_set
end

def utc_date(seconds) = Time.at(seconds).utc.to_date

# The date a timestamp falls on in US Pacific time, using the system's zone
# data (so daylight saving time is handled).
def pacific_date(seconds)
  previous = ENV['TZ']
  ENV['TZ'] = PACIFIC
  Time.at(seconds).localtime.to_date
ensure
  ENV['TZ'] = previous
end

def qs_date(date) = "+#{date.iso8601}T00:00:00Z/11"

items_path, out_dir = ARGV
abort "Usage: ruby #{File.basename(__FILE__)} items-tsv [out-dir]" if items_path.nil?
abort "#{DUMP_PATH} doesn't exist. Download it with igdb_dumper.rb." unless File.exist?(DUMP_PATH)
out_dir ||= File.join(__dir__, 'data')

# QID => { igdb: Set, steam: Set }
items = Hash.new { |h, k| h[k] = { igdb: Set.new, steam: Set.new } }
read_sparql_tsv(items_path).each do |row|
  qid = qid_from(row['item'])
  next if qid.nil?

  items[qid][:igdb] << literal_from(row['igdb'])
  items[qid][:steam] << literal_from(row['steam']).sub(/\A0+/, '')
end
abort "#{items_path} has no items, check the query result." if items.empty?
puts "#{items.count} items without a publication date."

wanted_slugs = items.values.flat_map { |ids| ids[:igdb].to_a }.to_set
puts "Reading #{DUMP_PATH} (downloaded #{File.mtime(DUMP_PATH).strftime('%Y-%m-%d %H:%M')})."
games = JSON.parse(File.read(DUMP_PATH)).select { |g| wanted_slugs.include?(g['slug']) }.to_h { |g| [g['slug'], g] }
igdb_retrieved = qs_date(File.mtime(DUMP_PATH).utc.to_date)

releases = SteamRelease.load
today = Date.today

commands = []
review = []
skipped = []
to_check = Set.new
counts = Hash.new(0)

items.sort_by { |qid, _| qid[1..].to_i }.each do |qid, ids|
  igdb_id = ids[:igdb].first
  steam_id = ids[:steam].first
  skip = lambda do |reason, igdb_date = nil, steam_date = nil, note = nil|
    counts[reason] += 1
    skipped << [qid, ids[:igdb].to_a.join(' '), ids[:steam].to_a.join(' '), igdb_date, steam_date, reason, note]
  end

  next skip.call('several IGDB IDs') if ids[:igdb].size > 1
  next skip.call('several Steam IDs') if ids[:steam].size > 1

  game = games[igdb_id]
  next skip.call('IGDB ID not in the dump') if game.nil?
  next skip.call('no IGDB release date') if game['first_release_date'].to_i <= 0
  next skip.call('the IGDB game does not link to this Steam app') unless steam_ids(game).include?(steam_id)

  igdb_date = utc_date(game['first_release_date'].to_i)
  next skip.call('IGDB release date is in the future', igdb_date) if igdb_date > today

  app = releases[steam_id]
  if app.nil?
    to_check << steam_id
    next skip.call('Steam release not fetched yet', igdb_date)
  end
  release = app['release']
  next skip.call('Steam does not return the app', igdb_date) if !app['found'] || release.nil?
  next skip.call('coming soon on Steam', igdb_date) if release['is_coming_soon']

  released_at = release['steam_release_date'].to_i
  next skip.call('no Steam release date', igdb_date) if released_at <= 0

  steam_utc = utc_date(released_at)
  steam_pacific = pacific_date(released_at)
  next skip.call('Steam release date is in the future', igdb_date, steam_utc) if steam_utc > today

  elsewhere = release['original_release_date'].to_i
  if elsewhere.positive? && utc_date(elsewhere) < [steam_utc, steam_pacific].min
    next skip.call('released earlier outside Steam', igdb_date, steam_utc, "Steam's original release date: #{utc_date(elsewhere)}")
  end

  first_steam = release['original_steam_release_date'].to_i
  if first_steam.positive? && first_steam != released_at
    reason = "Steam also has an original Steam release date, #{utc_date(first_steam)}, probably the start of early access"
    counts['review: original Steam release date'] += 1
    review << [qid, igdb_id, steam_id, igdb_date, steam_utc, steam_pacific, reason]
    next
  end

  unless [steam_utc, steam_pacific].include?(igdb_date)
    if [steam_utc, steam_pacific].any? { |d| (d - igdb_date).abs <= 1 }
      counts['review: a day apart'] += 1
      review << [qid, igdb_id, steam_id, igdb_date, steam_utc, steam_pacific, 'a day apart']
    else
      skip.call('IGDB and Steam dates differ', igdb_date, steam_utc)
    end
    next
  end

  qualifiers = release['is_early_access'] ? [ROLE_PID, EARLY_ACCESS_QID] : []
  statement = [qid, PUBLICATION_DATE_PID, qs_date(igdb_date), *qualifiers]
  commands << tsv_row([*statement, 'S248', IGDB_QID, 'S5794', "\"#{igdb_id}\"", 'S813', igdb_retrieved])
  commands << tsv_row([*statement, 'S248', STEAM_QID, 'S1733', "\"#{steam_id}\"", 'S813', qs_date(Date.parse(app['retrieved']))])
  counts[qualifiers.empty? ? 'added' : 'added (early access)'] += 1
end

batch_path = File.join(out_dir, 'igdb-steam-release-dates.qs.tsv')
review_path = File.join(out_dir, 'igdb-steam-release-dates-review.tsv')
skipped_path = File.join(out_dir, 'igdb-steam-release-dates-skipped.tsv')
to_check_path = File.join(out_dir, 'release-dates-steam-ids-to-check.txt')

File.write(batch_path, commands.map { |c| "#{c}\n" }.join)
File.write(review_path, ([%w[qid igdb_id steam_id igdb_date steam_date_utc steam_date_pacific reason]] + review).map { |r| "#{tsv_row(r)}\n" }.join)
File.write(skipped_path, ([%w[qid igdb_ids steam_ids igdb_date steam_date_utc reason note]] + skipped).map { |r| "#{tsv_row(r)}\n" }.join)
File.write(to_check_path, to_check.map { |id| "#{id}\n" }.join)

counts.sort_by { |reason, n| [-n, reason] }.each { |reason, n| puts "#{n} #{reason}" }
puts "#{commands.count / 2} items in #{batch_path}."
puts "#{review.count} to review in #{review_path}."
puts "#{to_check.count} Steam app IDs to fetch: ruby steam_release_fetch.rb #{to_check_path}" unless to_check.empty?
