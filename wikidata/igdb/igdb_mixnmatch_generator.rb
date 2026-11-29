require 'json'

# Generate a Mix'n'match catalog from the IGDB data dump.

# Mix'n'match identifies columns by the header row, which it requires. See
# https://meta.wikimedia.org/wiki/Mix%27n%27match/Import. The columns are:
# - id: the IGDB slug, unique within the catalog
# - name: also used for the search in Mix'n'match
# - desc: at most 255 characters
# - url: the IGDB page, so links don't depend on the catalog's property
# - type: an item ID, e.g. "Q5"

igdb_games = JSON.load(File.open(File.join(File.dirname(__FILE__), 'igdb_games.json'))).map do |game|
  game.transform_keys(&:to_sym)
end

puts "#{igdb_games.count} games!"

# IGDB game_status values that get their own description.
UNRELEASED_STATUSES = {
  6 => 'Cancelled',
  7 => 'Rumored'
}.freeze
NOW = Time.now.to_i

# An array of hashes with the necessary data.
entries = []
igdb_games.each do |game|
  # Generate a description based on the data we have.
  description = ''
  # Say so for games that never came out, so they aren't matched to a released
  # game with the same name. A release date on these is only a planned one, so
  # leave out the year.
  if UNRELEASED_STATUSES.key?(game[:game_status])
    description += "#{UNRELEASED_STATUSES[game[:game_status]]} video game"
  # A first release date in the future, or no date and every release date
  # "TBD", means the game isn't out yet.
  elsif (game[:first_release_date] && game[:first_release_date] > NOW) ||
        (game[:first_release_date].nil? && !(game[:release_date_formats] || []).empty? && game[:release_date_formats].all?('TBD'))
    description += 'Unreleased video game'
  # Use the release year if the release date exists, otherwise skip it.
  elsif game[:first_release_date].nil?
    description += 'Video game'
  else
    # IGDB dates are midnight UTC, so use the UTC year, or a January 1 release
    # comes out a year early in timezones behind UTC.
    description += "#{Time.at(game[:first_release_date]).utc.year} video game"
  end
  # Add the platforms that the game supports, if any.
  description += " for #{game[:platforms].first(3).join(', ')}" unless game[:platforms].count.zero?
  # Add the names of the first 2 involved companies in the list.
  # A company is listed once per role, e.g. as both developer and publisher, and
  # IGDB sometimes has two entries for one company, e.g. "Neilo Inc" and
  # "Neilo Inc.".
  companies = game[:involved_companies].uniq { |name| name.strip.delete_suffix('.') }
  description += " by #{companies.first(2).join(' and ')}" unless companies.empty?
  # A company name can already end with one, e.g. "MicroProse Software, Inc."
  description += "." unless description.end_with?(".")

  entries << {
    id: game[:slug],
    title: game[:name],
    description: description,
    url: "https://www.igdb.com/games/#{game[:slug]}",
    type: "Q7889"
  }
end

# Create lines for the TSV file.
lines = [%w[id name desc url type].join("\t")]
lines += entries.map do |entry|
  entry.values_at(:id, :title, :description, :url, :type).join("\t")
end

File.write(File.join(File.dirname(__FILE__), 'igdb_mixnmatch.tsv'), lines.join("\n") + "\n")

