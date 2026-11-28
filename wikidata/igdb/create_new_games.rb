# frozen_string_literal: true

##
# Creates a Wikidata item for each game in new-games-candidates.tsv (written
# by new_games_candidates.rb). Delete the rows you don't want created first.
#
# USAGE:
#
#   ruby create_new_games.rb [candidates-tsv] [--dry-run] [--limit N] [--edit-group ID]
#
# candidates-tsv defaults to data/new-games-candidates.tsv. --dry-run prints
# the item JSON instead of creating anything, and needs no credentials.
# --limit N stops after creating N items.
#
# ENVIRONMENT VARIABLES:
#
# WIKIDATA_USERNAME: username for the bot account (a bot password works,
#   e.g. "Name@bot")
# WIKIDATA_PASSWORD: password for the bot account
# STEAM_API_KEY: optional, sent with the Steam platform requests if set.
#
# Each item gets:
# - en and mul labels: the IGDB name
# - en description: "<year> video game", the year of the earliest of the IGDB
#   first release date and the first Steam release date
# - instance of (P31) video game (Q7889)
# - IGDB game ID (P5794), with the IGDB numeric game ID (P9043) as a qualifier
# - Steam application ID (P1733), with a platform (P400) qualifier for each
#   platform Steam lists, like igdb_store_ids_quickstatements.rb adds
# - distributed by (P750) Steam (Q337535)
# - distribution format (P437) digital distribution (Q269415)
# - platform (P400) for each platform Steam lists (Windows, macOS, Linux)
#
# References follow the other scripts here: the IGDB and Steam IDs are stated
# in (P248) IGDB with the IGDB ID and retrieved (P813) the day the IGDB dump
# was downloaded; platforms are stated in Steam with the Steam ID and the day
# they were fetched; P750 and P437 are inferred from (P3452) Steam.
#
# Platforms come from data/steam_platforms.jsonl (see steam_platforms.rb).
# Missing ones are fetched from Steam before anything is created. Games
# Steam lists no platforms for are skipped.
#
# Games already on Wikidata are skipped, by comparing against two query
# results downloaded beforehand (see the README):
# - data/wd-new-games-ids.tsv (wd-new-games-ids.rq): every IGDB and Steam ID,
#   of any rank, on any item. A game is skipped if either ID is there.
# - data/wd-video-game-names.tsv (wd-video-game-names.rq): the en and mul
#   labels and aliases of every video game. A game is skipped if its IGDB or
#   Steam name matches one after normalizing (see normalize_name), since that
#   may be the same game without the IDs.
# Download them again right before a run, so they include recent items.
#
# Writes, in data/ (both are appended to, so a rerun continues where it
# stopped):
# - new-games-created.tsv: Steam ID, IGDB ID, the new item. Games listed here
#   are never created again.
# - new-games-create-skipped.tsv: games that weren't created, and why. These
#   are tried again on the next run.
#
# Each run's edits form one EditGroup, so they can be reviewed and undone
# together at https://editgroups.toolforge.org/. The edit summary links to it,
# with "CB" (custom bot) as the tool, see
# https://www.wikidata.org/wiki/Wikidata:Edit_groups/Adding_a_tool. A random
# ID is made for each run; pass --edit-group ID to add to an earlier group
# instead, e.g. after a run was stopped.

require 'bundler/inline'

gemfile do
  source 'https://rubygems.org'
  gem 'mediawiki_api', require: true
  gem 'mediawiki_api-wikidata', git: 'https://github.com/wmde/WikidataApiGem.git'
  gem 'addressable'
end

require 'date'
require 'securerandom'
require 'set'
require 'json'
require_relative '../wikidata_helper.rb'
require_relative '../wikidata_bot_client.rb'
require_relative './game_names.rb'
require_relative './sparql_tsv.rb'
require_relative './steam_platforms.rb'

trap("SIGINT") { exit! }

INSTANCE_OF_PID = 'P31'
VIDEO_GAME_QID = 'Q7889'
IGDB_PID = 'P5794'
IGDB_NUMERIC_PID = 'P9043'
STEAM_PID = 'P1733'
DISTRIBUTED_BY_PID = 'P750'
DISTRIBUTION_FORMAT_PID = 'P437'
DIGITAL_DISTRIBUTION_QID = 'Q269415'
PLATFORM_PID = 'P400'
STATED_IN_PID = 'P248'
INFERRED_FROM_PID = 'P3452'
RETRIEVED_PID = 'P813'
IGDB_QID = 'Q20056333'
STEAM_QID = 'Q337535'

EDIT_SUMMARY = 'Creating a video game item from IGDB and Steam'
# Seconds between item creations, on top of maxlag waits.
CREATE_INTERVAL = 2

DATA_DIR = File.join(__dir__, 'data')
CREATED_PATH = File.join(DATA_DIR, 'new-games-created.tsv')
SKIPPED_PATH = File.join(DATA_DIR, 'new-games-create-skipped.tsv')
DUMP_PATH = File.join(__dir__, 'igdb_games.json')
WD_IDS_PATH = File.join(DATA_DIR, 'wd-new-games-ids.tsv')
WD_NAMES_PATH = File.join(DATA_DIR, 'wd-video-game-names.tsv')

def snak(property, datavalue)
  { 'snaktype' => 'value', 'property' => property, 'datavalue' => datavalue }
end

def snaks(pairs)
  pairs.group_by(&:first).transform_values { |list| list.map { |property, value| snak(property, value) } }
end

def item(qid) = WikidataBotClient.item_value(qid)
def string(value) = WikidataBotClient.string_value(value)

# A day-precision date, from "YYYY-MM-DD".
def day(date)
  {
    'value' => {
      'time' => "+#{date}T00:00:00Z",
      'timezone' => 0, 'before' => 0, 'after' => 0, 'precision' => 11,
      'calendarmodel' => 'http://www.wikidata.org/entity/Q1985727'
    },
    'type' => 'time'
  }
end

def statement(property, datavalue, qualifiers: [], references: [])
  WikidataBotClient.statement(
    property: property,
    datavalue: datavalue,
    qualifiers: snaks(qualifiers),
    references: references.map { |pairs| snaks(pairs) }
  )
end

def entity_data(row, platform_qids, igdb_retrieved, platforms_retrieved)
  name = row['igdb_name'].strip
  year = [row['igdb_release_date'], row['steam_release_date']].reject { |d| d.to_s.empty? }.min[0, 4]
  igdb_reference = [[STATED_IN_PID, item(IGDB_QID)], [IGDB_PID, string(row['igdb_id'])], [RETRIEVED_PID, day(igdb_retrieved)]]
  steam_reference = [[STATED_IN_PID, item(STEAM_QID)], [STEAM_PID, string(row['steam_id'])], [RETRIEVED_PID, day(platforms_retrieved)]]

  claims = [
    statement(INSTANCE_OF_PID, item(VIDEO_GAME_QID)),
    statement(IGDB_PID, string(row['igdb_id']),
              qualifiers: [[IGDB_NUMERIC_PID, string(row['igdb_numeric_id'])]],
              references: [igdb_reference]),
    statement(STEAM_PID, string(row['steam_id']),
              qualifiers: platform_qids.map { |q| [PLATFORM_PID, item(q)] },
              references: [igdb_reference]),
    statement(DISTRIBUTED_BY_PID, item(STEAM_QID), references: [[[INFERRED_FROM_PID, item(STEAM_QID)]]]),
    statement(DISTRIBUTION_FORMAT_PID, item(DIGITAL_DISTRIBUTION_QID), references: [[[INFERRED_FROM_PID, item(STEAM_QID)]]]),
    *platform_qids.map { |q| statement(PLATFORM_PID, item(q), references: [steam_reference]) }
  ]

  {
    'labels' => { 'en' => { 'language' => 'en', 'value' => name }, 'mul' => { 'language' => 'mul', 'value' => name } },
    'descriptions' => { 'en' => { 'language' => 'en', 'value' => "#{year} video game" } },
    'claims' => claims
  }
end

# @return [Array(Hash{String => Set<String>}, Hash{String => Set<String>})]
#   Steam and IGDB IDs => items with them, and normalized video game names =>
#   items with them.
def load_wikidata
  [WD_IDS_PATH, WD_NAMES_PATH].each do |path|
    abort "#{path} doesn't exist. Download it first, see the README." unless File.exist?(path)
    puts "#{File.basename(path)} was downloaded #{File.mtime(path).strftime('%Y-%m-%d %H:%M')}."
  end

  items_by_id = Hash.new { |h, k| h[k] = Set.new }
  read_sparql_tsv(WD_IDS_PATH).each do |row|
    qid = qid_from(row['item'])
    steam = literal_from(row['steam']).sub(/\A0+/, '')
    igdb = literal_from(row['igdb'])
    items_by_id["steam:#{steam}"] << qid unless steam.empty?
    items_by_id["igdb:#{igdb}"] << qid unless igdb.empty?
  end

  items_by_name = Hash.new { |h, k| h[k] = Set.new }
  read_sparql_tsv(WD_NAMES_PATH).each do |row|
    name = normalize_name(literal_from(row['name']))
    items_by_name[name] << qid_from(row['item']) unless name.empty?
  end

  abort 'The Wikidata files have no IDs or names, check the query results.' if items_by_id.empty? || items_by_name.empty?

  [items_by_id, items_by_name]
end

# @return [String, nil] why the game looks like it's already on Wikidata.
def existing_items_reason(row, items_by_id, items_by_name)
  by_id = items_by_id.fetch("steam:#{row['steam_id']}", Set.new) | items_by_id.fetch("igdb:#{row['igdb_id']}", Set.new)
  return "an item has the Steam or IGDB ID: #{by_id.to_a.join(', ')}" unless by_id.empty?

  names = [row['igdb_name'], row['steam_name']].compact.map { |n| normalize_name(n) }.reject(&:empty?).uniq
  by_name = names.flat_map { |n| items_by_name.fetch(n, Set.new).to_a }.uniq
  return "a video game has the same name: #{by_name.join(', ')}" unless by_name.empty?

  nil
end

def append_tsv(path, header, values)
  new_file = !File.exist?(path)
  File.open(path, 'a') do |file|
    file.puts tsv_row(header) if new_file
    file.puts tsv_row(values)
  end
end

args = ARGV.dup
dry_run = !args.delete('--dry-run').nil?
limit = nil
if (i = args.index('--limit'))
  limit = Integer(args[i + 1] || '', exception: false)
  abort '--limit needs a number' if limit.nil? || limit < 1
  args.slice!(i, 2)
end
edit_group = SecureRandom.hex(4)
if (i = args.index('--edit-group'))
  edit_group = args[i + 1].to_s
  abort '--edit-group needs 4 to 32 lowercase hex digits' unless edit_group.match?(/\A[0-9a-f]{4,32}\z/)
  args.slice!(i, 2)
end
summary = "#{EDIT_SUMMARY} ([[:toolforge:editgroups/b/CB/#{edit_group}|details]])"
candidates_path = args[0] || File.join(DATA_DIR, 'new-games-candidates.tsv')
abort "#{candidates_path} doesn't exist. Run new_games_candidates.rb first." unless File.exist?(candidates_path)
abort "#{DUMP_PATH} doesn't exist; its download date is the IGDB references' retrieved date." unless File.exist?(DUMP_PATH)

rows = File.readlines(candidates_path, chomp: true).reject(&:empty?)
header = rows.shift.split("\t")
missing_columns = %w[steam_id igdb_id igdb_name igdb_numeric_id igdb_release_date steam_release_date] - header
abort "#{candidates_path} is missing #{missing_columns.join(', ')}. Run new_games_candidates.rb again." unless missing_columns.empty?
rows = rows.map { |line| header.zip(line.split("\t", -1)).to_h }

created = File.exist?(CREATED_PATH) ? File.readlines(CREATED_PATH, chomp: true).drop(1).map { |l| l.split("\t").first }.to_set : Set.new
rows.reject! { |row| created.include?(row['steam_id']) }
puts "#{rows.count} games to create (#{created.count} already created)."
exit if rows.empty?

igdb_retrieved = File.mtime(DUMP_PATH).utc.to_date.iso8601
items_by_id, items_by_name = load_wikidata

SteamPlatforms.fetch_missing(rows.map { |row| row['steam_id'] })
platforms = SteamPlatforms.load
platforms_retrieved = SteamPlatforms.load_retrieved

client = MediawikiApi::Wikidata::WikidataClient.new('https://www.wikidata.org/w/api.php')
client.log_in(ENV.fetch('WIKIDATA_USERNAME'), ENV.fetch('WIKIDATA_PASSWORD')) unless dry_run

puts "Edit summary: #{summary}"
puts "EditGroup: https://editgroups.toolforge.org/b/CB/#{edit_group}/" unless dry_run

created_count = 0
rows.each do |row|
  label = "#{row['igdb_name']} (Steam #{row['steam_id']}, IGDB #{row['igdb_id']})"
  skip = lambda do |reason|
    puts "SKIP #{label}: #{reason}"
    append_tsv(SKIPPED_PATH, %w[steam_id igdb_id igdb_name reason], [row['steam_id'], row['igdb_id'], row['igdb_name'], reason]) unless dry_run
  end

  platform_qids = platforms[row['steam_id']]
  next skip.call('Steam lists no platforms') if platform_qids.nil? || platform_qids.empty?

  reason = existing_items_reason(row, items_by_id, items_by_name)
  next skip.call(reason) if reason

  data = entity_data(row, platform_qids, igdb_retrieved, platforms_retrieved.fetch(row['steam_id']))

  if dry_run
    puts "WOULD CREATE #{label}:"
    puts JSON.pretty_generate(data)
  else
    begin
      response = client.action(:wbeditentity, token_type: 'csrf', new: 'item', data: data.to_json, summary: summary)
    rescue MediawikiApi::ApiError => e
      # Includes an item with the same label and description already existing.
      next skip.call("Wikidata refused it: #{e.message}")
    end
    qid = response['entity']['id']
    append_tsv(CREATED_PATH, %w[steam_id igdb_id item], [row['steam_id'], row['igdb_id'], qid])
    puts "CREATED #{qid} #{label}"
  end

  created_count += 1
  break if limit && created_count >= limit

  sleep CREATE_INTERVAL unless dry_run
end

puts "#{dry_run ? 'Would have created' : 'Created'} #{created_count} items."
