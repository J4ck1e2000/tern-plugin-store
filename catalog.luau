--!strict
-- Pure catalog helpers: parse Awesome Tern's list.yml + metadata.json, normalize
-- installation sources, and format dates and counts for the store UI. No I/O.

local C = {}

type RawEntry = {
	fields: { [string]: string },
	top: { indent: number, title: string },
	leaf: { indent: number, title: string },
}

type MetaInfo = {
	stars: number,
	pushed: string,
	status: string?,
	screenshot: string?,
}

function C.trim(s: string): string
	local out = string.match(s, "^%s*(.-)%s*$")
	return out or s
end

function C.plain(s: string): string
	local out = string.gsub(s, "`", "")
	out = string.gsub(out, "[\r\n]+", " ")
	return C.trim(out)
end

function C.first_lines(text: string, n: number): string
	local out: { string } = {}
	for line in string.gmatch(text, "[^\n]+") do
		table.insert(out, line)
		if #out == n then
			break
		end
	end
	return table.concat(out, "\n")
end

local function scalar(raw: string): string
	local s = C.trim(raw)
	if #s >= 2 then
		local first = string.sub(s, 1, 1)
		local last = string.sub(s, -1)
		if first == "'" and last == "'" then
			local inner = string.sub(s, 2, -2)
			local out = string.gsub(inner, "''", "'")
			return out
		elseif first == '"' and last == '"' then
			local inner = string.sub(s, 2, -2)
			local out = string.gsub(inner, '\\"', '"')
			out = string.gsub(out, "\\\\", "\\")
			return out
		end
	end
	return s
end

local function percent_decode(s: string): string
	local out = string.gsub(s, "%%(%x%x)", function(hex: string): string
		local value = tonumber(hex, 16) or 0
		return string.char(value)
	end)
	return out
end

-- "github.com/OWNER/REPO[/PATH]" for a direct repository or a /tree/ folder URL.
local function parse_source(url: string, repo_field: any): (string?, string?, string?)
	local owner, repo = string.match(url, "^https://github%.com/([^/]+)/([^/]+)/?$")
	if owner and repo then
		repo = string.gsub(repo, "%.git$", "")
		local slug = owner .. "/" .. repo
		return "github.com/" .. slug, slug, ""
	end
	local o, r, path = string.match(url, "^https://github%.com/([^/]+)/([^/]+)/tree/[^/]+/(.+)$")
	if o and r and path then
		local slug = if type(repo_field) == "string" and repo_field ~= "" then repo_field else o .. "/" .. r
		path = percent_decode(path)
		path = string.gsub(path, "^/+", "")
		path = string.gsub(path, "/+$", "")
		if path == "" then
			return nil, nil, nil
		end
		return "github.com/" .. slug .. "/" .. path, slug, path
	end
	return nil, nil, nil
end

local function github_parts(url: string?): (string?, string?)
	if type(url) ~= "string" then
		return nil, nil
	end
	local u = C.trim(url)
	u = string.gsub(u, "^https?://", "")
	u = string.gsub(u, "^ssh://[^@]+@", "")
	u = string.gsub(u, "^git@", "")
	local owner, repo = string.match(u, "^github%.com[:/]([^/]+)/([^/]+)")
	if not owner or not repo or owner == "" then
		return nil, nil
	end
	repo = string.gsub(repo, "%.git$", "")
	if repo == "" then
		return nil, nil
	end
	return owner, repo
end

-- "github.com/OWNER/REPO[/PATH]" for a repository URL and an optional subpath.
function C.github_source(url: string?, path: string?): string?
	local owner, repo = github_parts(url)
	if not owner or not repo then
		return nil
	end
	local source = "github.com/" .. owner .. "/" .. repo
	if type(path) == "string" and path ~= "" then
		local p = string.gsub(path, "^/+", "")
		p = string.gsub(p, "/+$", "")
		if p ~= "" then
			source ..= "/" .. p
		end
	end
	return source
end

function C.normalize_source_key(url: string?, path: string?): string?
	local owner, repo = github_parts(url)
	if not owner or not repo then
		return nil
	end
	local key = string.lower(owner .. "/" .. repo)
	if type(path) == "string" and path ~= "" then
		local p = string.gsub(path, "^/+", "")
		p = string.gsub(p, "/+$", "")
		if p ~= "" then
			key ..= "/" .. string.lower(p)
		end
	end
	return key
end

-- Days since 1970-01-01 for a civil date (Howard Hinnant's algorithm).
local function days_from_civil(year: number, month: number, day: number): number
	if month <= 2 then
		year -= 1
	end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * (if month > 2 then month - 3 else month + 9) + 2) // 5 + day - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	return era * 146097 + doe - 719468
end

function C.date_epoch(date: string): number?
	local y, m, d = string.match(date, "^(%d%d%d%d)%-(%d%d)%-(%d%d)")
	if not (y and m and d) then
		return nil
	end
	return days_from_civil(tonumber(y) or 1970, tonumber(m) or 1, tonumber(d) or 1) * 86400
end

function C.age_date(date: string): string
	local epoch = C.date_epoch(date)
	if not epoch then
		return ""
	end
	local days = math.max(0, (os.time() - epoch) // 86400)
	if days < 1 then
		return "today"
	elseif days < 14 then
		return tostring(days) .. "d ago"
	elseif days < 60 then
		return tostring(days // 7) .. "w ago"
	elseif days < 365 then
		return tostring(days // 30) .. "mo ago"
	end
	return tostring(days // 365) .. "y ago"
end

function C.relative_time(t: number?): string
	if not t or t <= 0 then
		return ""
	end
	local seconds = math.max(0, os.time() - t)
	if seconds < 60 then
		return "just now"
	elseif seconds < 3600 then
		return tostring(seconds // 60) .. "m ago"
	elseif seconds < 86400 then
		return tostring(seconds // 3600) .. "h ago"
	elseif seconds < 86400 * 30 then
		return tostring(seconds // 86400) .. "d ago"
	end
	return tostring(seconds // (86400 * 30)) .. "mo ago"
end

function C.compact_stars(stars: number): string
	if stars >= 1000 then
		return string.format("%.1fk", stars / 1000)
	end
	return tostring(stars)
end

function C.query_terms(query: string): { string }
	local terms: { string } = {}
	for term in string.gmatch(string.lower(query), "%S+") do
		table.insert(terms, term)
	end
	return terms
end

function C.matches(haystack: string, terms: { string }): boolean
	for _, term in terms do
		if not string.find(haystack, term, 1, true) then
			return false
		end
	end
	return true
end

-- Higher when the query matches the name more closely; 0 when any term is
-- missing from the searchable fields. `terms` comes from `C.query_terms`.
function C.relevance(
	terms: { string },
	name: string,
	description: string,
	repo: string,
	section: string,
	query: string
): number
	if #terms == 0 then
		return 0
	end
	local n = string.lower(name)
	local d = string.lower(description)
	local r = string.lower(repo)
	local s = string.lower(section)
	local hay = n .. " " .. d .. " " .. r .. " " .. s
	for _, term in terms do
		if not string.find(hay, term, 1, true) then
			return 0
		end
	end
	local phrase = string.lower(C.trim(query))
	local score = 0
	if phrase ~= "" then
		if n == phrase then
			score += 1000
		elseif string.sub(n, 1, #phrase) == phrase then
			score += 400
		elseif string.find(n, phrase, 1, true) then
			score += 200
		end
		if string.find(d, phrase, 1, true) then
			score += 30
		end
		if string.find(r, phrase, 1, true) then
			score += 15
		end
		if string.find(s, phrase, 1, true) then
			score += 10
		end
	end
	for _, term in terms do
		if n == term then
			score += 80
		elseif string.sub(n, 1, #term) == term then
			score += 40
		elseif string.find(n, term, 1, true) then
			score += 25
		end
		if string.find(d, term, 1, true) then
			score += 8
		end
		if string.find(r, term, 1, true) then
			score += 4
		end
		if string.find(s, term, 1, true) then
			score += 3
		end
	end
	return score
end

-- Splits `text` into runs, marking runs that contain any of `terms`
-- (case-insensitive) so the view can highlight search matches.
function C.segments(text: string, terms: { string }): { { text: string, hit: boolean } }
	local out: { { text: string, hit: boolean } } = {}
	if #terms == 0 or text == "" then
		table.insert(out, { text = text, hit = false })
		return out
	end
	local lower = string.lower(text)
	local cursor = 1
	local length = #text
	while cursor <= length do
		local best_start: number? = nil
		local best_end: number? = nil
		for _, term in terms do
			if term ~= "" then
				local first, last = string.find(lower, term, cursor, true)
				if first and last then
					if not best_start or first < best_start or (first == best_start and last > (best_end or 0)) then
						best_start = first
						best_end = last
					end
				end
			end
		end
		if not best_start or not best_end then
			table.insert(out, { text = string.sub(text, cursor), hit = false })
			break
		end
		if best_start > cursor then
			table.insert(out, { text = string.sub(text, cursor, best_start - 1), hit = false })
		end
		table.insert(out, { text = string.sub(text, best_start, best_end), hit = true })
		cursor = best_end + 1
	end
	return out
end

local function parse_list(text: string): { RawEntry }
	local sections: { { indent: number, title: string } } = {}
	local raw_entries: { RawEntry } = {}
	local current: RawEntry? = nil
	for raw_line in string.gmatch(text .. "\n", "([^\n]*)\n") do
		local line = string.gsub(raw_line, "\r$", "")
		local trimmed = C.trim(line)
		if trimmed ~= "" and string.sub(trimmed, 1, 1) ~= "#" then
			local title_indent, title = string.match(line, "^(%s*)%- title:%s*(.-)%s*$")
			if title_indent then
				local indent = #title_indent
				while #sections > 0 and sections[#sections].indent >= indent do
					table.remove(sections)
				end
				table.insert(sections, { indent = indent, title = scalar(title) })
				current = nil
			else
				local name_indent, name = string.match(line, "^(%s*)%- name:%s*(.-)%s*$")
				if name_indent and #sections > 0 then
					current = {
						fields = { name = scalar(name) },
						top = sections[1],
						leaf = sections[#sections],
					}
					table.insert(raw_entries, current)
				else
					local key, value = string.match(line, "^%s+([%a_]+):%s*(.-)%s*$")
					if key and current then
						current.fields[key] = scalar(value)
					end
				end
			end
		end
	end
	return raw_entries
end

-- Returns the installable catalog entries in source order, enriched with the
-- repository stats and screenshots metadata.json provides.
function C.parse_catalog(text: string, meta: any): { any }
	local raw_entries = parse_list(text)
	local meta_by_lower: { [string]: any } = {}
	if type(meta) == "table" then
		for key, value in pairs(meta) do
			if type(key) == "string" and type(value) == "table" then
				meta_by_lower[string.lower(key)] = value
			end
		end
	end

	local entries: { any } = {}
	local seen: { [string]: boolean } = {}
	for _, raw in raw_entries do
		local fields = raw.fields
		local name = fields.name
		local url = fields.url
		if fields.kind == "plugin" and type(name) == "string" and type(url) == "string" then
			local source, repo_slug, subpath = parse_source(url, fields.repo)
			if source and repo_slug then
				local key = string.lower(repo_slug)
				if subpath ~= "" then
					key ..= "/" .. string.lower(subpath)
				end
				if not seen[key] then
					seen[key] = true
					local meta_key = if type(fields.repo) == "string" and fields.repo ~= "" then fields.repo else repo_slug
					local info: any = meta[meta_key] or meta_by_lower[string.lower(meta_key)]
					local stars = if type(info) == "table" then tonumber(info.stars) or 0 else 0
					local pushed = if type(info) == "table" and type(info.pushed) == "string" then info.pushed else ""
					local status = if type(info) == "table" and type(info.status) == "string" then info.status else nil
					local screenshot: string? = nil
					local explicit = fields.screenshot
					if type(explicit) == "string" and explicit ~= "" and explicit ~= "none" then
						if string.sub(explicit, 1, 8) == "https://" then
							screenshot = explicit
						end
					elseif type(info) == "table" and type(info.screenshots) == "table" then
						local shots = info.screenshots
						local candidate = shots[subpath]
						if type(candidate) ~= "string" and subpath == "" then
							candidate = shots[""]
						end
						if type(candidate) == "string" and string.sub(candidate, 1, 8) == "https://" then
							screenshot = candidate
						end
					end
					local category = raw.top.title
					local subcategory = if raw.leaf ~= raw.top then raw.leaf.title else ""
					local section_path = if subcategory ~= "" then category .. " / " .. subcategory else category
					local clean_name = C.plain(name)
					local clean_desc = C.plain(fields.description or "")
					table.insert(entries, {
						key = key,
						row_key = "p-" .. string.sub(tern.sha256(key), 1, 10),
						source = source,
						name = clean_name,
						description = clean_desc,
						url = url,
						repo_label = repo_slug,
						category = category,
						subcategory = subcategory,
						section_path = section_path,
						stars = stars,
						pushed = pushed,
						pushed_at = C.date_epoch(pushed) or 0,
						status = status,
						screenshot = screenshot,
						search_text = string.lower(
							clean_name
								.. " "
								.. clean_desc
								.. " "
								.. repo_slug
								.. " "
							.. section_path
							.. " "
							.. key
						),
					})
				end
			end
		end
	end
	return entries
end

return C
