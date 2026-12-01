# frozen_string_literal: true

##
# Writes a QuickStatements batch that adds software engine (P408) Godot
# (Q16972633) to video games on Wikidata whose Steam application ID (P1733) is
# in SteamDB's list of Godot games.
#
# Nothing is edited and no web service is called. The inputs are files:
#
# 1. The SteamDB page https://steamdb.info/tech/Engine/Godot/, saved from the
#    browser as HTML (with "Games only" and every row shown).
# 2. wd-steam-engines.tsv: the result of wd-steam-engines.rq, saved as TSV.
#
# USAGE:
#
#   ruby steamdb_engine_quickstatements.rb ~/Desktop/games-using-godot-on-steam.html data/wd-steam-engines.tsv [retrieved-date] [out-dir]
#
# retrieved-date (YYYY-MM-DD) defaults to the HTML file's modification date.
# Each statement is referenced the way earlier SteamDB-sourced P408 statements
# on Wikidata are, plus a retrieved date:
#
#   Q123	P408	Q16972633	S248	Q111496405	S854	"https://steamdb.info/app/1942280/info/"	S813	+2026-12-01T00:00:00Z/11
#
# An item is skipped, and listed for review, when:
# - its Steam ID is in EXCLUDED_STEAM_IDS: games SteamDB lists by mistake,
#   and collections and anthologies of separate games;
# - its name in the SteamDB list matches TEST_APP_NAME (test release,
#   playtest, testapp);
# - it already has P408 Godot (silently, it's just counted);
# - it has any other P408 value (a different engine, a Godot fork, "custom");
# - it isn't an instance of (P31) video game (Q7889);
# - its Steam ID is on more than one item.
#
# Writes to out-dir (default: data/):
# - steamdb-godot.qs.tsv: the batch, in the tab-separated (v1) syntax.
# - steamdb-godot-skipped.tsv: games that weren't edited, and why.

require 'date'
require 'set'
require_relative './sparql_tsv.rb'

ENGINE_PID = 'P408'
STATED_IN_PID = 'P248'
REFERENCE_URL_PID = 'P854'
RETRIEVED_PID = 'P813'
GODOT_QID = 'Q16972633'
STEAMDB_QID = 'Q111496405'
VIDEO_GAME_QID = 'Q7889'
# Steam IDs on SteamDB's list that aren't Godot games, with the reason. They're
# never edited, and they're listed in the skipped file.
EXCLUDED_STEAM_IDS = {
  '244850' => "Space Engineers uses Keen Software House's own VRAGE engine",
  '71000' => "Evochron Mercenary uses StarWraith's own engine, and predates Godot's public release",
  '1899810' => 'Dread X Collection 5 is an anthology of games by different studios in different engines',
  # Collections and anthologies of separate games. The engine belongs on each
  # game, not on the compilation.
  '2915920' => 'Locally Sourced Anthology I is an anthology',
  '5090350' => 'The WHEELJAM Collection is a collection',
  '4613610' => 'EPITAPH: The Parchment Anthology is an anthology',
  '2765760' => 'Horror Nightmare Collection is a collection',
  '5194490' => 'SVGame: Neon Arcade Collection is a collection',
  '4708470' => 'Moya Game Pack is a collection',
  '1907430' => "HuangGaoLe's Game Collection is a collection",
  '3093860' => "Gavin Tyler's Game Collection is a collection",
  '1599130' => "Pavel Repin's Collection is a collection",
  '1275070' => 'A Buttload of Free Games is a collection',
  '1165500' => 'GameLab UngAalborg is a collection',
  # Test apps whose names don't match TEST_APP_NAME.
  '3054390' => 'Test Game 1 is a test app'
}.freeze
# Test and playtest apps, matched on the name in the SteamDB list.
TEST_APP_NAME = /test ?release|play ?test|test ?app/i

html_path, wd_path, retrieved, out_dir = ARGV
abort "Usage: ruby #{File.basename(__FILE__)} steamdb-page.html wd-steam-engines.tsv [retrieved-date] [out-dir]" if html_path.nil? || wd_path.nil?
retrieved ||= File.mtime(html_path).to_date.iso8601
abort "retrieved-date must be YYYY-MM-DD, not #{retrieved.inspect}" unless retrieved.match?(/\A\d{4}-\d{2}-\d{2}\z/)
out_dir ||= File.join(__dir__, 'data')

# Only the rows of the results table: the page header also has "popular
# today" links to apps that have nothing to do with Godot.
html = File.read(html_path)
abort "#{html_path} doesn't look like SteamDB's Godot page." unless html.include?('steamdb.info/tech/Engine/Godot/')
# Steam ID => name. The name is the first link in the row.
names = html.to_enum(:scan, %r{<tr class="app" data-appid="(\d+)"[\s>].*?</tr>}m).to_h do
  m = Regexp.last_match
  name = m[0][/<a class="b"[^>]*>([^<]*)</, 1].to_s
  [m[1], name.gsub('&apos;', "'").gsub('&quot;', '"').gsub('&lt;', '<').gsub('&gt;', '>').gsub('&amp;', '&')]
end
godot_ids = names.keys.to_set
abort "No app rows found in #{html_path}." if godot_ids.empty?
puts "#{godot_ids.count} Steam apps in the SteamDB list."

# Steam ID => [[qid, [P31 QIDs], [P408 QIDs]], ...]
by_steam = {}
read_sparql_tsv(wd_path).each do |row|
  qid = qid_from(row['item'])
  steam = literal_from(row['steamId'])
  next if qid.nil? || steam.empty?

  types = literal_from(row['types']).scan(/Q\d+/)
  engines = literal_from(row['engines']).scan(/Q\d+/)
  (by_steam[steam] ||= []) << [qid, types, engines]
end
puts "#{by_steam.count} Steam IDs on Wikidata."

commands = []
skipped = []
already = Set.new
# qid => Steam IDs to reference, so an item with several of them gets one
# statement with a reference for each.
to_add = Hash.new { |h, k| h[k] = [] }

godot_ids.sort_by(&:to_i).each do |steam|
  items = by_steam[steam]
  next if items.nil?

  if EXCLUDED_STEAM_IDS.key?(steam)
    skipped << [items.map(&:first).uniq.join(','), steam, '', "excluded: #{EXCLUDED_STEAM_IDS[steam]}"]
    next
  end

  if names[steam].match?(TEST_APP_NAME)
    skipped << [items.map(&:first).uniq.join(','), steam, names[steam], 'excluded: test or playtest app']
    next
  end

  if items.map(&:first).uniq.count > 1
    skipped << [items.map(&:first).uniq.join(','), steam, '', 'Steam ID is on more than one item']
    next
  end

  qid, types, engines = items.first
  if engines.include?(GODOT_QID)
    already << qid
  elsif engines.any?
    skipped << [qid, steam, engines.join(','), 'item already has another software engine']
  elsif !types.include?(VIDEO_GAME_QID)
    skipped << [qid, steam, types.join(','), 'item is not an instance of video game (Q7889)']
  else
    to_add[qid] << steam
  end
end

date = "+#{retrieved}T00:00:00Z/11"
to_add.sort_by { |qid, _| qid[1..].to_i }.each do |qid, steams|
  steams.each do |steam|
    # A second command with the same value adds its reference to the
    # statement the first one created.
    commands << tsv_row([qid, ENGINE_PID, GODOT_QID,
                         STATED_IN_PID.sub('P', 'S'), STEAMDB_QID,
                         REFERENCE_URL_PID.sub('P', 'S'), "\"https://steamdb.info/app/#{steam}/info/\"",
                         RETRIEVED_PID.sub('P', 'S'), date])
  end
end

batch_path = File.join(out_dir, 'steamdb-godot.qs.tsv')
skipped_path = File.join(out_dir, 'steamdb-godot-skipped.tsv')
File.write(batch_path, commands.map { |c| "#{c}\n" }.join)
File.write(skipped_path, ([tsv_row(%w[qids steam_id values reason])] + skipped.map { |s| tsv_row(s) }).join("\n") + "\n")

matched = godot_ids.count { |id| by_steam.key?(id) }
puts "#{matched} of them are on Wikidata; #{already.count} items already have P408 Godot."
puts "#{commands.count} statements for #{to_add.count} items written to #{batch_path}."
puts "#{skipped.count} skipped, see #{skipped_path}."
