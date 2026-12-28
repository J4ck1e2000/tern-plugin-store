--!strict
-- Plugin Store: browse the Awesome Tern catalog, inspect screenshots and
-- metadata, and install, update, remove or unlink plugins with Tern's CLI.
--
-- Keys: ↑/↓ (or j/k), Home/End, PageUp/PageDown move; Enter opens details on a
-- narrow pane; i installs the selected plugin; / searches; Tab switches
-- between Discover and Installed; r refreshes; Esc closes a menu, leaves
-- search, returns from details or clears the query.

local catalog = require("./catalog")
local ui = tern.ui

local LIST_URL = "https://raw.githubusercontent.com/theblazehen/awesome-tern/main/list.yml"
local META_URL = "https://raw.githubusercontent.com/theblazehen/awesome-tern/main/metadata.json"
local SOURCE_URL = "https://github.com/theblazehen/awesome-tern"
local CACHE_KEY = "catalog.v2"
local CACHE_VERSION = 2
local MAX_QUERY_BYTES = 160
local MAX_IMAGE_BYTES = 8 * 1024 * 1024
local CLI_TIMEOUT_MS = 120000
local REMOTE_TIMEOUT_MS = 15000
local REMOTE_TTL = 300
local CATALOG_REFRESH_CHECK_MS = 15 * 60 * 1000
local CATALOG_TTL = 30 * 60
local UPDATE_CHECK_S = 24 * 60 * 60
local UPDATE_FETCH_TIMEOUT_MS = 10 * 1000
local UPDATE_INSTALL_TIMEOUT_MS = 120 * 1000
local UPDATE_SOURCE = "github.com/J4ck1e2000/tern-plugin-store"
local UPDATE_MANIFEST_URL = "https://raw.githubusercontent.com/J4ck1e2000/tern-plugin-store/main/plugin.toml"
local UPDATE_CHECKED_KEY = "update_checked_at"
local UPDATE_LATEST_KEY = "update_latest"
local UPDATE_DISMISSED_KEY = "update_dismissed"

local LIST_PREFIX = "main.body.listpane.list."
local SEARCH_ID = "main.toolbar.search"
local TABS_ID = "main.toolbar.tabs"
local CATEGORY_ID = "main.toolbar.category"
local SORT_ID = "main.toolbar.sort"
local INSTALLED_SORT_ID = "main.toolbar.installed-sort"
local SELF_ID = "plugin-store"

local SORT_OPTIONS = {
	{ "stars", "Most stars" },
	{ "updated", "Recently updated" },
	{ "name", "Name" },
}
local SORT_LABEL: { [string]: string } = {
	stars = "Most stars",
	updated = "Recently updated",
	name = "Name",
}
local INSTALLED_SORT_OPTIONS = {
	{ "outdated", "Outdated first" },
	{ "name", "Name" },
}
local INSTALLED_SORT_LABEL: { [string]: string } = {
	outdated = "Outdated first",
	name = "Name",
}
local COPY_LABELS: { [string]: string } = {
	source = "source",
	commit = "commit",
	checkout = "checkout path",
	location = "plugin path",
}

type Problem = { tone: string, text: string, detail: string? }

type ImageState = { loading: boolean?, blob: string?, failed: boolean? }

type Busy = {
	op: string,
	key: string,
	name: string,
	plugin_id: string?,
	source_key: string?,
	started: number,
	total: number?,
	done: number?,
}

type RemoteHead = {
	checking: boolean?,
	failed: boolean?,
	commit: string?,
	checked_at: number,
}

type UpdateJob = {
	plugin_id: string,
	name: string,
	source: string,
	from_commit: string?,
	to_commit: string?,
}

type TabQuery = { text: string, cursor: number }

type Confirm = {
	act: string,
	key: string,
	plugin_id: string,
	name: string,
}

type ErrorInfo = { title: string, detail: string?, full: string?, retry: string? }

type RetryOp = { argv: { string }, busy: Busy, update_all: boolean? }

type ProcRun = {
	child: any,
	stdout: string,
	cancelled: boolean?,
	cancelling: boolean?,
	timed_out: boolean?,
	cancel: (() -> ())?,
}

type Finished = {
	status: number,
	stdout: string,
	stderr: string,
	timed_out: boolean,
	cancelled: boolean,
}

type UpdateCounts = { eligible: number, outdated: number, checking: number, failed: number }

type State = {
	cx: BlockCx,
	entries: { any },
	entry_by_key: { [string]: any },
	installed: { [string]: any },
	installed_by_source: { [string]: any },
	plugin_dir: string,
	installed_loaded: boolean,
	loading_installed: boolean,
	installed_problem: string?,
	plugin_problems: { string },
	catalog_loaded: boolean,
	loading_catalog: boolean,
	catalog_fetched_at: number?,
	catalog_problem: Problem?,
	tab: string,
	query: string,
	query_cursor: number,
	queries: { [string]: TabQuery },
	category: string,
	sort: string,
	installed_sort: string,
	selected: string?,
	detail_open: boolean,
	searching: boolean,
	help_open: boolean,
	problems_open: boolean,
	images: { [string]: ImageState },
	remote_heads: { [string]: RemoteHead },
	confirm: Confirm?,
	busy: Busy?,
	busy_checks: number,
	busy_tick: boolean?,
	proc: ProcRun?,
	update_queue: { UpdateJob },
	error: ErrorInfo?,
	error_open: boolean,
	retry_op: RetryOp?,
	current_version: string?,
	update_latest: string?,
	update_linked: boolean,
	update_busy: boolean,
	update_checking: boolean,
}

-- A pane ID survives Restart; the state object identifies this block run.
local running: { [number]: State } = {}

-- ------------------------------------------------------------------ text, time

local function utf16_len(s: string): number
	local n = 0
	for _, c in utf8.codes(s) do
		n += if c > 0xFFFF then 2 else 1
	end
	return n
end

local function byte_at(s: string, offset: number): number
	local units = 0
	for position, c in utf8.codes(s) do
		if units >= offset then
			return position - 1
		end
		units += if c > 0xFFFF then 2 else 1
	end
	return #s
end

local function splice16(s: string, from: number, to: number, text: string): string
	local a = byte_at(s, from)
	local b = byte_at(s, to)
	if b < a then
		a, b = b, a
	end
	return string.sub(s, 1, a) .. text .. string.sub(s, b + 1)
end

local function prev_unit(s: string, offset: number): number
	local units = 0
	for _, c in utf8.codes(s) do
		local width = if c > 0xFFFF then 2 else 1
		if units + width >= offset then
			return units
		end
		units += width
	end
	return units
end

local function next_unit(s: string, offset: number): number
	local units = 0
	for _, c in utf8.codes(s) do
		local width = if c > 0xFFFF then 2 else 1
		if units >= offset then
			return units + width
		end
		units += width
	end
	return units
end

local function single_line(text: string): string
	return (string.gsub(text, "[\r\n]+", " "))
end

local function plural(n: number, one: string, many: string): string
	return tostring(n) .. " " .. (if n == 1 then one else many)
end

local function decode_json(text: string): any
	local ok, data = pcall(tern.json.decode, text)
	if ok then
		return data
	end
	return nil
end

-- ------------------------------------------------------------------ process/http

local function tern_bin(): string
	local exe = tern.getenv("TERN_EXE")
	if exe and exe ~= "" and (exe == "tern" or tern.fs.exists(exe)) then
		return exe
	end
	return "tern"
end

local function run_cmd(argv: { string }, cb: (ProcessResult) -> ())
	local opts: ProcessOptions = {
		timeout_ms = CLI_TIMEOUT_MS,
		env = { GIT_TERMINAL_PROMPT = "0", NO_COLOR = "1" },
	}
	local ok, err = pcall(function()
		tern.process.run(argv, opts, function(result: ProcessResult)
			cb(result)
		end)
	end)
	if not ok then
		cb({ status = -1, stdout = "", stderr = tostring(err), timed_out = false })
	end
end

local function http_get(url: string, timeout_ms: number, cb: (FetchResult) -> ())
	local ok, err = pcall(function()
		tern.fetch(url, {
			timeout_ms = timeout_ms,
			headers = { ["User-Agent"] = "tern-plugin-store" },
		}, function(result: FetchResult)
			cb(result)
		end)
	end)
	if not ok then
		cb({ status = 0, headers = {}, body = "", error = tostring(err), timed_out = false })
	end
end

local function fetch_problem(res: FetchResult?): string
	if not res then
		return "No response."
	end
	if res.error and res.error ~= "" then
		if res.timed_out then
			return "The request timed out."
		end
		return res.error
	end
	if res.status ~= 200 then
		return "GitHub returned HTTP " .. tostring(res.status) .. "."
	end
	return ""
end

local function process_problem(result: ProcessResult): string
	if result.timed_out then
		return "The Tern CLI did not finish within two minutes."
	end
	local text = if result.stderr ~= "" then result.stderr else result.stdout
	text = catalog.first_lines(text, 5)
	if text ~= "" then
		return text
	end
	return "Tern CLI exited with status " .. tostring(result.status) .. "."
end

-- ------------------------------------------------------------------ liveness

local function alive(state: State): boolean
	if running[state.cx.pane] ~= state then
		return false
	end
	for _, p in tern.pane.list() do
		if p.pane == state.cx.pane then
			return true
		end
	end
	running[state.cx.pane] = nil
	return false
end

-- ------------------------------------------------------------------ state

local function validate_busy(saved: any): Busy?
	if type(saved) ~= "table" then
		return nil
	end
	local op = saved.op
	if
		op ~= "install"
		and op ~= "update"
		and op ~= "remove"
		and op ~= "unlink"
		and op ~= "update_all"
	then
		return nil
	end
	if type(saved.key) ~= "string" or type(saved.name) ~= "string" then
		return nil
	end
	return {
		op = op,
		key = saved.key,
		name = saved.name,
		plugin_id = if type(saved.plugin_id) == "string" then saved.plugin_id else nil,
		source_key = if type(saved.source_key) == "string" then saved.source_key else nil,
		started = tonumber(saved.started) or 0,
		total = if type(saved.total) == "number" then saved.total else nil,
		done = if type(saved.done) == "number" then saved.done else nil,
	}
end

local function validate_update_queue(saved: any): { UpdateJob }
	local out: { UpdateJob } = {}
	if type(saved) ~= "table" then
		return out
	end
	for _, job in saved do
		if
			type(job) == "table"
			and type(job.plugin_id) == "string"
			and type(job.name) == "string"
			and type(job.source) == "string"
		then
			table.insert(out, {
				plugin_id = job.plugin_id,
				name = job.name,
				source = job.source,
				from_commit = if type(job.from_commit) == "string" then job.from_commit else nil,
				to_commit = if type(job.to_commit) == "string" then job.to_commit else nil,
			})
		end
	end
	return out
end

local function new_state(cx: BlockCx, saved: any): State
	local state: State = {
		cx = cx,
		entries = {},
		entry_by_key = {},
		installed = {},
		installed_by_source = {},
		plugin_dir = "",
		installed_loaded = false,
		loading_installed = false,
		installed_problem = nil,
		plugin_problems = {},
		catalog_loaded = false,
		loading_catalog = false,
		catalog_fetched_at = nil,
		catalog_problem = nil,
		tab = "discover",
		query = "",
		query_cursor = 0,
		queries = {
			discover = { text = "", cursor = 0 },
			installed = { text = "", cursor = 0 },
		},
		category = "all",
		sort = "stars",
		installed_sort = "outdated",
		selected = nil,
		detail_open = false,
		searching = false,
		help_open = false,
		problems_open = false,
		images = {},
		remote_heads = {},
		confirm = nil,
		busy = nil,
		busy_checks = 0,
		busy_tick = false,
		proc = nil,
		update_queue = {},
		error = nil,
		error_open = false,
		retry_op = nil,
		current_version = nil,
		update_latest = nil,
		update_linked = false,
		update_busy = false,
		update_checking = false,
	}
	if type(saved) == "table" then
		if saved.tab == "installed" then
			state.tab = "installed"
		end
		if type(saved.queries) == "table" then
			for _, tab in { "discover", "installed" } do
				local q = saved.queries[tab]
				if type(q) == "table" and type(q.text) == "string" then
					local text = single_line(q.text)
					local len = utf16_len(text)
					state.queries[tab] = {
						text = text,
						cursor = math.clamp(tonumber(q.cursor) or len, 0, len),
					}
				elseif type(q) == "string" then
					local text = single_line(q)
					state.queries[tab] = { text = text, cursor = utf16_len(text) }
				end
			end
		elseif type(saved.query) == "string" then
			local text = single_line(saved.query)
			state.queries[state.tab] = { text = text, cursor = utf16_len(text) }
		end
		local active = state.queries[state.tab]
		state.query = active.text
		state.query_cursor = active.cursor
		if type(saved.category) == "string" and saved.category ~= "" then
			state.category = saved.category
		end
		if type(saved.sort) == "string" and SORT_LABEL[saved.sort] then
			state.sort = saved.sort
		end
		if type(saved.installed_sort) == "string" and INSTALLED_SORT_LABEL[saved.installed_sort] then
			state.installed_sort = saved.installed_sort
		end
		if type(saved.selected) == "string" then
			state.selected = saved.selected
		end
		state.busy = validate_busy(saved.busy)
		if state.busy and state.busy.op == "update_all" then
			state.update_queue = validate_update_queue(saved.update_queue)
		end
	end
	return state
end

local function save_state(state: State): any
	local queries: any = {}
	for tab, q in pairs(state.queries) do
		queries[tab] = { text = q.text, cursor = q.cursor }
	end
	queries[state.tab] = { text = state.query, cursor = state.query_cursor }
	local out: any = {
		tab = state.tab,
		queries = queries,
		category = state.category,
		sort = state.sort,
		installed_sort = state.installed_sort,
	}
	if state.selected then
		out.selected = state.selected
	end
	if state.busy then
		out.busy = state.busy
	end
	if state.busy and state.busy.op == "update_all" then
		out.update_queue = state.update_queue
	end
	return out
end

local function stash_query(state: State)
	state.queries[state.tab] = { text = state.query, cursor = state.query_cursor }
end

local function load_tab_query(state: State)
	local q = state.queries[state.tab]
	if q then
		state.query = q.text
		state.query_cursor = math.clamp(q.cursor, 0, utf16_len(q.text))
	else
		state.query = ""
		state.query_cursor = 0
	end
end

local function rebuild_index(state: State)
	local by_key: { [string]: any } = {}
	for _, entry in state.entries do
		by_key[entry.key] = entry
	end
	state.entry_by_key = by_key
	local by_source: { [string]: any } = {}
	for _, inst in state.installed do
		if inst.source_key then
			by_source[inst.source_key] = inst
		end
	end
	state.installed_by_source = by_source
end

local function categories_for(state: State): { { string } }
	local out: { { string } } = { { "all", "All categories" } }
	local seen: { [string]: boolean } = { all = true }
	for _, entry in state.entries do
		if not seen[entry.category] then
			seen[entry.category] = true
			table.insert(out, { entry.category, entry.category })
		end
	end
	return out
end

local update_available: (State, any) -> boolean

local function rows_for(state: State): { any }
	local terms = catalog.query_terms(state.query)
	local rows: { any } = {}
	if state.tab == "installed" then
		for _, inst in state.installed do
			local haystack = string.lower(
				tostring(inst.name or "")
					.. " "
					.. tostring(inst.description or "")
					.. " "
					.. tostring(inst.id or "")
					.. " "
					.. tostring(inst.source_key or "")
					.. (if inst.linked then " linked" else " installed")
			)
			if catalog.matches(haystack, terms) then
				table.insert(rows, {
					key = "i-" .. tostring(inst.id),
					installed = inst,
					entry = if inst.source_key then state.entry_by_key[inst.source_key] else nil,
				})
			end
		end
		local sort = state.installed_sort
		table.sort(rows, function(a, b)
			if sort == "outdated" then
				local ua = if update_available(state, a.installed) then 0 else 1
				local ub = if update_available(state, b.installed) then 0 else 1
				if ua ~= ub then
					return ua < ub
				end
			end
			return string.lower(a.installed.name) < string.lower(b.installed.name)
		end)
		return rows
	end

	for _, entry in state.entries do
		if
			(state.category == "all" or entry.category == state.category)
			and catalog.matches(entry.search_text, terms)
		then
			table.insert(rows, {
				key = entry.row_key,
				entry = entry,
				installed = state.installed_by_source[entry.key],
			})
		end
	end
	local scores: { [string]: number } = {}
	if #terms > 0 then
		for _, row in rows do
			local entry = row.entry
			scores[row.key] = catalog.relevance(
				terms,
				entry.name,
				entry.description,
				entry.repo_label,
				entry.section_path,
				state.query
			)
		end
	end
	local sort = state.sort
	table.sort(rows, function(a, b)
		if #terms > 0 then
			local sa = scores[a.key] or 0
			local sb = scores[b.key] or 0
			if sa ~= sb then
				return sa > sb
			end
		end
		local ea = a.entry
		local eb = b.entry
		if sort == "name" then
			return string.lower(ea.name) < string.lower(eb.name)
		end
		if sort == "updated" and ea.pushed_at ~= eb.pushed_at then
			return ea.pushed_at > eb.pushed_at
		end
		if sort == "stars" and ea.stars ~= eb.stars then
			return ea.stars > eb.stars
		end
		return string.lower(ea.name) < string.lower(eb.name)
	end)
	return rows
end

local function find_row(rows: { any }, key: string?): any
	if not key then
		return nil
	end
	for _, row in rows do
		if row.key == key then
			return row
		end
	end
	return nil
end

local function selected_row(state: State): any
	return find_row(rows_for(state), state.selected)
end

local function current_installed(state: State, row: any): any
	if not row then
		return nil
	end
	if row.installed then
		return row.installed
	end
	if row.entry then
		return state.installed_by_source[row.entry.key]
	end
	return nil
end

-- ------------------------------------------------------------------ screenshots

local function mime_from(url: string, headers: any): string?
	if type(headers) == "table" then
		local ct = headers["content-type"]
		if type(ct) == "string" then
			local base = string.match(ct, "^[^;]+") or ct
			local mime = string.lower(catalog.trim(base))
			if mime == "image/jpg" then
				mime = "image/jpeg"
			end
			if
				mime == "image/png"
				or mime == "image/jpeg"
				or mime == "image/gif"
				or mime == "image/webp"
			then
				return mime
			end
		end
	end
	local path = string.lower(string.match(url, "^[^?]+") or url)
	if string.match(path, "%.png$") then
		return "image/png"
	elseif string.match(path, "%.jpe?g$") then
		return "image/jpeg"
	elseif string.match(path, "%.gif$") then
		return "image/gif"
	elseif string.match(path, "%.webp$") then
		return "image/webp"
	end
	return nil
end

local function fetch_image(state: State, entry: any)
	local url = entry.screenshot
	if type(url) ~= "string" or url == "" then
		return
	end
	local key = entry.key
	state.images[key] = { loading = true }
	http_get(url, 20000, function(result: FetchResult)
		if not alive(state) then
			return
		end
		if result.error or result.status ~= 200 or #result.body == 0 or #result.body > MAX_IMAGE_BYTES then
			state.images[key] = { failed = true }
			state.cx:render()
			return
		end
		local mime = mime_from(url, result.headers)
		if not mime then
			state.images[key] = { failed = true }
			state.cx:render()
			return
		end
		local ok, blob = pcall(function()
			return state.cx:blob(result.body, mime)
		end)
		if ok and type(blob) == "string" then
			state.images[key] = { blob = blob }
			state.cx:render()
		else
			state.images[key] = { failed = true }
			state.cx:render()
		end
	end)
end

local function request_image(state: State, row: any)
	local entry = if row then row.entry else nil
	if not entry then
		return
	end
	local url = entry.screenshot
	if type(url) ~= "string" or url == "" then
		return
	end
	if state.images[entry.key] then
		return
	end
	fetch_image(state, entry)
end

local function open_shot(state: State, cx: BlockCx)
	local row = selected_row(state)
	local entry = if row then row.entry else nil
	if entry and type(entry.screenshot) == "string" and entry.screenshot ~= "" then
		cx:open(entry.screenshot)
	end
end

local function retry_shot(state: State)
	local row = selected_row(state)
	local entry = if row then row.entry else nil
	if entry and type(entry.screenshot) == "string" and entry.screenshot ~= "" then
		state.images[entry.key] = nil
		request_image(state, row)
		state.cx:render()
	end
end

local function sync_selection(state: State)
	local rows = rows_for(state)
	local found = find_row(rows, state.selected)
	if not found then
		state.selected = if rows[1] then rows[1].key else nil
		found = rows[1]
	end
	if not found then
		state.detail_open = false
	end
	if state.confirm and state.confirm.key ~= state.selected then
		state.confirm = nil
	end
	if found then
		request_image(state, found)
	end
end

-- ------------------------------------------------------------------ catalog fetch

local function load_cache(state: State)
	local ok, cached = pcall(tern.kv.get, CACHE_KEY)
	if not ok or type(cached) ~= "table" or cached.version ~= CACHE_VERSION then
		return
	end
	local entries = cached.entries
	if type(entries) ~= "table" or #entries == 0 then
		return
	end
	local valid: { any } = {}
	for _, entry in entries do
		if
			type(entry) == "table"
			and type(entry.key) == "string"
			and type(entry.name) == "string"
			and type(entry.source) == "string"
			and type(entry.row_key) == "string"
		then
			table.insert(valid, entry)
		end
	end
	if #valid == 0 then
		return
	end
	state.entries = valid
	state.catalog_loaded = true
	state.catalog_fetched_at = tonumber(cached.fetched_at) or nil
	rebuild_index(state)
	sync_selection(state)
end

local function refresh_catalog(state: State)
	if state.loading_catalog or not alive(state) then
		return
	end
	state.loading_catalog = true
	local pending = 2
	local list_res: FetchResult? = nil
	local meta_res: FetchResult? = nil

	local function done()
		pending -= 1
		if pending > 0 then
			return
		end
		if not alive(state) then
			return
		end
		state.loading_catalog = false
		local list_err = fetch_problem(list_res)
		local meta_err = fetch_problem(meta_res)
		if list_err ~= "" then
			local had_data = state.catalog_loaded and #state.entries > 0
			state.catalog_problem = {
				tone = if had_data then "warning" else "error",
				text = if had_data
					then "Couldn't refresh the catalog. Showing saved results from "
						.. catalog.relative_time(state.catalog_fetched_at)
						.. "."
					else "Couldn't load the plugin catalog.",
				detail = list_err,
			}
			sync_selection(state)
			state.cx:render()
			return
		end

		local meta: any = {}
		if meta_err == "" then
			local decoded = decode_json(meta_res.body)
			if type(decoded) == "table" then
				meta = decoded
			else
				meta_err = "The metadata response was not valid JSON."
			end
		end
		local entries = catalog.parse_catalog(list_res.body, meta)
		if #entries == 0 then
			local had_data = state.catalog_loaded and #state.entries > 0
			state.catalog_problem = {
				tone = if had_data then "warning" else "error",
				text = "The plugin catalog came back empty.",
				detail = "Awesome Tern's list.yml had no installable plugins.",
			}
			sync_selection(state)
			state.cx:render()
			return
		end

		if meta_err ~= "" and state.catalog_loaded then
			-- Keep the last known GitHub details instead of degrading every row.
			for _, entry in entries do
				local previous = state.entry_by_key[entry.key]
				if previous then
					entry.stars = previous.stars
					entry.pushed = previous.pushed
					entry.pushed_at = previous.pushed_at
					entry.status = previous.status
					entry.screenshot = previous.screenshot
				end
			end
		end

		state.entries = entries
		state.catalog_loaded = true
		state.catalog_fetched_at = os.time()
		state.images = {}
		rebuild_index(state)
		if state.category ~= "all" then
			local still = false
			for _, entry in entries do
				if entry.category == state.category then
					still = true
					break
				end
			end
			if not still then
				state.category = "all"
			end
		end
		state.catalog_problem = if meta_err ~= ""
			then {
				tone = "warning",
				text = "GitHub stars and screenshots couldn't be refreshed.",
				detail = meta_err,
			}
			else nil
		pcall(tern.kv.set, CACHE_KEY, {
			version = CACHE_VERSION,
			fetched_at = state.catalog_fetched_at,
			entries = entries,
		})
		sync_selection(state)
		state.cx:render()
	end

	http_get(LIST_URL, 20000, function(result: FetchResult)
		list_res = result
		done()
	end)
	http_get(META_URL, 20000, function(result: FetchResult)
		meta_res = result
		done()
	end)
end

-- ------------------------------------------------------------------ installed plugins

local function read_text_file(path: string, limit: number): string?
	if not tern.fs.exists(path) then
		return nil
	end
	local ok, text = pcall(tern.fs.read, path, limit)
	if ok and type(text) == "string" then
		return text
	end
	return nil
end

local function trim_trailing_slash(path: string): string
	local out = string.gsub(path, "/+$", "")
	if out == "" then
		return "/"
	end
	return out
end

local function parent_dir(path: string): string?
	local clean = trim_trailing_slash(path)
	if clean == "/" then
		return nil
	end
	local parent = string.match(clean, "^(.*)/[^/]+$")
	if parent == nil then
		return nil
	end
	if parent == "" then
		return "/"
	end
	return parent
end

local function join_dir(dir: string, name: string): string
	if dir == "/" then
		return "/" .. name
	end
	return dir .. "/" .. name
end

local function relative_inside(root: string, path: string): string?
	local clean_root = trim_trailing_slash(root)
	local clean_path = trim_trailing_slash(path)
	if clean_path == clean_root then
		return ""
	end
	if clean_root == "/" then
		if string.sub(clean_path, 1, 1) == "/" then
			return string.sub(clean_path, 2)
		end
		return nil
	end
	local prefix = clean_root .. "/"
	if string.sub(clean_path, 1, #prefix) == prefix then
		return string.sub(clean_path, #prefix + 1)
	end
	return nil
end

local function git_config_path(dot_git: string): string
	local content = read_text_file(dot_git, 4096)
	if content then
		local target = string.match(content, "^gitdir:%s*([^\r\n]+)")
		if target then
			target = catalog.trim(target)
			if string.sub(target, 1, 1) ~= "/" then
				local base = parent_dir(dot_git) or "."
				target = join_dir(base, target)
			end
			return join_dir(target, "config")
		end
	end
	return join_dir(dot_git, "config")
end

local function git_origin_url(config: string): string?
	local in_origin = false
	for raw_line in string.gmatch(config .. "\n", "([^\n]*)\n") do
		local line = catalog.trim((string.gsub(raw_line, "\r$", "")))
		if line ~= "" and string.sub(line, 1, 1) ~= "#" and string.sub(line, 1, 1) ~= ";" then
			local section = string.match(line, "^%[(.+)%]$")
			if section then
				in_origin = string.lower(section) == 'remote "origin"'
			elseif in_origin then
				local url = string.match(line, "^url%s*=%s*(.-)%s*$")
				if url and url ~= "" then
					return url
				end
			end
		end
	end
	return nil
end

-- Derives the catalog source key of a linked checkout from its git origin and
-- the subdirectory it lives in, so Discover recognizes the link as installed.
local function linked_checkout_source(link_path: string?): string?
	if type(link_path) ~= "string" or link_path == "" then
		return nil
	end
	local start = trim_trailing_slash(link_path)
	local dir = start
	local root: string? = nil
	local dot_git: string? = nil
	for _ = 1, 48 do
		local candidate = join_dir(dir, ".git")
		if tern.fs.exists(candidate) then
			root = dir
			dot_git = candidate
			break
		end
		local parent = parent_dir(dir)
		if not parent or parent == dir then
			break
		end
		dir = parent
	end
	if not root or not dot_git then
		return nil
	end
	local config = read_text_file(git_config_path(dot_git), 65536)
	if not config then
		return nil
	end
	local url = git_origin_url(config)
	if not url then
		return nil
	end
	local sub = relative_inside(root, start) or ""
	return catalog.normalize_source_key(url, sub)
end

local function parse_installed(raw: any, plugins_dir: string): any
	if type(raw) ~= "table" then
		return nil
	end
	local id = if type(raw.id) == "string" then raw.id else nil
	if not id or id == "" then
		return nil
	end
	local rec: any = {
		id = id,
		name = if type(raw.name) == "string" and raw.name ~= "" then raw.name else id,
		version = if type(raw.version) == "string" then raw.version else "",
		description = if type(raw.description) == "string" then raw.description else "",
		status = "ready",
		status_error = nil,
		linked = false,
		link_path = nil,
		dir = nil,
		origin_url = nil,
		origin_path = nil,
		origin_commit = nil,
		source_key = nil,
	}
	if type(raw.status) == "string" then
		rec.status = raw.status
	elseif type(raw.status) == "table" and raw.status.failed ~= nil then
		rec.status = "failed"
		rec.status_error = tostring(raw.status.failed)
	end
	if plugins_dir ~= "" then
		local link_file = plugins_dir .. "/" .. id .. ".path"
		if tern.fs.exists(link_file) then
			local ok, text = pcall(tern.fs.read, link_file, 8192)
			if ok and type(text) == "string" then
				rec.linked = true
				rec.link_path = catalog.trim(text)
				rec.dir = rec.link_path
				rec.source_key = linked_checkout_source(rec.link_path)
			end
		end
		local origin_file = plugins_dir .. "/" .. id .. "/.tern-origin.json"
		if not rec.linked and tern.fs.exists(origin_file) then
			local ok, text = pcall(tern.fs.read, origin_file, 16384)
			if ok and type(text) == "string" then
				local origin = decode_json(text)
				if type(origin) == "table" then
					rec.origin_url = if type(origin.url) == "string" then origin.url else nil
					rec.origin_path = if type(origin.path) == "string" then origin.path else nil
					rec.origin_commit = if type(origin.commit) == "string" then origin.commit else nil
					rec.source_key = catalog.normalize_source_key(rec.origin_url, rec.origin_path)
				end
			end
		end
		if not rec.dir then
			rec.dir = plugins_dir .. "/" .. id
		end
	end
	return rec
end

local function busy_done_text(busy: Busy): string
	if busy.op == "install" then
		return "Installed " .. busy.name
	elseif busy.op == "update" then
		return "Updated " .. busy.name
	elseif busy.op == "remove" then
		return "Removed " .. busy.name
	end
	return "Unlinked " .. busy.name
end

local function busy_failed_text(busy: Busy): string
	if busy.op == "install" then
		return "Couldn't install " .. busy.name
	elseif busy.op == "update" then
		return "Couldn't update " .. busy.name
	elseif busy.op == "remove" then
		return "Couldn't remove " .. busy.name
	end
	return "Couldn't unlink " .. busy.name
end

local function busy_succeeded(state: State, busy: Busy): boolean
	if busy.op == "install" or busy.op == "update" then
		if busy.source_key and state.installed_by_source[busy.source_key] then
			return true
		end
		return busy.plugin_id ~= nil and state.installed[busy.plugin_id] ~= nil
	end
	return state.installed[busy.plugin_id or ""] == nil
end

-- ------------------------------------------------------------------ update checks

local function installed_source(inst: any): string?
	if type(inst) ~= "table" then
		return nil
	end
	if type(inst.origin_url) == "string" and inst.origin_url ~= "" then
		local source = catalog.github_source(inst.origin_url, inst.origin_path)
		if source then
			return source
		end
		if type(inst.origin_path) ~= "string" or inst.origin_path == "" then
			return inst.origin_url
		end
	end
	return nil
end

local function update_status(state: State, inst: any): string
	if type(inst) ~= "table" or inst.linked or inst.id == SELF_ID then
		return "none"
	end
	local head = state.remote_heads[inst.id]
	if not head then
		return "unknown"
	end
	if head.commit and type(inst.origin_commit) == "string" and inst.origin_commit ~= "" then
		if head.commit == inst.origin_commit then
			return "current"
		end
		return "outdated"
	end
	return "unknown"
end

update_available = function(state: State, inst: any): boolean
	return update_status(state, inst) == "outdated"
end

-- What the Installed tab can say about update checks right now.
local function update_counts(state: State): UpdateCounts
	local counts: UpdateCounts = { eligible = 0, outdated = 0, checking = 0, failed = 0 }
	for _, inst in state.installed do
		if
			type(inst) == "table"
			and not inst.linked
			and inst.id ~= SELF_ID
			and type(inst.origin_url) == "string"
			and inst.origin_url ~= ""
		then
			counts.eligible += 1
			local head = state.remote_heads[inst.id]
			if update_status(state, inst) == "outdated" then
				counts.outdated += 1
			end
			if head and head.checking then
				counts.checking += 1
			elseif head and head.failed then
				counts.failed += 1
			elseif not head then
				counts.checking += 1
			end
		end
	end
	return counts
end

local function set_error(state: State, err: ErrorInfo)
	state.error = err
	state.error_open = false
end

local function update_jobs_for(state: State): { any }
	local out: { any } = {}
	for _, inst in state.installed do
		if update_available(state, inst) then
			local entry = if inst.source_key then state.entry_by_key[inst.source_key] else nil
			local source = if entry then entry.source else installed_source(inst)
			if source then
				table.insert(out, { inst = inst, entry = entry, source = source })
			end
		end
	end
	table.sort(out, function(a, b)
		return string.lower(tostring(a.inst.name or a.inst.id)) < string.lower(tostring(b.inst.name or b.inst.id))
	end)
	return out
end

local function run_remote_head(url: string, cb: (string?) -> ())
	local opts: ProcessOptions = {
		timeout_ms = REMOTE_TIMEOUT_MS,
		env = { GIT_TERMINAL_PROMPT = "0", NO_COLOR = "1" },
	}
	local ok = pcall(function()
		tern.process.run({ "git", "ls-remote", url, "HEAD" }, opts, function(result: ProcessResult)
			if result.status ~= 0 then
				cb(nil)
				return
			end
			local sha = string.match(result.stdout, "^(%x+)%s+HEAD")
			cb(sha)
		end)
	end)
	if not ok then
		cb(nil)
	end
end

local function refresh_remote_heads(state: State, force: boolean?)
	local now = os.time()
	for _, inst in state.installed do
		local id = inst.id
		if
			not inst.linked
			and id ~= SELF_ID
			and type(inst.origin_url) == "string"
			and inst.origin_url ~= ""
		then
			local head = state.remote_heads[id]
			local due = force or not head or (not head.checking and now - head.checked_at >= REMOTE_TTL)
			if due and not (head and head.checking) then
				local previous = head
				local request: RemoteHead = {
					checking = true,
					commit = if previous then previous.commit else nil,
					failed = if previous then previous.failed else nil,
					checked_at = if previous then previous.checked_at else 0,
				}
				state.remote_heads[id] = request
				local url = inst.origin_url
				if string.match(url, "^github%.com/") then
					url = "https://" .. url
				end
				run_remote_head(url, function(sha: string?)
					if not alive(state) or state.remote_heads[id] ~= request then
						return
					end
					state.remote_heads[id] = {
						checking = false,
						commit = sha or request.commit,
						failed = sha == nil,
						checked_at = os.time(),
					}
					state.cx:render()
				end)
			end
		end
	end
end

local function busy_progress_text(busy: Busy): string
	if busy.op == "install" then
		return "Installing " .. busy.name .. "…"
	elseif busy.op == "update" then
		return "Updating " .. busy.name .. "…"
	elseif busy.op == "remove" then
		return "Removing " .. busy.name .. "…"
	elseif busy.op == "unlink" then
		return "Unlinking " .. busy.name .. "…"
	elseif busy.op == "update_all" then
		local total = busy.total or 0
		local done = busy.done or 0
		if total > 0 then
			local current = math.min(done + 1, total)
			return "Updating " .. busy.name .. "… (" .. tostring(current) .. " of " .. tostring(total) .. ")"
		end
		return "Updating plugins…"
	end
	return "Working…"
end

local function busy_cancelled_text(busy: Busy): string
	if busy.op == "install" then
		return "Cancelled installing " .. busy.name
	elseif busy.op == "update" then
		return "Cancelled updating " .. busy.name
	elseif busy.op == "remove" then
		return "Cancelled removing " .. busy.name
	elseif busy.op == "unlink" then
		return "Cancelled unlinking " .. busy.name
	elseif busy.op == "update_all" then
		local done = busy.done or 0
		if done > 0 then
			return "Cancelled updating plugins (" .. plural(done, "plugin", "plugins") .. " updated)"
		end
		return "Cancelled updating plugins"
	end
	return "Cancelled"
end

local function busy_elapsed_text(busy: Busy): string
	if not busy.started or busy.started <= 0 then
		return ""
	end
	local seconds = math.max(0, os.time() - busy.started)
	if seconds < 1 then
		return ""
	end
	return tostring(seconds) .. "s"
end

-- Re-renders once a second while an operation runs so its elapsed time ticks.
local function ensure_busy_tick(state: State)
	if state.busy_tick then
		return
	end
	state.busy_tick = true
	local function tick()
		if not alive(state) or not state.busy then
			state.busy_tick = false
			return
		end
		state.cx:render()
		tern.timer(1000, tick)
	end
	tern.timer(1000, tick)
end

local function finished_problem(fin: Finished): string
	if fin.timed_out then
		return "The Tern CLI did not finish within two minutes and was stopped."
	end
	local text = if fin.stderr ~= "" then fin.stderr else fin.stdout
	text = catalog.first_lines(text, 5)
	if text ~= "" then
		return text
	end
	return "Tern CLI exited with status " .. tostring(fin.status) .. "."
end

local function finished_full(fin: Finished): string
	local text = if fin.stderr ~= "" then fin.stderr else fin.stdout
	text = string.gsub(text, "\r\n", "\n")
	text = catalog.trim(text)
	if text ~= "" then
		return text
	end
	return finished_problem(fin)
end

-- ------------------------------------------------------------------ self update
-- The store checks its own manifest on the default branch for a newer version
-- once a day, shows a banner, and installs it on request. Linked checkouts
-- update with git instead.

local function manifest_version(text: string): string?
	for line in string.gmatch(text, "[^\r\n]+") do
		local version = string.match(line, '^%s*version%s*=%s*"([^"]+)"%s*$')
			or string.match(line, "^%s*version%s*=%s*'([^']+)'%s*$")
		if version and version ~= "" then
			return version
		end
	end
	return nil
end

local function read_local_version(): string?
	local text = read_text_file(tern.plugin.dir .. "/plugin.toml", 65536)
	if not text then
		return nil
	end
	return manifest_version(text)
end

local function version_numbers(version: string): { number }?
	local major, minor, patch = string.match(version, "^[vV]?(%d+)%.(%d+)%.(%d+)")
	if not major or not minor or not patch then
		return nil
	end
	return { tonumber(major) or 0, tonumber(minor) or 0, tonumber(patch) or 0 }
end

local function is_newer_version(candidate: string, current: string?): boolean
	if not current then
		return false
	end
	local a = version_numbers(candidate)
	local b = version_numbers(current)
	if not a or not b then
		return false
	end
	for i = 1, 3 do
		if a[i] ~= b[i] then
			return a[i] > b[i]
		end
	end
	return false
end

local function update_manifest_url(): string?
	local override = tern.getenv("PLUGIN_STORE_UPDATE_URL")
	if override == nil then
		return UPDATE_MANIFEST_URL
	end
	local url = catalog.trim(override)
	if url == "" or url == "off" then
		return nil
	end
	return url
end

local function linked_checkout(): boolean
	-- Installed copies from git carry .tern-origin.json; a checkout with .git
	-- is what `tern plugin link` points at, and install --force refuses to
	-- replace it.
	return not tern.fs.exists(tern.plugin.dir .. "/.tern-origin.json")
		and tern.fs.exists(tern.plugin.dir .. "/.git")
end

local function saved_update_available(current_version: string?): string?
	if not current_version then
		return nil
	end
	local ok_latest, stored_latest = pcall(tern.kv.get, UPDATE_LATEST_KEY)
	local ok_dismissed, dismissed = pcall(tern.kv.get, UPDATE_DISMISSED_KEY)
	if
		ok_latest
		and type(stored_latest) == "string"
		and is_newer_version(stored_latest, current_version)
		and not (ok_dismissed and dismissed == stored_latest)
	then
		return stored_latest
	end
	return nil
end

local function dismiss_update(state: State)
	if state.update_busy or not state.update_latest then
		return
	end
	if state.error and state.error.retry == "self_update" then
		state.error = nil
		state.error_open = false
	end
	pcall(tern.kv.set, UPDATE_DISMISSED_KEY, state.update_latest)
	state.update_latest = nil
	state.cx:render()
end

local function maybe_check_update(state: State)
	if not alive(state) or state.update_checking or state.update_busy then
		return
	end
	local url = update_manifest_url()
	if not url or not state.current_version then
		return
	end
	local now = os.time()
	local ok_checked, checked = pcall(tern.kv.get, UPDATE_CHECKED_KEY)
	if ok_checked and type(checked) == "number" and checked <= now and now - checked < UPDATE_CHECK_S then
		return
	end
	pcall(tern.kv.set, UPDATE_CHECKED_KEY, now)
	state.update_checking = true
	http_get(url, UPDATE_FETCH_TIMEOUT_MS, function(result: FetchResult)
		state.update_checking = false
		if not alive(state) then
			return
		end
		if result.error or result.status ~= 200 then
			return
		end
		local latest = manifest_version(result.body)
		if not latest then
			return
		end
		pcall(tern.kv.set, UPDATE_LATEST_KEY, latest)
		local next_latest = saved_update_available(state.current_version)
		if next_latest ~= state.update_latest then
			state.update_latest = next_latest
			state.cx:render()
		end
	end)
end

local function self_update_problem(result: ProcessResult): (string, string)
	local text = if result.stderr ~= "" then result.stderr else result.stdout
	local clean = string.gsub(text, "\r\n", "\n")
	local full = catalog.trim(clean)
	local detail: string
	if result.timed_out then
		detail = "The Tern CLI did not finish within two minutes."
	else
		detail = if full ~= "" then catalog.first_lines(full, 5) else ""
		if detail == "" then
			detail = "Tern CLI exited with status " .. tostring(result.status) .. "."
		end
	end
	if full == "" then
		full = detail
	end
	return detail, full
end

local function start_self_update(state: State, cx: BlockCx)
	if state.update_busy or not state.update_latest or state.busy then
		return
	end
	if state.update_linked then
		cx:copy("git pull --ff-only")
		cx:toast("success", "Copied", "git pull --ff-only")
		return
	end
	state.update_busy = true
	state.confirm = nil
	state.error = nil
	state.error_open = false
	state.retry_op = nil
	state.cx:render()
	-- A successful install reloads the plugin while the command is still
	-- running: save now so the restarted block comes back to the same view.
	cx:save()
	local ok_run, err = pcall(tern.process.run, {
		tern_bin(), "plugin", "install", UPDATE_SOURCE, "--force",
	}, {
		cwd = tern.plugin.data,
		timeout_ms = UPDATE_INSTALL_TIMEOUT_MS,
		env = { GIT_TERMINAL_PROMPT = "0", NO_COLOR = "1" },
	}, function(result: ProcessResult)
		if not alive(state) then
			return
		end
		state.update_busy = false
		if result.status == 0 and not result.timed_out then
			state.update_latest = nil
			state.error = nil
			state.error_open = false
			state.retry_op = nil
			pcall(tern.kv.set, UPDATE_LATEST_KEY, nil)
			state.cx:render()
			state.cx:toast("success", "Plugin Store updated", "Latest version from GitHub")
		else
			local detail, full = self_update_problem(result)
			set_error(state, {
				title = "Couldn't update Plugin Store",
				detail = detail,
				full = full,
				retry = "self_update",
			})
			state.cx:render()
			state.cx:toast("error", state.error.title, detail)
		end
	end)
	if not ok_run then
		state.update_busy = false
		set_error(state, {
			title = "Couldn't update Plugin Store",
			detail = catalog.first_lines(tostring(err), 1),
			retry = "self_update",
		})
		state.cx:render()
		state.cx:toast("error", state.error.title, state.error.detail)
	end
end

-- Runs a command through `tern.process.spawn` so it can be cancelled and its
-- output kept for error details. `on_done` only runs while `state` is alive.
local function start_child(state: State, argv: { string }, on_done: (Finished) -> ())
	local run: ProcRun = { stdout = "", child = nil }
	state.proc = run
	local finished = false
	local function finish(status: number, stderr: string, timed_out: boolean)
		if finished then
			return
		end
		finished = true
		if state.proc == run then
			state.proc = nil
		end
		if not alive(state) then
			return
		end
		on_done({
			status = status,
			stdout = run.stdout,
			stderr = stderr,
			timed_out = timed_out,
			cancelled = run.cancelled == true,
		})
	end
	local ok, child = pcall(function()
		return tern.process.spawn(argv, {
			env = { GIT_TERMINAL_PROMPT = "0", NO_COLOR = "1" },
			stdout = function(data: string)
				if #run.stdout < 65536 then
					run.stdout ..= data
					if #run.stdout > 65536 then
						run.stdout = string.sub(run.stdout, -65536)
					end
				end
			end,
			exit = function(result: SpawnExit)
				finish(result.status, result.stderr, run.timed_out == true)
			end,
		})
	end)
	if not ok or child == nil then
		run.stdout = if ok then "" else tostring(child)
		finish(-1, if ok then "Couldn't start the Tern CLI." else tostring(child), false)
		return
	end
	run.child = child
	run.cancel = function()
		if finished or run.cancelling then
			return
		end
		run.cancelling = true
		run.cancelled = true
		if run.child then
			pcall(function()
				run.child:kill("terminate")
			end)
		end
		tern.timer(2000, function()
			if not finished and run.child then
				pcall(function()
					run.child:kill("kill")
				end)
			end
		end)
		state.cx:render()
	end
	tern.timer(CLI_TIMEOUT_MS, function()
		if finished then
			return
		end
		run.timed_out = true
		if run.child then
			pcall(function()
				run.child:kill("kill")
			end)
		end
	end)
end

local function cancel_operation(state: State): boolean
	local run = state.proc
	if not state.busy or not run or run.cancel == nil or run.cancelling then
		return false
	end
	run.cancel()
	return true
end

local refresh_installed: (State, boolean?) -> ()
local run_update_next: (State) -> ()
local finish_update_all: (State, boolean?) -> ()
local resume_update_all: (State) -> ()

local function resolve_busy(state: State)
	local busy = state.busy
	if not busy then
		return
	end
	if busy.op == "update_all" then
		resume_update_all(state)
		return
	end
	if busy_succeeded(state, busy) then
		state.cx:toast("success", busy_done_text(busy))
		if busy.plugin_id then
			state.remote_heads[busy.plugin_id] = nil
		end
		state.busy = nil
		state.confirm = nil
		state.error = nil
		return
	end
	state.busy_checks += 1
	if state.busy_checks <= 3 then
		local pending = busy
		tern.timer(600, function()
			if not alive(state) or state.busy ~= pending then
				return
			end
			refresh_installed(state)
		end)
		return
	end
	state.busy = nil
	state.proc = nil
	state.update_queue = {}
	state.busy_checks = 0
	state.retry_op = nil
	set_error(state, {
		title = "Couldn't confirm the plugin change",
		detail = "Press R to refresh, or check Settings › Plugins.",
		retry = "refresh",
	})
end

refresh_installed = function(state: State, force_heads: boolean?)
	if state.loading_installed or not alive(state) then
		return
	end
	state.loading_installed = true
	local pending = 2
	local list_res: ProcessResult? = nil
	local dir_res: ProcessResult? = nil

	local function done()
		pending -= 1
		if pending > 0 then
			return
		end
		if not alive(state) then
			return
		end
		state.loading_installed = false
		local parsed: any = nil
		if list_res and list_res.status == 0 then
			parsed = decode_json(list_res.stdout)
		end
		if type(parsed) ~= "table" or type(parsed.plugins) ~= "table" then
			local why = if list_res then process_problem(list_res) else "Tern CLI is not available."
			state.installed_problem = why
			if state.busy then
				state.busy = nil
				state.proc = nil
				state.update_queue = {}
				state.retry_op = nil
				set_error(state, {
					title = "Couldn't read installed plugins",
					detail = why,
					retry = "refresh",
				})
			end
			state.cx:render()
			return
		end

		local plugins_dir = ""
		if dir_res and dir_res.status == 0 then
			local decoded = decode_json(dir_res.stdout)
			if type(decoded) == "table" and type(decoded.dir) == "string" then
				plugins_dir = decoded.dir
			end
		end
		local map: { [string]: any } = {}
		for _, raw in parsed.plugins do
			local rec = parse_installed(raw, plugins_dir)
			if rec then
				map[rec.id] = rec
			end
		end
		local problems: { string } = {}
		if type(parsed.problems) == "table" then
			for _, item in parsed.problems do
				if type(item) == "table" then
					local dir = if type(item.dir) == "string" then item.dir else "Plugin folder"
					local err = if type(item.error) == "string" then item.error else "invalid package"
					table.insert(problems, dir .. ": " .. err)
				end
			end
		end
		state.plugin_dir = plugins_dir
		state.installed = map
		state.plugin_problems = problems
		state.installed_problem = nil
		state.installed_loaded = true
		if #problems == 0 then
			state.problems_open = false
		end
		for id in pairs(state.remote_heads) do
			if map[id] == nil then
				state.remote_heads[id] = nil
			end
		end
		rebuild_index(state)
		if state.tab == "installed" or state.catalog_loaded then
			sync_selection(state)
		end
		if state.busy then
			resolve_busy(state)
		end
		if not (state.busy and state.busy.op == "update_all") then
			refresh_remote_heads(state, force_heads == true)
		end
		state.cx:render()
	end

	local bin = tern_bin()
	run_cmd({ bin, "plugin", "list", "--json" }, function(result: ProcessResult)
		list_res = result
		done()
	end)
	run_cmd({ bin, "plugin", "dir", "--json" }, function(result: ProcessResult)
		dir_res = result
		done()
	end)
end

finish_update_all = function(state: State, from_resume: boolean?)
	local busy = state.busy
	if not busy or busy.op ~= "update_all" then
		return
	end
	local done = busy.done or 0
	state.busy = nil
	state.proc = nil
	state.update_queue = {}
	state.busy_checks = 0
	state.retry_op = nil
	state.error = nil
	state.error_open = false
	state.cx:save()
	if done > 0 then
		state.cx:toast("success", plural(done, "plugin updated", "plugins updated"))
	end
	if from_resume then
		refresh_remote_heads(state, true)
		state.cx:render()
	else
		refresh_installed(state, true)
	end
end

run_update_next = function(state: State)
	local busy = state.busy
	if not busy or busy.op ~= "update_all" or not alive(state) then
		return
	end
	local queue = state.update_queue
	if #queue == 0 then
		finish_update_all(state)
		return
	end
	local job = queue[1]
	busy.name = job.name
	state.cx:save()
	state.cx:render()
	tern.timer(20, function()
		if not alive(state) or state.busy ~= busy then
			return
		end
		start_child(state, { tern_bin(), "plugin", "install", job.source, "--force" }, function(fin: Finished)
			if state.busy ~= busy then
				return
			end
			if fin.cancelled then
				state.busy = nil
				state.proc = nil
				state.update_queue = {}
				state.busy_checks = 0
				state.retry_op = nil
				state.cx:toast("info", busy_cancelled_text(busy))
				state.cx:save()
				refresh_installed(state)
				state.cx:render()
				return
			end
			if fin.status == 0 and not fin.timed_out then
				table.remove(queue, 1)
				busy.done = (busy.done or 0) + 1
				state.busy_checks = 0
				state.remote_heads[job.plugin_id] = nil
				run_update_next(state)
				return
			end
			local err = finished_problem(fin)
			local full = finished_full(fin)
			local done = busy.done or 0
			state.busy = nil
			state.proc = nil
			state.update_queue = {}
			state.busy_checks = 0
			state.retry_op = { argv = {}, busy = busy, update_all = true }
			set_error(state, {
				title = "Couldn't update " .. job.name,
				detail = if done > 0
					then plural(done, "plugin updated", "plugins updated") .. " before this. " .. err
					else err,
				full = full,
				retry = "op",
			})
			state.cx:toast("error", state.error.title)
			state.cx:save()
			refresh_installed(state, true)
			state.cx:render()
		end)
	end)
end

resume_update_all = function(state: State)
	local busy = state.busy
	if not busy or busy.op ~= "update_all" then
		return
	end
	local queue = state.update_queue
	if #queue == 0 then
		finish_update_all(state, true)
		return
	end
	local job = queue[1]
	local inst = state.installed[job.plugin_id]
	local current = if inst then inst.origin_commit else nil
	local applied = current ~= nil and current ~= "" and current ~= (job.from_commit or "")
	if not applied then
		busy.name = job.name
		state.busy_checks += 1
		if state.busy_checks <= 3 then
			local pending = busy
			tern.timer(600, function()
				if not alive(state) or state.busy ~= pending then
					return
				end
				refresh_installed(state)
			end)
			return
		end
		state.busy = nil
		state.proc = nil
		state.update_queue = {}
		state.busy_checks = 0
		state.retry_op = nil
		set_error(state, {
			title = "Couldn't confirm the update of " .. job.name,
			detail = "Press R to refresh, or check Settings › Plugins.",
			retry = "refresh",
		})
		state.cx:toast("error", state.error.title)
		state.cx:save()
		state.cx:render()
		return
	end
	table.remove(queue, 1)
	busy.done = (busy.done or 0) + 1
	state.busy_checks = 0
	state.remote_heads[job.plugin_id] = nil
	state.cx:save()
	run_update_next(state)
end

-- ------------------------------------------------------------------ operations

local function start_operation(state: State, argv: { string }, busy: Busy)
	if state.busy or state.update_busy then
		return
	end
	state.confirm = nil
	state.error = nil
	state.error_open = false
	state.retry_op = { argv = argv, busy = busy }
	state.busy = busy
	state.busy_checks = 0
	ensure_busy_tick(state)
	local cx = state.cx
	-- Save the pending operation before the CLI can ask the daemon to reload us.
	cx:save()
	tern.timer(20, function()
		if not alive(state) or state.busy ~= busy then
			return
		end
		start_child(state, argv, function(fin: Finished)
			if state.busy ~= busy then
				return
			end
			state.busy = nil
			state.proc = nil
			if fin.cancelled then
				state.retry_op = nil
				cx:toast("info", busy_cancelled_text(busy))
				refresh_installed(state)
				cx:render()
				return
			end
			if fin.status == 0 and not fin.timed_out then
				state.retry_op = nil
				state.error = nil
				state.error_open = false
				local title = busy_done_text(busy)
				local note = if busy.op == "remove" or busy.op == "unlink" then nil else "Latest version from GitHub"
				if busy.plugin_id then
					state.remote_heads[busy.plugin_id] = nil
				end
				cx:toast("success", title, note)
				refresh_installed(state)
				return
			end
			set_error(state, {
				title = busy_failed_text(busy),
				detail = finished_problem(fin),
				full = finished_full(fin),
				retry = "op",
			})
			cx:toast("error", state.error.title)
			cx:render()
		end)
	end)
end

local function retry_busy(op: RetryOp): Busy
	return {
		op = op.busy.op,
		key = op.busy.key,
		name = op.busy.name,
		plugin_id = op.busy.plugin_id,
		source_key = op.busy.source_key,
		started = os.time(),
	}
end

local function leave_search(state: State, cx: BlockCx)
	if state.searching then
		state.searching = false
		cx:frame({ { "focus", tern.json.null } })
	end
end

local function clear_confirm(state: State)
	state.confirm = nil
end

local function ask_confirm(state: State, cx: BlockCx, act: string)
	leave_search(state, cx)
	local row = selected_row(state)
	local inst = current_installed(state, row)
	if not row or not inst or inst.id == SELF_ID then
		return
	end
	state.error = nil
	state.confirm = {
		act = act,
		key = row.key,
		plugin_id = inst.id,
		name = inst.name,
	}
end

local function confirm_action(state: State, cx: BlockCx)
	local confirm = state.confirm
	if not confirm or state.busy or state.update_busy then
		return
	end
	local row = selected_row(state)
	if not row or row.key ~= confirm.key then
		state.confirm = nil
		return
	end
	local inst = current_installed(state, row)
	if not inst or inst.id ~= confirm.plugin_id or inst.id == SELF_ID then
		state.confirm = nil
		return
	end
	leave_search(state, cx)
	local bin = tern_bin()
	local argv: { string }
	if confirm.act == "unlink" then
		argv = { bin, "plugin", "unlink", inst.id }
	else
		argv = { bin, "plugin", "remove", inst.id }
	end
	start_operation(state, argv, {
		op = confirm.act,
		key = row.key,
		name = inst.name,
		plugin_id = inst.id,
		started = os.time(),
	})
end

local function start_install(state: State, cx: BlockCx): boolean
	if state.busy or state.update_busy then
		return false
	end
	local row = selected_row(state)
	local entry = if row then row.entry else nil
	if not row or not entry then
		return false
	end
	if current_installed(state, row) or entry.status == "unavailable" then
		return false
	end
	leave_search(state, cx)
	start_operation(state, { tern_bin(), "plugin", "install", entry.source }, {
		op = "install",
		key = row.key,
		name = entry.name,
		plugin_id = nil,
		source_key = entry.key,
		started = os.time(),
	})
	return true
end

local function start_update(state: State, cx: BlockCx): boolean
	if state.busy or state.update_busy then
		return false
	end
	local row = selected_row(state)
	if not row then
		return false
	end
	local inst = current_installed(state, row)
	if not inst or inst.linked or inst.id == SELF_ID then
		return false
	end
	local entry = row.entry
	local source = if entry then entry.source else installed_source(inst)
	if not source then
		return false
	end
	leave_search(state, cx)
	start_operation(state, { tern_bin(), "plugin", "install", source, "--force" }, {
		op = "update",
		key = row.key,
		name = if entry then entry.name else inst.name,
		plugin_id = inst.id,
		source_key = if entry then entry.key else inst.source_key,
		started = os.time(),
	})
	return true
end

local function start_update_all(state: State, cx: BlockCx): boolean
	if state.busy or state.update_busy then
		return false
	end
	local jobs = update_jobs_for(state)
	if #jobs == 0 then
		local counts = update_counts(state)
		if counts.checking > 0 then
			state.cx:toast("info", "Still checking for updates")
		elseif counts.failed > 0 then
			state.cx:toast("error", "Couldn't check updates for " .. plural(counts.failed, "plugin", "plugins"))
		else
			state.cx:toast("info", "All installed plugins are up to date")
		end
		return false
	end
	local queue: { UpdateJob } = {}
	for _, item in jobs do
		local inst = item.inst
		local head = state.remote_heads[inst.id]
		table.insert(queue, {
			plugin_id = inst.id,
			name = inst.name,
			source = item.source,
			from_commit = if type(inst.origin_commit) == "string" then inst.origin_commit else nil,
			to_commit = if head then head.commit else nil,
		})
	end
	leave_search(state, cx)
	state.confirm = nil
	state.error = nil
	state.error_open = false
	state.retry_op = nil
	state.update_queue = queue
	local busy: Busy = {
		op = "update_all",
		key = "",
		name = queue[1].name,
		plugin_id = nil,
		source_key = nil,
		started = os.time(),
		total = #queue,
		done = 0,
	}
	state.busy = busy
	state.busy_checks = 0
	ensure_busy_tick(state)
	state.cx:save()
	tern.timer(20, function()
		if not alive(state) or state.busy ~= busy then
			return
		end
		run_update_next(state)
	end)
	return true
end

local function row_folder(state: State, row: any): string?
	local inst = current_installed(state, row)
	if inst and type(inst.dir) == "string" and inst.dir ~= "" then
		return inst.dir
	end
	return nil
end

local function row_repo_url(state: State, row: any): string?
	if not row then
		return nil
	end
	local url = if row.entry then row.entry.url else nil
	if not url then
		local inst = current_installed(state, row)
		url = if inst and inst.origin_url then inst.origin_url else nil
	end
	return url
end

local function open_folder(state: State, cx: BlockCx)
	local row = selected_row(state)
	local dir = row_folder(state, row)
	if not dir then
		cx:toast("error", "No plugin folder found")
		return
	end
	cx:open(dir)
end

local function open_repo(state: State, cx: BlockCx)
	local row = selected_row(state)
	local url = row_repo_url(state, row)
	if url then
		cx:open(url)
	else
		cx:toast("error", "No repository link for this plugin")
	end
end

local function meta_value(state: State, row: any, field: string): string?
	if not row then
		return nil
	end
	local entry = row.entry
	local inst = current_installed(state, row)
	if field == "source" then
		if entry then
			return entry.source
		end
		return if inst then installed_source(inst) else nil
	elseif field == "commit" then
		if inst and type(inst.origin_commit) == "string" and inst.origin_commit ~= "" then
			return inst.origin_commit
		end
	elseif field == "checkout" then
		if inst and inst.linked and type(inst.link_path) == "string" and inst.link_path ~= "" then
			return inst.link_path
		end
	elseif field == "location" then
		if inst and not inst.linked and type(inst.dir) == "string" and inst.dir ~= "" then
			return inst.dir
		end
	end
	return nil
end

local function copy_field(state: State, cx: BlockCx, field: string)
	local row = selected_row(state)
	local value = meta_value(state, row, field)
	if not value then
		cx:toast("error", "Nothing to copy")
		return
	end
	cx:copy(value)
	cx:toast("info", "Copied " .. (COPY_LABELS[field] or field))
end

local function copy_error(state: State, cx: BlockCx)
	local err = state.error
	if not err then
		return
	end
	local text = err.title
	if err.full and err.full ~= "" then
		text ..= "\n" .. err.full
	elseif err.detail and err.detail ~= "" then
		text ..= "\n" .. err.detail
	end
	cx:copy(text)
	cx:toast("info", "Copied error details")
end

-- ------------------------------------------------------------------ query editing

local function refilter(state: State)
	state.query_cursor = math.clamp(state.query_cursor, 0, utf16_len(state.query))
	state.detail_open = false
	sync_selection(state)
end

local function clear_query(state: State): boolean
	if state.query == "" then
		state.query_cursor = 0
		return false
	end
	state.query = ""
	state.query_cursor = 0
	refilter(state)
	return true
end

local function insert_query(state: State, text: string): boolean
	text = single_line(text)
	if text == "" then
		return false
	end
	if #state.query + #text > MAX_QUERY_BYTES then
		return false
	end
	local length = utf16_len(state.query)
	local at = math.clamp(state.query_cursor, 0, length)
	state.query = splice16(state.query, at, at, text)
	state.query_cursor = at + utf16_len(text)
	refilter(state)
	return true
end

local function backspace_query(state: State): boolean
	local length = utf16_len(state.query)
	local at = math.clamp(state.query_cursor, 0, length)
	if at <= 0 then
		return false
	end
	local before = prev_unit(state.query, at)
	state.query = splice16(state.query, before, at, "")
	state.query_cursor = before
	refilter(state)
	return true
end

local function delete_query(state: State): boolean
	local length = utf16_len(state.query)
	local at = math.clamp(state.query_cursor, 0, length)
	if at >= length then
		return false
	end
	local after = next_unit(state.query, at)
	state.query = splice16(state.query, at, after, "")
	refilter(state)
	return true
end

local function move_query_cursor(state: State, to: number): boolean
	local target = math.clamp(to, 0, utf16_len(state.query))
	if target == state.query_cursor then
		return false
	end
	state.query_cursor = target
	return true
end

local function leave_search_keep(state: State, cx: BlockCx)
	if state.searching then
		state.searching = false
		cx:frame({ { "focus", tern.json.null } })
	end
end

-- ------------------------------------------------------------------ navigation

local function move_to(state: State, target: number): boolean
	local rows = rows_for(state)
	if #rows == 0 then
		return false
	end
	local index = math.clamp(target, 1, #rows)
	local row = rows[index]
	if state.selected ~= row.key then
		state.selected = row.key
		state.confirm = nil
		state.error = nil
		state.error_open = false
		request_image(state, row)
	end
	return true
end

local function move_by(state: State, delta: number): boolean
	local rows = rows_for(state)
	if #rows == 0 then
		return false
	end
	local index = 1
	for i, row in rows do
		if row.key == state.selected then
			index = i
			break
		end
	end
	if not state.selected then
		index = if delta > 0 then 0 else 1
	end
	return move_to(state, index + delta)
end

local function switch_tab(state: State, tab: string, cx: BlockCx)
	if tab ~= "discover" and tab ~= "installed" then
		return
	end
	if state.tab == tab then
		return
	end
	stash_query(state)
	state.tab = tab
	load_tab_query(state)
	state.detail_open = false
	state.confirm = nil
	state.error = nil
	state.error_open = false
	sync_selection(state)
	if tab == "installed" and not state.loading_installed and not state.busy and not state.update_busy then
		refresh_installed(state)
	end
	leave_search(state, cx)
end

local function switch_category(state: State, category: string, cx: BlockCx)
	leave_search(state, cx)
	state.category = category
	state.detail_open = false
	state.confirm = nil
	state.error = nil
	sync_selection(state)
end

local function switch_sort(state: State, sort: string, cx: BlockCx)
	if not SORT_LABEL[sort] then
		return
	end
	leave_search(state, cx)
	state.sort = sort
	state.detail_open = false
	state.confirm = nil
	state.error = nil
	state.error_open = false
	sync_selection(state)
end

local function switch_installed_sort(state: State, sort: string, cx: BlockCx)
	if not INSTALLED_SORT_LABEL[sort] then
		return
	end
	leave_search(state, cx)
	state.installed_sort = sort
	state.detail_open = false
	state.confirm = nil
	state.error = nil
	state.error_open = false
	sync_selection(state)
end

local function refresh_all(state: State, cx: BlockCx)
	if state.busy or state.update_busy then
		return
	end
	leave_search(state, cx)
	state.catalog_problem = nil
	state.installed_problem = nil
	state.error = nil
	state.error_open = false
	state.retry_op = nil
	maybe_check_update(state)
	refresh_catalog(state)
	refresh_installed(state, true)
end

local function retry_error(state: State, cx: BlockCx)
	local err = state.error
	if not err or state.busy or state.update_busy then
		return
	end
	state.error = nil
	state.error_open = false
	local op = state.retry_op
	state.retry_op = nil
	if err.retry == "self_update" then
		start_self_update(state, cx)
		return
	end
	if err.retry == "op" and op then
		if op.update_all then
			start_update_all(state, cx)
		else
			start_operation(state, op.argv, retry_busy(op))
		end
		return
	end
	refresh_all(state, cx)
end

-- ------------------------------------------------------------------ keys

local function search_key(state: State, key: Key, cx: BlockCx): boolean
	if key.name == "escape" then
		leave_search(state, cx)
		return true
	end
	if key.name == "enter" then
		leave_search_keep(state, cx)
		return true
	end
	if key.name == "tab" or key.name == "backtab" then
		local target = if state.tab == "discover" then "installed" else "discover"
		switch_tab(state, target, cx)
		return true
	end
	if key.name == "up" then
		leave_search_keep(state, cx)
		return move_by(state, -1)
	elseif key.name == "down" then
		leave_search_keep(state, cx)
		return move_by(state, 1)
	elseif key.name == "page_up" then
		leave_search_keep(state, cx)
		return move_by(state, -8)
	elseif key.name == "page_down" then
		leave_search_keep(state, cx)
		return move_by(state, 8)
	end
	if (key.ctrl or key.meta) and not key.alt then
		if key.name == "u" then
			return clear_query(state)
		elseif key.name == "left" then
			return move_query_cursor(state, 0)
		elseif key.name == "right" then
			return move_query_cursor(state, utf16_len(state.query))
		end
	end
	if key.ctrl or key.meta or key.alt then
		return false
	end
	if key.name == "left" then
		return move_query_cursor(state, prev_unit(state.query, state.query_cursor))
	elseif key.name == "right" then
		return move_query_cursor(state, next_unit(state.query, state.query_cursor))
	elseif key.name == "home" then
		return move_query_cursor(state, 0)
	elseif key.name == "end" then
		return move_query_cursor(state, utf16_len(state.query))
	elseif key.name == "backspace" then
		return backspace_query(state)
	elseif key.name == "delete" then
		return delete_query(state)
	end
	if key.text and key.text ~= "" then
		return insert_query(state, key.text)
	end
	if key.name == "space" then
		return insert_query(state, " ")
	end
	return false
end

local function key_handler(state: State, key: Key, cx: BlockCx): boolean?
	if not alive(state) then
		return false
	end
	if state.help_open then
		local help_key = string.lower(key.text or key.name)
		if key.name == "escape" or help_key == "?" then
			state.help_open = false
		end
		return true
	end
	if state.searching then
		return search_key(state, key, cx)
	end
	if key.ctrl or key.alt or key.meta then
		return false
	end
	local k = string.lower(key.text or key.name)
	if state.confirm then
		if key.name == "enter" or k == "y" then
			confirm_action(state, cx)
			return true
		elseif k == "n" then
			clear_confirm(state)
			return true
		end
	end
	if key.name == "up" or k == "k" then
		return move_by(state, -1)
	elseif key.name == "down" or k == "j" then
		return move_by(state, 1)
	elseif key.name == "page_up" then
		return move_by(state, -8)
	elseif key.name == "page_down" then
		return move_by(state, 8)
	elseif key.name == "home" or (k == "g" and not key.shift) then
		return move_to(state, 1)
	elseif key.name == "end" or (k == "g" and key.shift) then
		local rows = rows_for(state)
		return move_to(state, #rows)
	elseif k == "?" or key.name == "?" then
		state.help_open = true
		return true
	elseif k == "/" then
		state.help_open = false
		state.searching = true
		state.query_cursor = utf16_len(state.query)
		cx:frame({ { "focus", SEARCH_ID } })
		return true
	elseif key.name == "tab" or key.name == "backtab" then
		local target = if state.tab == "discover" then "installed" else "discover"
		switch_tab(state, target, cx)
		return true
	elseif key.name == "enter" then
		if state.selected then
			state.detail_open = true
			return true
		end
		return false
	elseif k == "i" and state.tab == "discover" then
		return start_install(state, cx)
	elseif k == "u" then
		if key.shift then
			return start_update_all(state, cx)
		end
		return start_update(state, cx)
	elseif k == "x" then
		if state.busy or state.update_busy then
			return false
		end
		local row = selected_row(state)
		local inst = current_installed(state, row)
		if not row or not inst or inst.id == SELF_ID then
			return false
		end
		ask_confirm(state, cx, if inst.linked then "unlink" else "remove")
		return state.confirm ~= nil
	elseif k == "o" then
		local row = selected_row(state)
		if row_repo_url(state, row) then
			open_repo(state, cx)
			return true
		end
		return false
	elseif k == "f" then
		local row = selected_row(state)
		if row_folder(state, row) then
			open_folder(state, cx)
			return true
		end
		return false
	elseif k == "r" then
		if state.busy or state.update_busy then
			return false
		end
		refresh_all(state, cx)
		return true
	elseif key.name == "escape" then
		if state.confirm then
			clear_confirm(state)
			return true
		elseif state.detail_open then
			state.detail_open = false
			return true
		elseif state.query ~= "" then
			return clear_query(state)
		end
		return false
	end
	return false
end

-- ------------------------------------------------------------------ events

local function event_handler(state: State, ev: UiEvent, cx: BlockCx)
	if not alive(state) then
		return
	end
	if ev.ev == "focus" and ev.id == SEARCH_ID then
		state.searching = true
		state.query_cursor = utf16_len(state.query)
		cx:frame({ { "focus", SEARCH_ID } })
		return
	end
	if ev.ev == "select" and ev.id == TABS_ID and type(ev.item) == "string" then
		switch_tab(state, ev.item, cx)
		return
	end
	if ev.ev == "action" and ev.id == SEARCH_ID then
		if ev.act == "clear" then
			clear_query(state)
		elseif ev.act == "search_blur" or ev.act == "outside" then
			leave_search(state, cx)
		end
		return
	end
	if ev.ev == "action" and ev.id == CATEGORY_ID and type(ev.act) == "string" then
		switch_category(state, ev.act, cx)
		return
	end
	if ev.ev == "action" and ev.id == SORT_ID and type(ev.act) == "string" then
		switch_sort(state, ev.act, cx)
		return
	end
	if ev.ev == "action" and ev.id == INSTALLED_SORT_ID and type(ev.act) == "string" then
		switch_installed_sort(state, ev.act, cx)
		return
	end
	if (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
		local item = ev.item
		if string.sub(item, 1, #LIST_PREFIX) == LIST_PREFIX then
			local key = string.sub(item, #LIST_PREFIX + 1)
			local changed = state.selected ~= key
			state.selected = key
			if changed then
				state.confirm = nil
				state.error = nil
				state.error_open = false
			end
			if ev.ev == "activate" then
				state.detail_open = true
			end
			leave_search_keep(state, cx)
			request_image(state, find_row(rows_for(state), key))
		end
		return
	end
	if ev.ev == "action" then
		local act = ev.act
		if act == "refresh" then
			refresh_all(state, cx)
		elseif act == "install" then
			start_install(state, cx)
		elseif act == "update" then
			start_update(state, cx)
		elseif act == "update_all" then
			start_update_all(state, cx)
		elseif act == "update_plugin" then
			start_self_update(state, cx)
		elseif act == "copy_update_cmd" then
			cx:copy("git pull --ff-only")
			cx:toast("success", "Copied", "git pull --ff-only")
		elseif act == "dismiss_update" then
			dismiss_update(state)
		elseif act == "remove" then
			ask_confirm(state, cx, "remove")
		elseif act == "unlink" then
			ask_confirm(state, cx, "unlink")
		elseif act == "cancel_confirm" then
			clear_confirm(state)
		elseif act == "confirm_action" then
			confirm_action(state, cx)
		elseif act == "open_folder" then
			open_folder(state, cx)
		elseif act == "open_repo" then
			open_repo(state, cx)
		elseif act == "open_shot" then
			open_shot(state, cx)
		elseif act == "retry_shot" then
			retry_shot(state)
		elseif act == "toggle_help" then
			if not state.help_open then
				leave_search(state, cx)
				state.help_open = true
			end
		elseif act == "close_help" then
			state.help_open = false
		elseif act == "toggle_problems" then
			state.problems_open = not state.problems_open
		elseif act == "back" then
			state.detail_open = false
			state.confirm = nil
		elseif act == "dismiss_error" then
			state.error = nil
			state.error_open = false
			state.retry_op = nil
		elseif act == "toggle_error_detail" then
			if state.error then
				state.error_open = not state.error_open
			end
		elseif act == "copy_error" then
			copy_error(state, cx)
		elseif act == "retry_error" then
			retry_error(state, cx)
		elseif act == "cancel_operation" then
			cancel_operation(state)
		elseif act == "recheck_updates" then
			if not state.busy and not state.update_busy then
				refresh_remote_heads(state, true)
				state.cx:render()
			end
		elseif act == "copy_source" then
			copy_field(state, cx, "source")
		elseif act == "copy_commit" then
			copy_field(state, cx, "commit")
		elseif act == "copy_checkout" then
			copy_field(state, cx, "checkout")
		elseif act == "copy_location" then
			copy_field(state, cx, "location")
		elseif act == "browse" then
			switch_tab(state, "discover", cx)
		elseif act == "clear_search" then
			clear_query(state)
		elseif act == "clear_filters" then
			state.query = ""
			state.query_cursor = 0
			state.category = "all"
			state.detail_open = false
			state.confirm = nil
			state.error = nil
			state.error_open = false
			sync_selection(state)
		end
	end
end

-- ------------------------------------------------------------------ view helpers

local function status_badge(text: string, tone: string, hint: string?): Node
	local node = ui.badge(text, tone)
	if hint then
		local props: any = node.p or {}
		props.title = hint
		props.aria = hint
		node.p = props
	end
	return node
end

local function installed_badges(state: State, inst: any): { Node }
	local out: { Node } = {}
	if inst then
		if inst.id == SELF_ID then
			table.insert(out, status_badge("This plugin", "info", "The Plugin Store itself."))
		elseif inst.linked then
			table.insert(out, status_badge("Linked", "info", "Loaded from a local checkout with tern plugin link."))
		else
			table.insert(out, status_badge("Installed", "success", "An installed copy managed by the Plugin Store."))
		end
		if update_available(state, inst) then
			table.insert(out, status_badge("Update available", "warning", "A newer commit is available on GitHub."))
		end
		if inst.status == "failed" then
			table.insert(out, status_badge("Failed", "error", "The plugin failed to load."))
		elseif inst.status == "disabled" then
			table.insert(out, status_badge("Disabled", "muted", "The plugin is disabled."))
		end
	end
	return out
end

local function catalog_badges(state: State, entry: any, inst: any): { Node }
	local out = installed_badges(state, inst)
	local status = entry.status
	if status == "archived" then
		table.insert(out, status_badge("Archived", "muted", "Archived on GitHub; kept for reference."))
	elseif status == "inactive" then
		table.insert(out, status_badge("Inactive", "warning", "No recent activity on GitHub."))
	elseif status == "unavailable" then
		table.insert(out, status_badge("Unavailable", "error", "The repository is unavailable; installation is disabled."))
	end
	return out
end

local function short_commit(commit: any): string?
	if type(commit) ~= "string" or commit == "" then
		return nil
	end
	return string.sub(commit, 1, 7)
end

local function folder_button(state: State, inst: any, labelled: boolean?): Node?
	if not inst or not inst.dir or inst.dir == "" then
		return nil
	end
	if labelled then
		return ui.button("Open folder", {
			key = "open-folder",
			icon = "folder-open",
			variant = "quiet",
			keys = { "f" },
			title = "Open plugin folder (F)",
			disabled = if state.busy ~= nil then "A plugin operation is in progress" else nil,
			actions = { click = "open_folder" },
		})
	end
	return ui.button(nil, {
		key = "open-folder",
		icon = "folder-open",
		variant = "quiet",
		title = "Open plugin folder (F)",
		aria = "Open plugin folder",
		disabled = if state.busy ~= nil then "A plugin operation is in progress" else nil,
		actions = { click = "open_folder" },
	})
end

local function blocked_reason(state: State, is_busy: boolean): string?
	if state.update_busy then
		return "Plugin Store is updating"
	end
	if state.busy and not is_busy then
		return "A plugin operation is in progress"
	end
	return nil
end

local function update_button_view(state: State, inst: any): (string, string, string?)
	local status = update_status(state, inst)
	local head = state.remote_heads[inst.id]
	if status == "current" then
		return "Reinstall", "Already at the latest commit; reinstall it from GitHub (U)", nil
	elseif status == "outdated" then
		return "Update", "Update to the latest commit from GitHub (U)", nil
	elseif head and head.checking then
		return "Checking…", "Checking GitHub for the latest commit", "Checking for updates"
	end
	return "Update", "Install the latest commit from GitHub (U)", nil
end

local function build_actions(state: State, row: any, entry: any, inst: any): Node
	local buttons: { Node } = {}
	local function is_busy(op: string): boolean
		return state.busy ~= nil and state.busy.key == row.key and state.busy.op == op
	end
	local function action_busy(op: string): boolean
		return is_busy(op)
	end

	if entry then
		if not inst then
			local busy = action_busy("install")
			local unavailable = entry.status == "unavailable"
			table.insert(buttons, ui.button("Install", {
				key = "install",
				icon = "download",
				variant = "primary",
				keys = { "i" },
				busy = busy,
				disabled = if unavailable
					then "This repository is unavailable"
					else blocked_reason(state, busy),
				actions = { click = "install" },
			}))
		elseif inst.linked then
			local folder = folder_button(state, inst, true)
			if folder then
				table.insert(buttons, folder)
			end
			if inst.id ~= SELF_ID then
				local busy = action_busy("unlink")
				table.insert(buttons, ui.button("Unlink", {
					key = "unlink",
					icon = "trash",
					variant = "danger",
					keys = { "x" },
					busy = busy,
					disabled = blocked_reason(state, busy),
					actions = { click = "unlink" },
				}))
			end
		else
			if inst.id ~= SELF_ID then
				local busy = action_busy("update")
				local label, hint, wait = update_button_view(state, inst)
				table.insert(buttons, ui.button(label, {
					key = "update",
					icon = "refresh",
					variant = "default",
					keys = { "u" },
					title = hint,
					busy = busy,
					disabled = blocked_reason(state, busy) or wait,
					actions = { click = "update" },
				}))
			end
			local folder = folder_button(state, inst)
			if folder then
				table.insert(buttons, folder)
			end
			if inst.id ~= SELF_ID then
				local removing = action_busy("remove")
				table.insert(buttons, ui.button("Remove", {
					key = "remove",
					icon = "trash",
					variant = "danger",
					keys = { "x" },
					busy = removing,
					disabled = blocked_reason(state, removing),
					actions = { click = "remove" },
				}))
			end
		end
		table.insert(buttons, ui.button("GitHub", {
			key = "github",
			icon = "open",
			variant = "quiet",
			keys = { "o" },
			disabled = blocked_reason(state, false),
			actions = { click = "open_repo" },
		}))
	elseif inst then
		if not inst.linked and inst.id ~= SELF_ID and installed_source(inst) then
			local busy = action_busy("update")
			local label, hint, wait = update_button_view(state, inst)
			table.insert(buttons, ui.button(label, {
				key = "update",
				icon = "refresh",
				variant = "default",
				keys = { "u" },
				title = hint,
				busy = busy,
				disabled = blocked_reason(state, busy) or wait,
				actions = { click = "update" },
			}))
		end
		local folder = folder_button(state, inst, true)
		if folder then
			table.insert(buttons, folder)
		end
		if inst.id ~= SELF_ID then
			local act = if inst.linked then "unlink" else "remove"
			local busy = action_busy(act)
			table.insert(buttons, ui.button(if inst.linked then "Unlink" else "Remove", {
				key = act,
				icon = "trash",
				variant = "danger",
				keys = { "x" },
				busy = busy,
				disabled = blocked_reason(state, busy),
				actions = { click = act },
			}))
		end
		if inst.origin_url then
			table.insert(buttons, ui.button("GitHub", {
				key = "github",
				icon = "open",
				variant = "quiet",
				keys = { "o" },
				disabled = blocked_reason(state, false),
				actions = { click = "open_repo" },
			}))
		end
	end

	return ui.node("row", {
		key = "actions",
		role = "store.actions",
		gap = "xs",
		align = "center",
		wrap = true,
	}, buttons)
end

local function build_confirm(state: State, row: any, inst: any): Node?
	local confirm = state.confirm
	if not confirm or confirm.key ~= row.key or not inst then
		return nil
	end
	local remove = confirm.act == "remove"
	local text = if remove
		then "Remove " .. inst.name .. "? This deletes Tern's installed copy."
		else "Unlink " .. inst.name .. "? Your local checkout stays on disk."
	return ui.node("row", {
		key = "confirm",
		role = "store.confirm",
		gap = "sm",
		align = "center",
		wrap = true,
	}, {
		ui.node("text", {
			key = "text",
			role = "store.confirm-text",
			grow = 1,
			spans = { ui.span(text, "warning") },
		}),
		ui.node("row", {
			key = "buttons",
			role = "store.confirm-buttons",
			gap = "xs",
			align = "center",
		}, {
			ui.button("Cancel", {
				key = "cancel",
				variant = "quiet",
				size = "sm",
				keys = { "n" },
				title = "Cancel (N or Esc)",
				actions = { click = "cancel_confirm" },
			}),
			ui.button(if remove then "Remove" else "Unlink", {
				key = "confirm",
				variant = "danger",
				size = "sm",
				keys = { "y" },
				title = "Confirm (Y or Enter)",
				actions = { click = "confirm_action" },
			}),
		}),
	})
end

local function kv_node(key: string, items: { { any } }): Node
	local node = ui.kv(items)
	local props: any = node.p or {}
	props.key = key
	props.role = "store.meta"
	node.p = props
	return node
end

local function copy_actions_row(state: State, row: any): Node?
	local buttons: { Node } = {}
	local function add(field: string, act: string, label: string)
		if meta_value(state, row, field) then
			table.insert(buttons, ui.button(label, {
				key = "copy-" .. field,
				icon = "copy",
				variant = "quiet",
				size = "sm",
				title = label,
				actions = { click = act },
			}))
		end
	end
	add("source", "copy_source", "Copy source")
	add("checkout", "copy_checkout", "Copy checkout")
	add("location", "copy_location", "Copy location")
	add("commit", "copy_commit", "Copy commit")
	if #buttons == 0 then
		return nil
	end
	return ui.node("row", {
		key = "meta-actions",
		role = "store.meta-actions",
		gap = "xs",
		align = "center",
		wrap = true,
	}, buttons)
end

local function build_shot(state: State, entry: any): { Node }
	local out: { Node } = {}
	if not entry or type(entry.screenshot) ~= "string" or entry.screenshot == "" then
		return out
	end
	local image = state.images[entry.key]
	if image and image.blob then
		table.insert(out, ui.node("image", {
			key = "shot",
			role = "store.shot",
			blob = image.blob,
			alt = entry.name .. " screenshot",
			w = 640,
			h = 320,
		}))
	elseif image and image.failed then
		table.insert(out, ui.node("row", {
			key = "shot-failed",
			role = "store.shot-placeholder",
			gap = "sm",
			align = "center",
			justify = "between",
		}, {
			ui.node("text", {
				key = "text",
				role = "store.notice-text",
				grow = 1,
				spans = { ui.span("Screenshot couldn't be loaded.", "muted") },
			}),
			ui.button("Retry", {
				key = "retry",
				variant = "quiet",
				size = "sm",
				actions = { click = "retry_shot" },
			}),
		}))
	else
		table.insert(out, ui.node("row", {
			key = "shot-loading",
			role = "store.shot-placeholder",
			align = "center",
			justify = "center",
		}, {
			ui.node("text", {
				key = "text",
				spans = { ui.span("Loading screenshot…", "muted") },
			}),
		}))
	end
	table.insert(out, ui.node("row", {
		key = "shot-actions",
		role = "store.shot-actions",
		gap = "sm",
		align = "center",
	}, {
		ui.button("Open full size", {
			key = "open-shot",
			icon = "open",
			variant = "quiet",
			size = "sm",
			title = "Open screenshot in your browser",
			actions = { click = "open_shot" },
		}),
	}))
	return out
end

local function catalog_detail(state: State, row: any, entry: any, inst: any): { Node }
	local out: { Node } = {}
	local title_children: { Node } = {
		ui.node("text", {
			key = "name",
			role = "store.name",
			spans = { ui.span(entry.name, "strong") },
		}),
	}
	for _, badge in catalog_badges(state, entry, inst) do
		table.insert(title_children, badge)
	end
	table.insert(out, ui.node("row", {
		key = "title-row",
		role = "store.title-row",
		gap = "sm",
		align = "center",
		wrap = true,
	}, title_children))
	table.insert(out, ui.node("text", {
		key = "byline",
		role = "store.byline",
		spans = {
			ui.span(entry.repo_label, "muted"),
			ui.span("  ·  " .. entry.section_path, "muted"),
		},
	}))
	if entry.description ~= "" then
		table.insert(out, ui.node("text", {
			key = "description",
			role = "store.desc",
			spans = { ui.span(entry.description, "muted") },
		}))
	end
	table.insert(out, build_actions(state, row, entry, inst))
	local confirm = build_confirm(state, row, inst)
	if confirm then
		table.insert(out, confirm)
	end
	if inst and inst.status == "failed" and inst.status_error then
		table.insert(out, ui.node("text", {
			key = "failure",
			role = "store.detail-note",
			tone = "error",
			spans = { ui.span("Load error: " .. inst.status_error, "error") },
		}))
	end
	for _, shot in build_shot(state, entry) do
		table.insert(out, shot)
	end

	local meta_items: { { any } } = {
		{ "Stars", tostring(entry.stars) },
		{ "Updated", if entry.pushed ~= "" then catalog.age_date(entry.pushed) else "—" },
		{ "Category", entry.section_path },
		{ "Source", entry.source },
	}
	if inst then
		local kind = if inst.linked then "linked checkout" else "GitHub copy"
		local installed_text = if inst.version ~= "" then "v" .. inst.version .. "  ·  " .. kind else kind
		table.insert(meta_items, { "Installed", installed_text })
		local commit = short_commit(inst.origin_commit)
		if commit then
			table.insert(meta_items, { "Commit", commit })
		end
	end
	local copy_row = copy_actions_row(state, row)
	if copy_row then
		table.insert(out, copy_row)
	end
	table.insert(out, kv_node("meta", meta_items))
	return out
end

local function installed_detail(state: State, row: any, inst: any): { Node }
	local out: { Node } = {}
	local title_children: { Node } = {
		ui.node("text", {
			key = "name",
			role = "store.name",
			spans = { ui.span(inst.name, "strong") },
		}),
	}
	for _, badge in installed_badges(state, inst) do
		table.insert(title_children, badge)
	end
	table.insert(out, ui.node("row", {
		key = "title-row",
		role = "store.title-row",
		gap = "sm",
		align = "center",
		wrap = true,
	}, title_children))
	local byline = inst.id
	if inst.version ~= "" then
		byline ..= "  ·  v" .. inst.version
	end
	if inst.linked then
		byline ..= "  ·  linked checkout"
	else
		byline ..= "  ·  installed copy"
	end
	table.insert(out, ui.node("text", {
		key = "byline",
		role = "store.byline",
		spans = { ui.span(byline, "muted") },
	}))
	table.insert(out, ui.node("text", {
		key = "description",
		role = "store.desc",
		spans = { ui.span(if inst.description ~= "" then inst.description else "No description provided.", "muted") },
	}))
	table.insert(out, build_actions(state, row, nil, inst))
	local confirm = build_confirm(state, row, inst)
	if confirm then
		table.insert(out, confirm)
	end
	if inst.status == "failed" and inst.status_error then
		table.insert(out, ui.node("text", {
			key = "failure",
			role = "store.detail-note",
			tone = "error",
			spans = { ui.span("Load error: " .. inst.status_error, "error") },
		}))
	end
	local meta_items: { { any } } = {
		{ "Version", if inst.version ~= "" then inst.version else "—" },
		{ "Plugin ID", inst.id },
	}
	if inst.linked and inst.link_path then
		table.insert(meta_items, { "Checkout", inst.link_path })
	else
		if inst.dir and inst.dir ~= "" then
			table.insert(meta_items, { "Location", inst.dir })
		end
		if inst.origin_url then
			table.insert(meta_items, { "Repository", inst.origin_url })
			local source = installed_source(inst)
			if source and type(inst.origin_path) == "string" and inst.origin_path ~= "" then
				table.insert(meta_items, { "Source", source })
			end
			local commit = short_commit(inst.origin_commit)
			if commit then
				table.insert(meta_items, { "Commit", commit })
			end
		end
	end
	local copy_row = copy_actions_row(state, row)
	if copy_row then
		table.insert(out, copy_row)
	end
	table.insert(out, kv_node("meta", meta_items))
	return out
end

local function empty_node(
	key: string,
	icon: string,
	title: string,
	text: string,
	buttons: { Node }?,
	tone: string?
): Node
	local props: any = {
		key = key,
		icon = icon,
		title = title,
		text = text,
		grow = 1,
	}
	if tone then
		props.tone = tone
	end
	return ui.node("empty", props, buttons or {})
end

local function notice_node(
	key: string,
	tone: string,
	text: string,
	detail: string?,
	actions: { { label: string, act: string, busy: boolean?, disabled: boolean? } }?
): Node
	local spans: { any } = { ui.span(text, if tone == "error" then "error" else "warning") }
	if detail and detail ~= "" then
		table.insert(spans, ui.span("  " .. detail, "muted"))
	end
	local children: { Node } = {
		ui.node("text", {
			key = "text",
			role = "store.notice-text",
			grow = 1,
			spans = spans,
		}),
	}
	if actions then
		for index, action in actions do
			table.insert(children, ui.button(action.label, {
				key = "action-" .. tostring(index),
				variant = "quiet",
				size = "sm",
				busy = action.busy,
				disabled = action.disabled,
				actions = { click = action.act },
			}))
		end
	end
	return ui.node("row", {
		key = key,
		role = "store.notice",
		tone = if tone == "error" then "error" else "warning",
		gap = "sm",
		align = "center",
		wrap = true,
	}, children)
end

local function highlight_spans(text: string, terms: { string }): any
	if #terms == 0 then
		return text
	end
	local segments = catalog.segments(text, terms)
	local any_hit = false
	for _, segment in segments do
		if segment.hit then
			any_hit = true
			break
		end
	end
	if not any_hit then
		return text
	end
	local out: { any } = {}
	for _, segment in segments do
		if segment.hit then
			table.insert(out, ui.span(segment.text, "mark"))
		else
			table.insert(out, segment.text)
		end
	end
	return out
end

local function build_list(state: State, rows: { any }): Node
	local items: { Node } = {}
	local terms = catalog.query_terms(state.query)
	for _, row in rows do
		local entry = row.entry
		local inst = row.installed
		local name: string
		local description: string
		local parts: { any } = {}
		local function add(text: string, tone: string?)
			if #parts > 0 then
				table.insert(parts, "  ·  ")
			end
			table.insert(parts, ui.span(text, tone))
		end
		if entry then
			name = entry.name
			description = if entry.description ~= "" then entry.description else "No description provided."
			if inst then
				if inst.linked then
					add("Linked", "muted")
				elseif update_available(state, inst) then
					add("Update", "warning")
				else
					add("Installed", "success")
				end
			end
			if state.tab == "discover" then
				if state.sort == "stars" then
					add("★ " .. catalog.compact_stars(entry.stars), "muted")
				elseif state.sort == "updated" and entry.pushed ~= "" then
					add(catalog.age_date(entry.pushed), "muted")
				end
			end
		else
			name = inst.name
			description = if inst.description ~= "" then inst.description else "No description provided."
			if inst.linked then
				add("Linked", "muted")
			elseif inst.status == "failed" then
				add("Failed", "error")
			elseif inst.status == "disabled" then
				add("Disabled", "muted")
			elseif update_available(state, inst) then
				add("Update", "warning")
			end
		end
		table.insert(items, ui.node("item", {
			key = row.key,
			label = highlight_spans(name, terms),
			detail = highlight_spans(description, terms),
			value = if #parts > 0 then parts else nil,
		}))
	end
	return ui.node("list", {
		key = "list",
		grow = 1,
		max = 1,
		virtual = true,
		selected = if state.selected then LIST_PREFIX .. state.selected else nil,
		filter = state.query,
		empty = { ui.span("No matches", "muted") },
	}, items)
end

local function list_pane(state: State, rows: { any }): Node
	local children: { Node } = {}
	if state.tab == "discover" then
		if #rows > 0 then
			table.insert(children, build_list(state, rows))
		elseif not state.catalog_loaded then
			if state.loading_catalog then
				table.insert(children, empty_node(
					"empty",
					"package",
					"Loading plugins…",
					"Fetching the latest catalog from Awesome Tern."
				))
			else
				table.insert(children, empty_node(
					"empty",
					"package",
					"Nothing to browse yet",
					"Retry the catalog from the banner above."
				))
			end
		elseif #state.entries == 0 then
			table.insert(children, empty_node(
				"empty",
				"package",
				"No plugins available",
				"The catalog has no installable plugins right now."
			))
		else
			local buttons: { Node } = {
				ui.button("Clear filters", {
					key = "clear",
					variant = "quiet",
					actions = { click = "clear_filters" },
				}),
			}
			table.insert(children, empty_node(
				"empty",
				"search",
				"No plugins match",
				"Try another search or category.",
				buttons
			))
		end
	else
		if #rows > 0 then
			table.insert(children, build_list(state, rows))
		elseif not state.installed_loaded then
			if state.loading_installed then
				table.insert(children, empty_node(
					"empty",
					"package",
					"Loading installed plugins…",
					"Checking Tern's plugin folder."
				))
			else
				table.insert(children, empty_node(
					"empty",
					"package",
					"Couldn't read installed plugins",
					"Retry from the banner above.",
					{
						ui.button("Retry", {
							key = "retry",
							variant = "quiet",
							actions = { click = "refresh" },
						}),
					}
				))
			end
		elseif state.installed_problem then
			table.insert(children, empty_node(
				"empty",
				"package",
				"Couldn't read installed plugins",
				state.installed_problem,
				{
					ui.button("Retry", {
						key = "retry",
						variant = "quiet",
						actions = { click = "refresh" },
					}),
				},
				"error"
			))
		elseif #state.installed == 0 then
			table.insert(children, empty_node(
				"empty",
				"package",
				"No plugins installed",
				"Find a community plugin in Discover and install it here.",
				{
					ui.button("Browse plugins", {
						key = "browse",
						variant = "primary",
						actions = { click = "browse" },
					}),
				}
			))
		else
			table.insert(children, empty_node(
				"empty",
				"search",
				"No installed plugins match",
				"Try another search.",
				{
					ui.button("Clear search", {
						key = "clear",
						variant = "quiet",
						actions = { click = "clear_search" },
					}),
				}
			))
		end
	end
	return ui.node("col", {
		key = "listpane",
		role = "store.list-pane",
		gap = "none",
	}, children)
end

local function detail_pane(state: State, row: any): Node
	local children: { Node } = {
		ui.button("Plugins", {
			key = "back",
			icon = "arrow-left",
			variant = "quiet",
			size = "sm",
			role = "store.back",
			actions = { click = "back" },
		}),
	}
	if not row then
		table.insert(children, empty_node(
			"empty-detail",
			"package",
			"Select a plugin",
			"Pick a plugin to see its details and actions."
		))
	elseif row.entry then
		for _, node in catalog_detail(state, row, row.entry, row.installed) do
			table.insert(children, node)
		end
	elseif row.installed then
		for _, node in installed_detail(state, row, row.installed) do
			table.insert(children, node)
		end
	end
	return ui.node("col", {
		key = "detail",
		role = "store.detail",
		gap = "md",
	}, children)
end

local KEYBOARD_HELP = {
	{ "↑ / ↓, k / j", "Move the selection" },
	{ "PgUp / PgDn", "Jump eight rows" },
	{ "Home / End, g / G", "First or last plugin" },
	{ "Enter", "Open details on narrow panes" },
	{ "i", "Install the selected plugin" },
	{ "u", "Update or reinstall the installed copy" },
	{ "Shift+U", "Update all outdated plugins" },
	{ "x", "Remove or unlink the installed copy" },
	{ "o", "Open the repository on GitHub" },
	{ "f", "Open the plugin folder" },
	{ "/", "Search" },
	{ "Tab", "Switch Discover and Installed" },
	{ "r", "Refresh catalog and installed plugins" },
	{ "y / n", "Confirm or cancel a pending action" },
	{ "Esc", "Close shortcuts, go back, leave search or clear the query" },
	{ "?", "Show or hide these shortcuts" },
}

local function help_layer(): Node
	local rows: { Node } = {}
	for index, item in KEYBOARD_HELP do
		table.insert(rows, ui.node("row", {
			key = "help-row-" .. tostring(index),
			role = "store.help-row",
			gap = "sm",
			align = "center",
		}, {
			ui.node("text", {
				key = "keys",
				role = "store.help-keys",
				spans = { ui.span(item[1], "key") },
			}),
			ui.node("text", {
				key = "desc",
				role = "store.help-desc",
				spans = { ui.span(item[2], "muted") },
			}),
		}))
	end
	return ui.col({
		ui.node("overlay", {
			key = "help",
			role = "store.help-dialog",
			head = "Keyboard shortcuts",
			size = "lg",
			modal = true,
			["end"] = "layer.help.close",
			actions = { outside = "close_help" },
		}, {
			ui.button("Close", {
				key = "close",
				variant = "quiet",
				size = "sm",
				keys = { "esc" },
				actions = { click = "close_help" },
			}),
			ui.node("col", { key = "grid", role = "store.help-grid" }, rows),
		}),
	})
end

local function filter_menu(
	state: State,
	id: string,
	text: string,
	header: string,
	group: string,
	options: { { string } },
	value: string
): Node
	local items: { any } = { { header = header } }
	for _, option in options do
		table.insert(items, {
			id = option[1],
			label = option[2],
			radio = group,
			checked = value == option[1],
		})
	end
	local key = if id == CATEGORY_ID then "category" elseif id == SORT_ID then "sort" else "installed-sort"
	return ui.node("menu", {
		key = key,
		text = text,
		icon = if id == CATEGORY_ID then "layers" else nil,
		variant = "dense",
		trigger = "quiet",
		caret = true,
		align = "end",
		title = header .. ": " .. text,
		aria = header,
		items = items,
	})
end

-- ------------------------------------------------------------------ view

local function installed_tab_label(count: number, outdated: number): { any }
	local label: { any } = {
		ui.span("Installed "),
		ui.span(tostring(count), "muted"),
	}
	if outdated > 0 then
		table.insert(
			label,
			ui.span("  ·  " .. tostring(outdated) .. if outdated == 1 then " update" else " updates", "warning")
		)
	end
	return label
end

local function update_view(state: State): Node?
	local latest = state.update_latest
	if not latest then
		return nil
	end
	local spans: { any } = {
		ui.span(
			if state.update_busy then "Updating to v" .. latest .. "…" else "Update available: v" .. latest,
			"accent"
		),
	}
	if not state.update_busy then
		if state.current_version then
			table.insert(spans, ui.span("  ·  current v" .. state.current_version, "muted"))
		end
		if state.update_linked then
			table.insert(spans, ui.span("  ·  linked checkout", "muted"))
		end
	end
	local children: { Node } = {
		ui.node("icon", { key = "icon", name = "download", tone = "accent" }),
		ui.node("text", {
			key = "text",
			role = "store.notice-text",
			grow = 1,
			spans = spans,
		}),
	}
	if state.update_linked then
		table.insert(children, ui.button("Copy git pull", {
			key = "copy-update",
			icon = "copy",
			size = "sm",
			disabled = if state.update_busy then "Updating Plugin Store" else nil,
			actions = { click = "copy_update_cmd" },
		}))
	else
		table.insert(children, ui.button("Update now", {
			key = "update-now",
			icon = "download",
			variant = "primary",
			size = "sm",
			busy = state.update_busy,
			disabled = if state.update_busy then "Updating Plugin Store"
				elseif state.busy then "A plugin operation is in progress"
				else nil,
			actions = { click = "update_plugin" },
		}))
	end
	table.insert(children, ui.button(nil, {
		key = "update-dismiss",
		icon = "x",
		variant = "quiet",
		size = "sm",
		title = "Dismiss",
		aria = "Dismiss update notice",
		disabled = if state.update_busy then "Updating Plugin Store" else nil,
		actions = { click = "dismiss_update" },
	}))
	return ui.node("row", {
		key = "update",
		role = "store.update",
		gap = "sm",
		align = "center",
		wrap = true,
	}, children)
end

local function view(state: State): BlockView
	local rows = rows_for(state)
	local row = find_row(rows, state.selected)
	local installed_count = 0
	for _ in state.installed do
		installed_count += 1
	end
	local counts = update_counts(state)

	local fresh = if state.loading_catalog
		then "Updating…"
		elseif state.catalog_fetched_at
			then "Updated " .. catalog.relative_time(state.catalog_fetched_at)
			else ""
	local subtitle_count: string
	if state.tab == "installed" then
		if not state.installed_loaded then
			subtitle_count = "Installed plugins"
		elseif state.query ~= "" then
			subtitle_count = tostring(#rows) .. " of " .. plural(installed_count, "installed plugin", "installed plugins")
		else
			subtitle_count = plural(installed_count, "installed plugin", "installed plugins")
		end
	elseif not state.catalog_loaded then
		subtitle_count = "Community plugins for Tern"
	elseif state.query ~= "" or state.category ~= "all" then
		subtitle_count = tostring(#rows) .. " of " .. plural(#state.entries, "plugin", "plugins")
	else
		subtitle_count = plural(#state.entries, "plugin", "plugins") .. " for Tern"
	end
	local head_right: { Node } = {}
	if fresh ~= "" then
		table.insert(head_right, ui.node("text", {
			key = "fresh",
			role = "store.fresh",
			spans = { ui.span(fresh, "muted") },
		}))
	end
	table.insert(head_right, ui.button("Shortcuts", {
		key = "help",
		variant = "quiet",
		keys = { "?" },
		title = "Keyboard shortcuts (?)",
		on = state.help_open,
		actions = { click = "toggle_help" },
	}))
	table.insert(head_right, ui.button(nil, {
		key = "refresh",
		icon = "refresh",
		variant = "quiet",
		title = "Refresh catalog (R)",
		aria = "Refresh catalog",
		busy = state.loading_catalog and state.busy == nil and not state.update_busy,
		disabled = if state.update_busy
			then "Plugin Store is updating"
			elseif state.busy ~= nil
				then "A plugin operation is in progress"
				elseif state.loading_installed and not state.loading_catalog
					then "Refreshing installed plugins"
					else nil,
		actions = { click = "refresh" },
	}))
	local head = ui.node("row", {
		key = "head",
		role = "store.head",
		gap = "md",
		align = "center",
		justify = "between",
	}, {
		ui.node("col", { key = "heading", gap = "xs" }, {
			ui.node("text", {
				key = "title",
				role = "store.title",
				spans = { ui.span("Plugin Store", "strong") },
			}),
			ui.node("text", {
				key = "subtitle",
				role = "store.subtitle",
				spans = {
					ui.span(subtitle_count .. "  ·  ", "muted"),
					ui.link("Awesome Tern", SOURCE_URL, "muted"),
				},
			}),
		}),
		ui.node("row", {
			key = "head-right",
			role = "store.head-right",
			gap = "sm",
			align = "center",
		}, head_right),
	})

	local toolbar_children: { Node } = {
		ui.node("tabs", {
			key = "tabs",
			variant = "segmented",
			active = state.tab,
			items = {
				{ id = "discover", label = "Discover" },
				{
					id = "installed",
					label = installed_tab_label(installed_count, counts.outdated),
				},
			},
		}),
		ui.node("input", {
			key = "search",
			grow = 1,
			text = state.query,
			cursor = state.query_cursor,
			placeholder = if state.tab == "installed" then "Search installed plugins" else "Search plugins",
			icon = "search",
			keys = { "/" },
			clear = true,
			actions = { outside = "search_blur" },
		}),
	}
	if state.tab == "discover" then
		local category_text = if state.category == "all" then "All categories" else state.category
		table.insert(toolbar_children, filter_menu(
			state,
			CATEGORY_ID,
			category_text,
			"Category",
			"category",
			categories_for(state),
			state.category
		))
		table.insert(toolbar_children, filter_menu(
			state,
			SORT_ID,
			SORT_LABEL[state.sort] or "Sort",
			"Sort by",
			"sort",
			SORT_OPTIONS,
			state.sort
		))
	else
		local jobs = update_jobs_for(state)
		local updating = state.busy ~= nil and state.busy.op == "update_all"
		if counts.checking > 0 and not updating then
			table.insert(toolbar_children, ui.node("text", {
				key = "update-status",
				role = "store.update-status",
				spans = { ui.span("Checking for updates…", "muted") },
			}))
		end
		if #jobs > 0 or updating then
			local label = if updating then "Updating…" else "Update all (" .. tostring(#jobs) .. ")"
			table.insert(toolbar_children, ui.button(label, {
				key = "update-all",
				icon = "refresh",
				variant = "default",
				busy = updating,
				disabled = if state.update_busy
					then "Plugin Store is updating"
					elseif state.busy and not updating then "A plugin operation is in progress"
					else nil,
				title = "Update all outdated plugins",
				actions = { click = "update_all" },
			}))
		end
		if state.installed_loaded then
			table.insert(toolbar_children, filter_menu(
				state,
				INSTALLED_SORT_ID,
				INSTALLED_SORT_LABEL[state.installed_sort] or "Sort",
				"Sort installed plugins",
				"installed_sort",
				INSTALLED_SORT_OPTIONS,
				state.installed_sort
			))
		end
	end
	local toolbar = ui.node("row", {
		key = "toolbar",
		role = "store.toolbar",
		gap = "sm",
		align = "center",
		wrap = true,
	}, toolbar_children)

	local notices: { Node } = {}
	local update = update_view(state)
	if update then
		table.insert(notices, update)
	end
	if state.catalog_problem then
		table.insert(notices, notice_node(
			"catalog-notice",
			state.catalog_problem.tone,
			state.catalog_problem.text,
			state.catalog_problem.detail,
			{
				{
					label = "Retry",
					act = "refresh",
					busy = state.loading_catalog,
					disabled = state.loading_catalog,
				},
			}
		))
	end
	if state.error then
		local spans: { any } = { ui.span(state.error.title, "error") }
		if state.error.detail and state.error.detail ~= "" then
			table.insert(spans, ui.span("  " .. state.error.detail, "muted"))
		end
		local error_children: { Node } = {
			ui.node("text", {
				key = "text",
				role = "store.notice-text",
				grow = 1,
				spans = spans,
			}),
		}
		if state.error.retry and not state.busy then
			table.insert(error_children, ui.button("Retry", {
				key = "retry",
				icon = "refresh",
				variant = "default",
				size = "sm",
				actions = { click = "retry_error" },
			}))
		end
		table.insert(error_children, ui.button("Copy", {
			key = "copy",
			variant = "quiet",
			size = "sm",
			title = "Copy error details",
			actions = { click = "copy_error" },
		}))
		if state.error.full and state.error.full ~= "" and state.error.full ~= state.error.detail then
			table.insert(error_children, ui.button(if state.error_open then "Hide" else "Details", {
				key = "details",
				variant = "quiet",
				size = "sm",
				actions = { click = "toggle_error_detail" },
			}))
		end
		table.insert(error_children, ui.button("Dismiss", {
			key = "dismiss",
			variant = "quiet",
			size = "sm",
			actions = { click = "dismiss_error" },
		}))
		table.insert(notices, ui.node("row", {
			key = "error-notice",
			role = "store.notice",
			tone = "error",
			gap = "sm",
			align = "center",
			wrap = true,
		}, error_children))
		if state.error_open and state.error.full and state.error.full ~= "" then
			table.insert(notices, ui.node("col", {
				key = "error-detail",
				role = "store.problems",
			}, {
				ui.node("text", {
					key = "text",
					role = "store.problem",
					spans = { ui.span(state.error.full, "muted") },
				}),
			}))
		end
	end
	if state.tab == "installed" and counts.failed > 0 and state.installed_loaded and not (state.busy and state.busy.op == "update_all") then
		table.insert(notices, notice_node(
			"updates-notice",
			"warning",
			"Couldn't check for updates.",
			plural(counts.failed, "plugin", "plugins") .. " could not be checked.",
			{
				{
					label = "Retry",
					act = "recheck_updates",
					busy = counts.checking > 0,
					disabled = state.busy ~= nil or state.update_busy or state.loading_installed,
				},
			}
		))
	end
	if state.tab == "installed" and state.installed_problem and state.installed_loaded then
		table.insert(notices, notice_node(
			"installed-notice",
			"error",
			"Couldn't read installed plugins.",
			state.installed_problem,
			{
				{
					label = "Retry",
					act = "refresh",
					busy = state.loading_installed,
					disabled = state.loading_installed,
				},
			}
		))
	end
	if state.tab == "installed" and #state.plugin_problems > 0 then
		local extra = #state.plugin_problems - 1
		local detail = state.plugin_problems[1]
		if not state.problems_open and extra > 0 then
			detail ..= "  (+" .. tostring(extra) .. " more)"
		end
		table.insert(notices, notice_node(
			"problems-notice",
			"warning",
			plural(#state.plugin_problems, "plugin package needs attention", "plugin packages need attention")
				.. ".",
			detail,
			{
				{ label = if state.problems_open then "Hide" else "Details", act = "toggle_problems" },
				{ label = "Refresh", act = "refresh", busy = state.loading_installed, disabled = state.loading_installed },
			}
		))
		if state.problems_open then
			local lines: { Node } = {}
			for index, problem in state.plugin_problems do
				table.insert(lines, ui.node("text", {
					key = "problem-" .. tostring(index),
					role = "store.problem",
					spans = { ui.span(problem, "muted") },
				}))
			end
			table.insert(notices, ui.node("col", {
				key = "problems-panel",
				role = "store.problems",
				gap = "xs",
			}, lines))
		end
	end
	local progress: Node? = nil
	if state.busy then
		local proc = state.proc
		local cancelling = proc ~= nil and proc.cancelling == true
		local progress_text: string
		if cancelling then
			progress_text = "Cancelling " .. state.busy.name .. "…"
		else
			progress_text = busy_progress_text(state.busy)
			local elapsed = busy_elapsed_text(state.busy)
			if elapsed ~= "" then
				progress_text ..= "  ·  " .. elapsed
			end
		end
		local progress_children: { Node } = {
			ui.node("text", {
				key = "text",
				role = "store.progress-text",
				grow = 1,
				spans = { ui.span(progress_text, "strong") },
			}),
		}
		if proc ~= nil and proc.child ~= nil then
			table.insert(progress_children, ui.button(if cancelling then "Cancelling…" else "Cancel", {
				key = "cancel",
				variant = "quiet",
				size = "sm",
				disabled = if cancelling then "Stopping the command" else nil,
				title = "Stop this operation",
				actions = { click = "cancel_operation" },
			}))
		end
		progress = ui.node("row", {
			key = "progress",
			role = "store.progress",
			gap = "sm",
			align = "center",
			wrap = true,
		}, progress_children)
	end

	local body = ui.node("row", {
		key = "body",
		role = if state.detail_open then "store.body.detail" else "store.body",
		gap = "none",
		align = "stretch",
	}, {
		list_pane(state, rows),
		detail_pane(state, row),
	})

	local main_children: { Node } = { head, toolbar }
	if progress then
		table.insert(main_children, progress)
	end
	for _, notice in notices do
		table.insert(main_children, notice)
	end
	table.insert(main_children, body)

	local layer: Node? = nil
	if state.help_open then
		layer = help_layer()
	end

	return {
		main = ui.node("col", { key = "root" }, main_children),
		layer = layer,
	}
end

-- ------------------------------------------------------------------ block

local function schedule_catalog_refresh(state: State)
	tern.timer(CATALOG_REFRESH_CHECK_MS, function()
		if not alive(state) then
			return
		end
		maybe_check_update(state)
		if
			not state.busy
			and not state.update_busy
			and not state.loading_catalog
			and os.time() - (state.catalog_fetched_at or 0) >= CATALOG_TTL
		then
			refresh_catalog(state)
		end
		schedule_catalog_refresh(state)
	end)
end

tern.block.define("store", {
	init = function(cx: BlockCx, _args: { string }, saved: any): State
		local state = new_state(cx, saved)
		state.current_version = read_local_version()
		state.update_latest = saved_update_available(state.current_version)
		state.update_linked = linked_checkout()
		running[cx.pane] = state
		load_cache(state)
		refresh_installed(state)
		refresh_catalog(state)
		maybe_check_update(state)
		schedule_catalog_refresh(state)
		if state.busy then
			ensure_busy_tick(state)
		end
		return state
	end,
	unmount = function(state: State, _cx: BlockCx)
		if running[state.cx.pane] == state then
			running[state.cx.pane] = nil
		end
	end,
	title = function(state: State): string
		if state.tab == "installed" then
			return "Plugin Store — Installed"
		end
		return "Plugin Store"
	end,
	key = key_handler,
	event = event_handler,
	view = view,
	save = save_state,
	font = "sans",
})
