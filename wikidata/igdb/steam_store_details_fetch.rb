# frozen_string_literal: true

##
# USAGE:
#
#   ruby steam_store_details_fetch.rb [ids-file]
#
# Fetches the type, release information, review summary, developers and
# publishers for each app ID in ids-file (one per line; default
# data/new-games-steam-ids-to-check.txt, written by new_games_candidates.rb)
# into data/steam_store_details.jsonl. Only app IDs that aren't cached yet are
# fetched, 100 per request. See steam_store_details.rb.
#
# ENVIRONMENT VARIABLES:
#
# STEAM_API_KEY: optional, a Steam Web API key. Sent if set.

require_relative './steam_store_details.rb'

trap("SIGINT") { exit! }

ids_path = ARGV[0] || File.join(__dir__, 'data', 'new-games-steam-ids-to-check.txt')
abort "#{ids_path} doesn't exist. Run new_games_candidates.rb first." unless File.exist?(ids_path)

SteamStoreDetails.fetch_missing(File.readlines(ids_path, chomp: true).map(&:strip).reject(&:empty?))
