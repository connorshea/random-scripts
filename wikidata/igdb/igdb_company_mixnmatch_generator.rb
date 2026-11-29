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

# An array of hashes with the necessary data.
entries = []
igdb_companies.each do |company|
  # Generate a description based on the data we have.
  description = 'Video game'
  if !company[:developed].empty? && !company[:published].empty?
    description += ' developer and publisher'
  elsif !company[:developed].empty?
    description += ' developer'
  elsif !company[:published].empty?
    description += ' publisher'
  else
    description += ' company'
  end
  # Use the developed games if they exist, otherwise skip it.
  if !company[:developed].empty? && !company[:published].empty?
    description += " that developed #{company[:developed].join(', ')} and published #{company[:published].join(', ')}"
  elsif !company[:developed].empty?
    description += " that developed #{company[:developed].join(', ')}"
  elsif !company[:published].empty?
    description += " that published #{company[:published].join(', ')}"
  end
  description += "."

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

