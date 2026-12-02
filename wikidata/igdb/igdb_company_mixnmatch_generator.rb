require 'json'

# Generate a Mix'n'match catalog from the IGDB company data dump.

# Mix'n'match identifies columns by the header row, which it requires. See
# https://meta.wikimedia.org/wiki/Mix%27n%27match/Import. The columns are:
# - id: the IGDB slug, unique within the catalog
# - name: also used for the search in Mix'n'match
# - desc: at most 255 characters
# - url: the IGDB page, so links don't depend on the catalog's property
# - type: an item ID, e.g. "Q5"

igdb_companies = JSON.load(File.open(File.join(File.dirname(__FILE__), 'igdb_companies.json'))).map do |game|
  game.transform_keys(&:to_sym)
end

puts "#{igdb_companies.count} companies!"

MAX_DESCRIPTION_LENGTH = 255

# "Video game developer and publisher that developed A, B and published C."
# When both lists are the same, "...that developed and published A, B." IGDB
# can list two games with the same name, so names are deduped. A game name can
# already end with a period, and the description doesn't get a second one.
def company_description(developed, published)
  role =
    if developed.any? && published.any? then 'developer and publisher'
    elsif developed.any? then 'developer'
    elsif published.any? then 'publisher'
    else 'company'
    end
  parts = []
  if developed.any? && developed == published
    parts << "developed and published #{developed.join(', ')}"
  else
    parts << "developed #{developed.join(', ')}" if developed.any?
    parts << "published #{published.join(', ')}" if published.any?
  end
  description = "Video game #{role}"
  description += " that #{parts.join(' and ')}" if parts.any?
  description.end_with?('.') ? description : "#{description}."
end

# An array of hashes with the necessary data.
entries = []
igdb_companies.each do |company|
  # The slug is the catalog ID and the URL, so an entry without one (IGDB has a
  # company named "-") can't be listed.
  next if company[:slug].to_s.strip.empty?

  developed = company[:developed].map(&:strip).uniq
  published = company[:published].map(&:strip).uniq
  description = company_description(developed, published)
  # Mix'n'match cuts descriptions at 255 characters, so drop games from the end
  # of the longer list until it fits, and as a last resort cut the text.
  while description.length > MAX_DESCRIPTION_LENGTH && (developed.size + published.size) > 2
    developed.size >= published.size ? developed.pop : published.pop
    description = company_description(developed, published)
  end
  description = "#{description[0, MAX_DESCRIPTION_LENGTH - 1]}…" if description.length > MAX_DESCRIPTION_LENGTH

  entries << {
    id: company[:slug],
    title: company[:name],
    description: description,
    url: "https://www.igdb.com/companies/#{company[:slug]}",
    type: "Q210167"
  }
end

# Create lines for the TSV file.
lines = [%w[id name desc url type].join("\t")]
lines += entries.map do |entry|
  entry.values_at(:id, :title, :description, :url, :type).join("\t")
end

File.write(File.join(File.dirname(__FILE__), 'igdb_company_mixnmatch.tsv'), lines.join("\n") + "\n")

