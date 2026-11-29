# frozen_string_literal: true

##
# Writes a QuickStatements batch that adds platform (P400) statements to
# video games on Wikidata whose Steam application ID (P1733) has a platform
# qualifier (Windows, macOS or Linux) that isn't one of the item's main P400
# values.
#
# Nothing is edited and no web service is called. The inputs are files:
#
# 1. wd-steam-platform-qualifier-mismatch.tsv: the result of
#    wd-steam-platform-qualifier-mismatch.rq, saved as TSV from QLever.
# 2. data/steam_platforms.jsonl: the platforms Steam lists for each app,
#    fetched with steam_platforms_fetch.rb.
#
# USAGE:
#
#   ruby steam_platform_qualifier_quickstatements.rb data/wd-steam-platform-qualifier-mismatch.tsv [out-dir]
#
# A platform is only added when Steam still lists it for that app, so a stale
# qualifier (for example, for a game that has since dropped macOS) isn't
# copied. Each statement is referenced the same way as
# steam_platforms_quickstatements.rb does it:
#
#   Q123	P400	Q14116	S248	Q337535	S1733	"211740"	S813	+2026-11-15T00:00:00Z/11
#
# An item with several Steam IDs gets a reference for each Steam ID that lists
# the platform.
#
# Writes to out-dir (default: data/):
# - steam-platform-qualifier.qs.tsv: the batch, in the tab-separated (v1) syntax.
# - steam-platform-qualifier-ids-to-check.txt: Steam IDs whose platforms
#   haven't been fetched. Run
#   `ruby steam_platforms_fetch.rb data/steam-platform-qualifier-ids-to-check.txt`,
#   then this again.
# - steam-platform-qualifier-skipped.tsv: platforms that weren't added, and why.

require_relative './steam_platforms.rb'
require_relative './sparql_tsv.rb'

STEAM_PID = 'P1733'
PLATFORM_PID = 'P400'
RETRIEVED_PID = 'P813'
STATED_IN_PID = 'P248'
STEAM_QID = 'Q337535'
# Steam application ID format constraint.
STEAM_FORMAT = /\A[1-9]\d{0,6}\z/
# The English labels the query returns => platform QIDs.
PLATFORM_LABELS = {
  'Microsoft Windows' => 'Q1406',
  'macOS' => 'Q14116',
  'Linux' => 'Q388'
}.freeze

input_path, out_dir = ARGV
abort "Usage: ruby #{File.basename(__FILE__)} wd-steam-platform-qualifier-mismatch.tsv [out-dir]" if input_path.nil?
out_dir ||= File.join(__dir__, 'data')

# [qid, steam ID, platform QIDs missing from the item]
rows = read_sparql_tsv(input_path).filter_map do |row|
  qid = qid_from(row['item'])
  steam = literal_from(row['steamId'])
  next if qid.nil? || steam.empty?

  labels = literal_from(row['missingPlatforms']).split(', ')
  unknown = labels - PLATFORM_LABELS.keys
  abort "Unexpected platform label(s) #{unknown.inspect} for #{qid}" if unknown.any?

  [qid, steam, labels.map { |l| PLATFORM_LABELS.fetch(l) }]
end
puts "#{rows.map(&:first).uniq.count} items with a Steam platform qualifier missing from P400."

platforms = SteamPlatforms.load
retrieved = SteamPlatforms.load_retrieved
puts "Platforms fetched for #{platforms.count} Steam apps."

commands = []
skipped = []
to_check = []
rows.sort_by { |qid, steam, _| [qid[1..].to_i, steam.to_i] }.each do |qid, steam, missing|
  unless steam.match?(STEAM_FORMAT)
    skipped << [qid, steam, missing.join(','), "Steam ID doesn't match the format constraint"]
    next
  end

  unless platforms.key?(steam)
    to_check << steam
    skipped << [qid, steam, missing.join(','), 'platforms not fetched yet, run steam_platforms_fetch.rb']
    next
  end

  if platforms[steam].nil?
    skipped << [qid, steam, missing.join(','), "Steam didn't return the app"]
    next
  end

  # Keep the order the other script uses: Windows, macOS, Linux.
  SteamPlatforms::PLATFORM_QIDS.values.select { |p| missing.include?(p) }.each do |platform|
    unless platforms[steam].include?(platform)
      skipped << [qid, steam, platform, "Steam doesn't list this platform for the app now"]
      next
    end

    date = "+#{retrieved.fetch(steam)}T00:00:00Z/11"
    # A second command with the same value (from another Steam ID on the same
    # item) adds its reference to the statement the first one created.
    commands << tsv_row([qid, PLATFORM_PID, platform, STATED_IN_PID.sub('P', 'S'), STEAM_QID, STEAM_PID.sub('P', 'S'), "\"#{steam}\"", RETRIEVED_PID.sub('P', 'S'), date])
  end
end

batch_path = File.join(out_dir, 'steam-platform-qualifier.qs.tsv')
to_check_path = File.join(out_dir, 'steam-platform-qualifier-ids-to-check.txt')
skipped_path = File.join(out_dir, 'steam-platform-qualifier-skipped.tsv')
File.write(batch_path, commands.map { |c| "#{c}\n" }.join)
File.write(to_check_path, to_check.uniq.map { |id| "#{id}\n" }.join)
File.write(skipped_path, ([tsv_row(%w[qid steam_id platforms reason])] + skipped.map { |s| tsv_row(s) }).join("\n") + "\n")

puts "#{commands.count} platform statements for #{commands.map { |c| c.split("\t").first }.uniq.count} items written to #{batch_path}."
if to_check.any?
  puts "#{to_check.uniq.count} Steam apps need their platforms fetched: " \
       "run `ruby steam_platforms_fetch.rb #{to_check_path}`, then this again."
end
puts "#{skipped.count} skipped, see #{skipped_path}."
