# IGDB

Scripts that work with a local dump of IGDB (the Internet Game Database) and Wikidata's IGDB game ID (P5794), and with Steam data.

## Steam, Epic Games Store and GOG IDs from IGDB

`igdb_store_ids_quickstatements.rb` generates QuickStatements batches that add these IDs to items with an IGDB game ID, using the store links on the IGDB game:

- Steam application ID (P1733)
- Epic Games Store ID (P6278)
- GOG application ID (P2725)

Steam IDs get a platform (P400) qualifier for each platform Steam lists, and the item gets distributed by (P750) Steam (Q337535), unless it already has it. Items getting an Epic or GOG ID likewise get P750 Epic Games Store (Q59510068) or GOG.com (Q1486288). P750 never gets platform qualifiers, and its reference is just inferred from (P3452) the store, e.g. `S3452 Q337535`.

Nothing here edits Wikidata or calls IGDB. The batches are for you to review and run in QuickStatements.

### Input

- The IGDB dump, `igdb_games.json`, downloaded with `igdb_dumper.rb` (see step 1).
- Every IGDB, Steam, Epic and GOG ID on Wikidata, plus the names of items with an IGDB ID, from QLever (see step 2).
- Steam's full app list (every app ID and name), to check Steam IDs against Steam's own names (see step 3).
- The platforms Steam lists for each candidate Steam app (see step 5).

Output goes to `data/`. `.json` and `.tsv` files are gitignored.

### Steps

Run these from this folder.

1. `ruby igdb_dumper.rb` downloads every game on IGDB into `igdb_games.json`. It needs `TWITCH_CLIENT_ID` and `TWITCH_CLIENT_SECRET`; see https://api-docs.igdb.com/#authentication. Skip this if the dump is recent enough.

2. Pull the Wikidata data from the Wikimedia Foundation's QLever server, which includes recent edits, such as items made by `create_new_games.rb`:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-store-ids.rq" -o data/wd-igdb-store-ids.tsv
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-names-query-next.rq" -o data/wd-igdb-names.tsv
   ```

   `wd-igdb-store-ids.rq` returns every non-deprecated P5794 value, and every P1733, P6278 and P2725 value of any rank, with its item. It also returns which Steam ID statements have a platform qualifier, and which items have P750 Steam. `wd-igdb-names-query-next.rq` returns the English and `mul` labels and aliases of every item with an IGDB ID.

   qlever.dev loads Wikidata from dumps, so it can be days or weeks behind. To use it anyway, send both queries to `https://qlever.dev/api/wikidata`, with `wd-igdb-names.rq` in place of `wd-igdb-names-query-next.rq`. That version uses QLever's `@en@rdfs:label` syntax, because the `FILTER(LANG(...))` version times out on qlever.dev, but query-next doesn't accept that syntax.

   If QLever fails while sending a result, it appends an error message to the incomplete file, and curl still exits successfully. The generator checks for that message and stops if it finds it. If it does, run the query again.

3. `STEAM_API_KEY=... ruby steam_app_list_dump.rb` downloads Steam's app list into `data/steam_app_list.jsonl`, using `IStoreService/GetAppList`. It pages through games, DLC and software at 50,000 apps per request, so it takes a few requests. It needs a Steam Web API key (free, from https://steamcommunity.com/dev/apikey), which is only sent to `api.steampowered.com` and isn't logged. Without the app list, the generator writes no Steam statements.

4. `ruby igdb_store_ids_quickstatements.rb data/wd-igdb-store-ids.tsv data/wd-igdb-names.tsv` writes:

   - `data/igdb-steam-ids.qs.tsv`, `data/igdb-epic-ids.qs.tsv`, `data/igdb-gog-ids.qs.tsv`: the batches, in the tab-separated (v1) QuickStatements syntax.
   - `data/igdb-store-ids-name-mismatches.tsv`: candidates to review, with the reason. Each row has its QuickStatements command, so approved rows can be copied into a batch.
   - `data/igdb-store-ids-skipped.tsv`: every other candidate that wasn't added, and why.
   - `data/igdb-steam-qualifiers.qs.tsv`: for items that already have the Steam ID IGDB links to, the platform qualifiers and P750 Steam they're missing. This also finishes a Steam batch that was only partly run.
   - `data/igdb-steam-ids-to-check.txt`: Steam app IDs whose platforms haven't been fetched. Steam candidates without platforms are skipped until step 5 is done.

5. `ruby steam_platforms_fetch.rb` fetches the platforms for the app IDs in `data/igdb-steam-ids-to-check.txt` into `data/steam_platforms.jsonl`, from Steam's `IStoreBrowseService/GetItems`, 100 apps per request. Only apps that aren't cached are fetched. `STEAM_API_KEY` is sent if it's set, but isn't required. Then run step 4 again.

In the review file, a row with several commands joins them with `||`, which QuickStatements reads as a line break.

Each ID statement gets a reference: stated in (P248) IGDB (Q20056333), the IGDB game ID it came from, and retrieved (P813) set to the day the dump was downloaded:

```
Q117809	P1733	"475100"	S248	Q20056333	S5794	"kalonline"	S813	+2026-11-14T00:00:00Z/11
```

### Where the IDs come from

| Store | IGDB external game source | IGDB website type | Value |
|---|---|---|---|
| Steam | 1 (uid and URL) | 13 | App ID, e.g. `211740` |
| Epic Games Store | 26 (URL) | 16 | Product slug from `/p/<slug>`, e.g. `thief-5bb95f` |
| GOG | 5 (URL) | 17 | `game/<slug>` from `/game/<slug>`, e.g. `game/thief_3` |

For Epic and GOG, IGDB's `uid` is an internal store ID, not the slug Wikidata uses, so those values come from the URLs. The GOG product ID property (P12727) isn't filled in.

### Matching rules

An item gets a store's ID only when:

- the item has no ID for that store yet, of any rank
- every IGDB ID on the item is in the dump, and together they link to exactly one ID for that store
- no other IGDB game links to that store ID. Shared IDs usually mean editions, bundles or DLC.
- the store ID isn't already on another item, and no other item in the batch would get it
- the ID matches the property's format constraint
- one of the item's English or `mul` labels or aliases matches the IGDB game's name
- for Epic and GOG, the store slug resembles the IGDB game's slug or name
- for Steam, Steam lists at least one platform for the app
- for Steam, the app ID is in Steam's app list, and Steam's name for it matches the IGDB name or one of the item's names. This catches IGDB linking a game to the wrong app, including its soundtrack, demo or a DLC, whose names differ.

The last three rules send candidates to the review file rather than skipping them.

Names are compared after removing ™, ® and ©, NFKC normalization, lowercasing, removing a trailing "(video game)", treating "&" as "and", and removing everything that isn't a letter or digit. Names of 8 or more characters also match within a Levenshtein distance of 2, if their lengths differ by no more than 2.

The slug check catches IGDB linking a game to a bundle (`cossacks_ii_anthology` for Cossacks II) or to an unrelated product. A slug resembles the game when, after removing Epic's 6-character hex suffix and all punctuation, it contains the IGDB slug or name, is contained in it, or is within a Levenshtein distance of 2. Some correct links fail this, like `silent-hunter-3` for Silent Hunter III, so check the review file.

## Platforms from Steam IDs

`steam_platforms_quickstatements.rb` generates a QuickStatements batch that adds platform (P400) statements to video games that have a Steam application ID (P1733) but no platform statement. The platforms come from what Steam lists for the app, so they're only ever Windows (Q1406), macOS (Q14116) and Linux (Q388).

### Steps

Run these from this folder.

1. Pull the items from QLever:

   ```sh
   curl -sS --compressed https://qlever.dev/api/wikidata -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-steam-no-platform.rq" -o data/wd-steam-no-platform.tsv
   ```

   `wd-steam-no-platform.rq` returns every instance of (P31) video game (Q7889) with a non-deprecated Steam ID and no P400 statement of any rank. Items that already have a platform are left alone.

2. `ruby steam_platforms_quickstatements.rb data/wd-steam-no-platform.tsv` writes `data/steam-platforms-ids-to-check.txt`, the Steam IDs whose platforms haven't been fetched yet.

3. `ruby steam_platforms_fetch.rb data/steam-platforms-ids-to-check.txt` fetches them into `data/steam_platforms.jsonl`, the same cache the IGDB store ID generator uses.

4. Run step 2 again. It writes:

   - `data/steam-platforms.qs.tsv`: the batch.
   - `data/steam-platforms-skipped.tsv`: items that weren't added, and why, for example because Steam didn't return the app.

Each statement is referenced with stated in (P248) Steam (Q337535), the Steam ID, and retrieved (P813) set to the day the platforms were fetched:

```
Q10840122	P400	Q1406	S248	Q337535	S1733	"1657240"	S813	+2026-11-15T00:00:00Z/11
```

An item with several Steam IDs gets the platforms of all of them, and each statement is referenced with every Steam ID that lists that platform.

### Platforms in Steam ID qualifiers but not on the item

`steam_platform_qualifier_quickstatements.rb` covers video games that already have a P400 statement, but are missing a platform that a platform qualifier on their Steam ID names. Nothing is edited.

1. Pull the items from query-next:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-steam-platform-qualifier-mismatch.rq" -o data/wd-steam-platform-qualifier-mismatch.tsv
   ```

   `wd-steam-platform-qualifier-mismatch.rq` returns every instance of (P31) video game (Q7889) with a non-deprecated Steam ID that has a Windows, macOS or Linux qualifier which isn't a main P400 value of any rank except deprecated. There's one row for each item and Steam ID.

2. `ruby steam_platform_qualifier_quickstatements.rb data/wd-steam-platform-qualifier-mismatch.tsv` writes `data/steam-platform-qualifier-ids-to-check.txt`, the Steam IDs whose platforms haven't been fetched yet.

3. `ruby steam_platforms_fetch.rb data/steam-platform-qualifier-ids-to-check.txt`.

4. Run step 2 again. It writes:

   - `data/steam-platform-qualifier.qs.tsv`: the batch.
   - `data/steam-platform-qualifier-skipped.tsv`: platforms that weren't added, and why.

A platform is only added when Steam still lists it for that app, so a qualifier that's out of date isn't copied. Statements are referenced the same way as above.

## New game candidates

`new_games_candidates.rb` lists released games that are on Steam and IGDB but not on Wikidata, most-reviewed on Steam first, as candidates for new items. Nothing is edited.

### Steps

Run these from this folder.

1. `ruby igdb_dumper.rb`, as above, if `igdb_games.json` isn't recent enough.

2. Pull every IGDB and Steam ID on Wikidata, of any rank and on any item, from the Wikimedia Foundation's QLever server:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-new-games-ids.rq" -o data/wd-new-games-ids.tsv
   ```

3. `ruby new_games_candidates.rb data/wd-new-games-ids.tsv` runs the IGDB and Wikidata checks and writes the candidates' Steam app IDs that aren't cached to `data/new-games-steam-ids-to-check.txt`.

4. `ruby steam_store_details_fetch.rb` fetches each of those apps' type, release information, review summary, developers and publishers into `data/steam_store_details.jsonl`, from `IStoreBrowseService/GetItems`, 100 apps per request. `STEAM_API_KEY` is sent if it's set, but isn't required. Delete the cache to refresh review counts.

5. Run step 3 again. It writes:

   - `data/new-games-candidates.tsv`: the candidates, with Steam's review count, percent positive, name, release date, developers and publishers, and links to Steam and IGDB. `name_match` is `no` when Steam's name doesn't match IGDB's, and `early_access` is `yes` for early access games.
   - `data/new-games-skipped.tsv`: games that passed the IGDB and Wikidata checks but not the Steam ones, and why.

   `--min-reviews N` changes the minimum number of Steam reviews (default 200).

### Rules

An IGDB game is a candidate only when:

- it's a main game with a first release date that has passed, and its IGDB status isn't alpha, beta, cancelled or rumored
- it links to exactly one Steam app, and no other IGDB game links to that app
- no Wikidata item has its IGDB ID or the Steam app ID, of any rank
- Steam returns the app, it's visible, and its type is game, not DLC, a demo, software, etc.
- it isn't "coming soon" on Steam, and its first Steam release date, including early access, has passed
- it has at least 200 Steam reviews, as a stand-in for notability
- its Steam name only has Latin letters, so names in Chinese, Japanese, Korean, Cyrillic, etc. are left out
- neither its Steam nor its IGDB name has the word "beta" or "playtest"

### Creating the items

`create_new_games.rb` creates an item for each row of `data/new-games-candidates.tsv`, so delete the rows you don't want first. It logs in with `WIKIDATA_USERNAME` and `WIKIDATA_PASSWORD`.

First download every IGDB and Steam ID on Wikidata again (step 2 above), and the en and `mul` labels and aliases of every video game, so both include items created since the last run:

```sh
curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
  --data-urlencode "query@wd-new-games-ids.rq" -o data/wd-new-games-ids.tsv
curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
  --data-urlencode "query@wd-video-game-names.rq" -o data/wd-video-game-names.tsv
```

Then:

```sh
ruby create_new_games.rb --dry-run --limit 5   # prints the item JSON, needs no credentials
WIKIDATA_USERNAME=... WIKIDATA_PASSWORD=... ruby create_new_games.rb --limit 5
```

Each item gets en and `mul` labels from the IGDB name, the en description "<year> video game" (the earliest of the IGDB and Steam release years), instance of (P31) video game (Q7889), the IGDB game ID (P5794) with the IGDB numeric game ID (P9043) as a qualifier, the Steam application ID (P1733) with platform qualifiers, distributed by (P750) Steam, distribution format (P437) digital distribution (Q269415), and a platform (P400) statement for each platform Steam lists. The IDs are referenced like the IGDB batches above, the platforms like the Steam platform batch, and P750 and P437 with inferred from (P3452) Steam.

It skips games where an item in `data/wd-new-games-ids.tsv` already has the Steam or IGDB ID, or where the IGDB or Steam name matches a video game's label or alias in `data/wd-video-game-names.tsv`, after normalizing both the way the other scripts compare names. A name match may be a different game with the same name, so check the skipped file. Missing Steam platforms are fetched first, and games without any are skipped. Created items go to `data/new-games-created.tsv`, which reruns skip, and skipped games go to `data/new-games-create-skipped.tsv`.

Each run's edits form one [EditGroup](https://editgroups.toolforge.org/), linked from the edit summary, so the whole run can be reviewed or undone at once. The script prints the group's URL when it starts. Pass `--edit-group ID` with an earlier run's ID to add to that group, for example after stopping a run partway.

### Adding Epic and GOG IDs to the new items

Once query-next has the new items, follow steps 2–4 of [Steam, Epic Games Store and GOG IDs from IGDB](#steam-epic-games-store-and-gog-ids-from-igdb), then run `ruby epic_slugs_check.rb`. To keep only the lines for the items that were just created:

```sh
for f in igdb-epic-ids.resolved igdb-gog-ids; do
  awk -F'\t' 'NR==FNR { if (FNR > 1) q[$3]; next } $1 in q' \
    data/new-games-created.tsv data/$f.qs.tsv > data/$f.new-items.qs.tsv
done
```

To check that query-next has all of them, this prints how many created items are in the IGDB ID download:

```sh
awk -F'\t' 'NR==FNR { if (FNR > 1) q["<http://www.wikidata.org/entity/" $3 ">"]; next }
  $1 in q { seen[$1] } END { print length(seen) }' \
  data/new-games-created.tsv data/wd-igdb-store-ids.tsv
```

## Publication dates where IGDB and Steam agree

`igdb_steam_release_quickstatements.rb` generates a QuickStatements batch that adds publication date (P577) statements to video games with an IGDB game ID and a Steam application ID but no publication date, when IGDB's first release date and Steam's release date are the same day.

### Steps

Run these from this folder.

1. Pull the items from query-next, so items created recently are included:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-steam-no-date.rq" -o data/wd-igdb-steam-no-date.tsv
   ```

   `wd-igdb-steam-no-date.rq` returns every instance of (P31) video game (Q7889) with a non-deprecated IGDB ID and Steam ID, and no P577 statement of any rank.

2. `ruby igdb_steam_release_quickstatements.rb data/wd-igdb-steam-no-date.tsv` writes `data/release-dates-steam-ids-to-check.txt`, the Steam IDs whose release information hasn't been fetched yet.

3. `ruby steam_release_fetch.rb data/release-dates-steam-ids-to-check.txt` fetches them into `data/steam_release.jsonl`, 100 apps per request. `STEAM_API_KEY` is sent if it's set, but isn't required.

4. Run step 2 again. It writes:

   - `data/igdb-steam-release-dates.qs.tsv`: the batch.
   - `data/igdb-steam-release-dates-review.tsv`: near misses to check by hand, with both dates.
   - `data/igdb-steam-release-dates-skipped.tsv`: every other item, and why.

Each statement gets two references, one from each source. They're written as two commands for the same statement, which QuickStatements merges into one statement:

```
Q142311960	P577	+2026-05-27T00:00:00Z/11	S248	Q20056333	S5794	"tbh-task-bar-hero"	S813	+2026-11-14T00:00:00Z/11
Q142311960	P577	+2026-05-27T00:00:00Z/11	S248	Q337535	S1733	"3678970"	S813	+2026-11-28T00:00:00Z/11
```

Games currently in early access on Steam get the qualifier object of statement has role (P3831) early access (Q17042291).

### Rules

An item gets a date only when:

- it has exactly one IGDB ID and one Steam ID
- the IGDB game is in the dump, has a first release date, and links to that Steam app
- Steam returns the app, it isn't "coming soon", and it has a release date
- neither date is in the future
- Steam has no earlier "original release date", which is a release outside Steam, for example on consoles
- Steam has no "original Steam release date", which is usually the start of early access for a game that has since left it. These go to the review file, because it's unclear which date is the publication date.
- IGDB's date is the same day as Steam's, in UTC or in US Pacific time

Steam stores the release as a timestamp, which can fall on different days in different time zones. IGDB's dates agree with Steam's UTC day for some games and its Pacific day for others, so either counts, and the statement uses IGDB's date. Dates that are otherwise a day apart go to the review file.

## Godot games from SteamDB

`steamdb_engine_quickstatements.rb` adds software engine (P408) Godot (Q16972633) to video games whose Steam ID is in SteamDB's list of Godot games. SteamDB detects the engine from the game's files.

### Steps

1. Open https://steamdb.info/tech/Engine/Godot/ with the "Games only" filter, show every row, and save the page as HTML.

2. Pull every Steam ID on Wikidata, with each item's P31 and P408 values:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-steam-engines.rq" -o data/wd-steam-engines.tsv
   ```

3. `ruby steamdb_engine_quickstatements.rb ~/Desktop/games-using-godot-on-steam.html data/wd-steam-engines.tsv [YYYY-MM-DD]` writes:

   - `data/steamdb-godot.qs.tsv`: the batch.
   - `data/steamdb-godot-skipped.tsv`: games that weren't edited, and why.

   The date is the retrieved date for the references. It defaults to the HTML file's modification date.

Each statement is referenced the way earlier SteamDB-sourced P408 statements on Wikidata are, with a retrieved date added. An item with several Steam IDs on the list gets one reference for each:

```
Q123	P408	Q16972633	S248	Q111496405	S854	"https://steamdb.info/app/1942280/info/"	S813	+2026-12-01T00:00:00Z/11
```

Only the table rows are read. The page header also links to "popular today" apps, which have nothing to do with Godot.

An item is skipped when its Steam ID is in `EXCLUDED_STEAM_IDS` (games SteamDB lists by mistake, such as Space Engineers, and collections and anthologies of separate games), when its name matches `TEST_APP_NAME` (test releases, playtests and test apps), when it already has P408 Godot, when it has any other P408 value (a different engine, a Godot fork or a custom engine), when it isn't an instance of (P31) video game (Q7889), or when its Steam ID is on more than one item.

## IGDB company IDs on developers

`igdb_company_ids_quickstatements.rb` adds IGDB company IDs (P9650) to video game developers, by comparing games' developers on Wikidata and IGDB.

### Steps

1. `TWITCH_CLIENT_ID=... TWITCH_CLIENT_SECRET=... ruby igdb_company_dumper.rb` dumps every IGDB company into `igdb_companies.json`, with the slug and name of every game it developed. It's the same dump `igdb_company_mixnmatch_generator.rb` uses.

2. Pull every developer of every game with an IGDB ID, with the developer's IGDB company ID if it has one, and the developers' labels and aliases:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-game-developers-all.rq" -o data/wd-igdb-game-developers-all.tsv
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-developer-names.rq" -o data/wd-igdb-developer-names.tsv
   ```

   `wd-igdb-developer-names.rq` returns labels and aliases in every language, because some studios (Japanese ones especially) have their romanized name only in a language other than English.

3. `ruby igdb_company_ids_quickstatements.rb igdb_companies.json data/wd-igdb-game-developers-all.tsv data/wd-igdb-developer-names.tsv` writes:

   - `data/igdb-company-ids.qs.tsv`: the batch.
   - `data/igdb-company-ids-review.tsv`: pairs that didn't pass, with the IGDB name, the developer's Wikidata names, how well they matched, and why.

Each ID is referenced with stated in (P248) IGDB (Q20056333) and retrieved (P813) set to the day `igdb_companies.json` was dumped:

```
Q116040686	P9650	"blender-games"	S248	Q20056333	S813	+2026-12-02T00:00:00Z/11
```

`wd-igdb-company-coverage.rq` counts the items with an IGDB company ID, the items with an IGDB game ID, and how many of those have no developer, and `wd-igdb-game-developers.rq` lists the games whose developer already has an IGDB company ID. Neither is needed for the batch.

### Matching rules

A game votes for a pair when it has exactly one developer on Wikidata (not counting "unknown value") and exactly one on IGDB. A pair goes in the batch when:

- at least two games vote for it,
- at least 90% of the votes for the Wikidata developer are for this IGDB company, and at least 90% of the votes for the IGDB company are for this developer. A few strays are usually ports or mistakes. More mean the developer is split across several IGDB companies (Konami and its studios) or the other way around,
- the developer has no IGDB company ID yet, and no other item has this one,
- the IGDB name matches one of the developer's labels or aliases, in any language. Names are compared without case, accents, punctuation, spaces, legal suffixes like "Inc.", "Ltd." and "S.p.A.", or a "Games" or "Studio" at the end. So "Sukeban" matches "Sukeban Games", but "Games Incubator" doesn't match "Incubator Games".

The name check mostly catches developers that are people on Wikidata and their company on IGDB (Llamasoft and Jeff Minter), and different companies. Names that only match without words like "Entertainment", "Interactive" or "Digital" go in the review file as a `loose name match`, since those also match a parent company with its subsidiary ("Konami Digital Entertainment").

The review file leaves out stray votes for developers and companies that are already paired, on Wikidata or in the batch.

## Developers from IGDB

`igdb_developers_quickstatements.rb` adds developer (P178) statements to items with an IGDB game ID and no developer, from the companies IGDB lists as the game's developers.

### Steps

1. Dump the IGDB companies as in step 1 above.

2. Pull every IGDB company ID on Wikidata, and every item with an IGDB game ID and no developer:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-company-ids.rq" -o data/wd-igdb-company-ids.tsv
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-games-no-developer.rq" -o data/wd-igdb-games-no-developer.tsv
   ```

3. `ruby igdb_developers_quickstatements.rb igdb_companies.json data/wd-igdb-company-ids.tsv data/wd-igdb-games-no-developer.tsv` writes:

   - `data/igdb-developers.qs.tsv`: the batch.
   - `data/igdb-developers-skipped.tsv`: games that weren't edited, and why.
   - `data/igdb-developers-unmapped-companies.tsv`: the IGDB companies with no item that kept games out of the batch, most games first. These are the ones worth matching next, in Mix'n'match or with `igdb_company_ids_quickstatements.rb`.

Each statement is referenced like the IGDB ID batches:

```
Q211007	P178	Q11333792	S248	Q20056333	S5794	"last-bullet"	S813	+2026-12-02T00:00:00Z/11
```

### Rules

A game is only edited when every one of its IGDB developers has exactly one item with that IGDB company ID, so no game gets a partial list of developers. Games with several IGDB IDs are skipped unless all of them list the same developers. When two IGDB companies are on the same item, the game gets that developer once.

Check the batch with `igdb_batch_check.rb` before running it.

## Checking batches

`igdb_batch_check.rb` checks the developer and IGDB company ID batches against the items' instance of (P31) values and names, and writes a copy of each batch without the statements that fail.

### Steps

1. Pull the P31 values of every item with an IGDB game or company ID, and the names of every item with an IGDB game ID:

   ```sh
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-types.rq" -o data/wd-igdb-types.tsv
   curl -sS --compressed https://query-next.wikidata.org/sparql -H 'Accept: text/tab-separated-values' \
     --data-urlencode "query@wd-igdb-names-query-next.rq" -o data/wd-igdb-names.tsv
   ```

   `wd-igdb-types.rq` also returns whether each P31 value is a subclass of video game (Q7889), organization (Q43229) or human (Q5).

2. `ruby igdb_batch_check.rb data/wd-igdb-types.tsv data/wd-igdb-names.tsv igdb_companies.json data/igdb-developers.qs.tsv data/igdb-company-ids.qs.tsv` writes:

   - `data/igdb-developers.checked.qs.tsv` and `data/igdb-company-ids.checked.qs.tsv`: the statements that passed. Run these instead of the originals.
   - `data/igdb-batch-check.tsv`: every check that failed, with the item's P31 values or both names.

### Rules

- Developer (P178) statements: the game must be a video game, the developer an organization or a human, and the IGDB game's name must match one of the game's English or `mul` labels or aliases. The IGDB game is the one in the statement's reference, and its name comes from `igdb_companies.json`, which unlike `igdb_games.json` has DLC and ports. Names are compared without case, accents, punctuation, spaces or trademark symbols, "&" counts as "and", and the Roman numerals II to IX count as 2 to 9. "I" and "X" don't, since "I" is also a word and "Mega Man X" isn't "Mega Man 10". If any of a game's developer statements fails, all of them are dropped.
- IGDB company ID (P9650) statements: the item must be an organization or a human.

"Is a video game" and so on means one of the item's P31 values is that class or a subclass of it. A game with no English or `mul` label fails the name check.

The failures are mostly worth fixing on Wikidata: an IGDB game ID on the item for a different edition, or for the physical pinball machine a Pinball Arcade table is based on, and items with no P31.
