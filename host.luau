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

local LIST_PREFIX = "main.body.listpane.list."
local SEARCH_ID = "main.toolbar.search"
local TABS_ID = "main.toolbar.tabs"
local CATEGORY_ID = "main.toolbar.category"
local SORT_ID = "main.toolbar.sort"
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

type Problem = { tone: string, text: string, detail: string? }

type ImageState = { loading: boolean?, blob: string?, failed: boolean? }

type Busy = {
	op: string,
	key: string,
	name: string,
	plugin_id: string?,
	source_key: string?,
	started: number,
}

type Confirm = {
	act: string,
	key: string,
	plugin_id: string,
	name: string,
}

type ErrorInfo = { title: string, detail: string? }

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
	category: string,
	sort: string,
	selected: string?,
	detail_open: boolean,
	searching: boolean,
	images: { [string]: ImageState },
	confirm: Confirm?,
	busy: Busy?,
	busy_checks: number,
	error: ErrorInfo?,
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
	if op ~= "install" and op ~= "update" and op ~= "remove" and op ~= "unlink" then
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
	}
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
		category = "all",
		sort = "stars",
		selected = nil,
		detail_open = false,
		searching = false,
		images = {},
		confirm = nil,
		busy = nil,
		busy_checks = 0,
		error = nil,
	}
	if type(saved) == "table" then
		if saved.tab == "installed" then
			state.tab = "installed"
		end
		if type(saved.query) == "string" then
			state.query = single_line(saved.query)
		end
		state.query_cursor = utf16_len(state.query)
		if type(saved.category) == "string" and saved.category ~= "" then
			state.category = saved.category
		end
		if type(saved.sort) == "string" and SORT_LABEL[saved.sort] then
			state.sort = saved.sort
		end
		if type(saved.selected) == "string" then
			state.selected = saved.selected
		end
		state.busy = validate_busy(saved.busy)
	end
	return state
end

local function save_state(state: State): any
	local out: any = {
		tab = state.tab,
		query = state.query,
		category = state.category,
		sort = state.sort,
	}
	if state.selected then
		out.selected = state.selected
	end
	if state.busy then
		out.busy = state.busy
	end
	return out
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
		table.sort(rows, function(a, b)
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
	local sort = state.sort
	table.sort(rows, function(a, b)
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
			return
		end
		local mime = mime_from(url, result.headers)
		if not mime then
			state.images[key] = { failed = true }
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

local refresh_installed: (State) -> ()

local function resolve_busy(state: State)
	local busy = state.busy
	if not busy then
		return
	end
	if busy_succeeded(state, busy) then
		state.cx:toast("success", busy_done_text(busy))
		state.busy = nil
		state.confirm = nil
		state.error = nil
		return
	end
	state.busy_checks += 1
	if state.busy_checks <= 3 then
		tern.timer(600, function()
			if not alive(state) then
				return
			end
			refresh_installed(state)
		end)
		return
	end
	state.busy = nil
	state.error = {
		title = "Couldn't confirm the plugin change",
		detail = "Press R to refresh, or check Settings › Plugins.",
	}
end

refresh_installed = function(state: State)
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
				state.error = {
					title = "Couldn't read installed plugins",
					detail = why,
				}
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
		rebuild_index(state)
		if state.tab == "installed" or state.catalog_loaded then
			sync_selection(state)
		end
		if state.busy then
			resolve_busy(state)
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

-- ------------------------------------------------------------------ operations

local function start_operation(state: State, argv: { string }, busy: Busy)
	if state.busy then
		return
	end
	state.confirm = nil
	state.error = nil
	state.busy = busy
	state.busy_checks = 0
	local cx = state.cx
	-- Save the pending operation before the CLI can ask the daemon to reload us.
	cx:save()
	tern.timer(20, function()
		if not alive(state) or state.busy ~= busy then
			return
		end
		run_cmd(argv, function(result: ProcessResult)
			if not alive(state) or state.busy ~= busy then
				return
			end
			state.busy = nil
			if result.status == 0 then
				local title = busy_done_text(busy)
				local note = if busy.op == "remove" or busy.op == "unlink" then nil else "Latest version from GitHub"
				cx:toast("success", title, note)
				refresh_installed(state)
				return
			end
			state.error = {
				title = busy_failed_text(busy),
				detail = process_problem(result),
			}
			cx:toast("error", state.error.title)
			cx:render()
		end)
	end)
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
	if not confirm or state.busy then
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

local function start_install(state: State, cx: BlockCx, update: boolean)
	if state.busy then
		return
	end
	local row = selected_row(state)
	local entry = if row then row.entry else nil
	if not row or not entry then
		return
	end
	local inst = current_installed(state, row)
	if update then
		if not inst or inst.linked or inst.id == SELF_ID then
			return
		end
	elseif inst then
		return
	end
	if entry.status == "unavailable" then
		return
	end
	leave_search(state, cx)
	local bin = tern_bin()
	local argv: { string } = { bin, "plugin", "install", entry.source }
	if update then
		table.insert(argv, "--force")
	end
	start_operation(state, argv, {
		op = if update then "update" else "install",
		key = row.key,
		name = entry.name,
		plugin_id = if inst then inst.id else nil,
		source_key = entry.key,
		started = os.time(),
	})
end

local function open_folder(state: State, cx: BlockCx)
	local row = selected_row(state)
	local inst = current_installed(state, row)
	if not inst or not inst.dir or inst.dir == "" then
		cx:toast("error", "No plugin folder found")
		return
	end
	cx:open(inst.dir)
end

local function open_repo(state: State, cx: BlockCx)
	local row = selected_row(state)
	if not row then
		return
	end
	local url = if row.entry then row.entry.url else nil
	if not url then
		local inst = current_installed(state, row)
		url = if inst and inst.origin_url then inst.origin_url else nil
	end
	if url then
		cx:open(url)
	else
		cx:toast("error", "No repository link for this plugin")
	end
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
		request_image(state, row)
	end
	state.detail_open = true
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
	state.tab = tab
	state.detail_open = false
	state.confirm = nil
	sync_selection(state)
	if tab == "installed" and not state.loading_installed and not state.busy then
		refresh_installed(state)
	end
	leave_search(state, cx)
end

local function switch_category(state: State, category: string, cx: BlockCx)
	leave_search(state, cx)
	state.category = category
	state.detail_open = false
	state.confirm = nil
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
	sync_selection(state)
end

local function refresh_all(state: State, cx: BlockCx)
	if state.busy then
		return
	end
	leave_search(state, cx)
	state.catalog_problem = nil
	state.installed_problem = nil
	refresh_catalog(state)
	refresh_installed(state)
end

-- ------------------------------------------------------------------ keys

local function search_key(state: State, key: Key, cx: BlockCx): boolean
	if key.name == "escape" then
		leave_search(state, cx)
		clear_query(state)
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
	if state.searching then
		return search_key(state, key, cx)
	end
	if key.ctrl or key.alt or key.meta then
		return false
	end
	local k = string.lower(key.text or key.name)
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
	elseif k == "/" then
		state.searching = true
		state.query_cursor = utf16_len(state.query)
		cx:frame({ { "focus", SEARCH_ID } })
		return true
	elseif key.name == "tab" or key.name == "backtab" then
		local target = if state.tab == "discover" then "installed" else "discover"
		state.tab = target
		state.detail_open = false
		state.confirm = nil
		sync_selection(state)
		if target == "installed" and not state.loading_installed and not state.busy then
			refresh_installed(state)
		end
		return true
	elseif key.name == "enter" then
		if state.selected then
			state.detail_open = true
			return true
		end
		return false
	elseif k == "i" and state.tab == "discover" then
		start_install(state, cx, false)
		return true
	elseif k == "r" then
		refresh_all(state, cx)
		return true
	elseif key.name == "escape" then
		if state.confirm then
			clear_confirm(state)
			return true
		elseif state.query ~= "" then
			return clear_query(state)
		elseif state.detail_open then
			state.detail_open = false
			return true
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
	if (ev.ev == "select" or ev.ev == "activate") and type(ev.item) == "string" then
		local item = ev.item
		if string.sub(item, 1, #LIST_PREFIX) == LIST_PREFIX then
			local key = string.sub(item, #LIST_PREFIX + 1)
			state.selected = key
			state.detail_open = true
			state.confirm = nil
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
			start_install(state, cx, false)
		elseif act == "update" then
			start_install(state, cx, true)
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
		elseif act == "back" then
			state.detail_open = false
			state.confirm = nil
		elseif act == "dismiss_error" then
			state.error = nil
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
			sync_selection(state)
		end
	end
end

-- ------------------------------------------------------------------ view helpers

local function status_badge(text: string, tone: string): Node
	return ui.badge(text, tone)
end

local function installed_badges(inst: any): { Node }
	local out: { Node } = {}
	if inst then
		if inst.id == SELF_ID then
			table.insert(out, status_badge("This plugin", "info"))
		elseif inst.linked then
			table.insert(out, status_badge("Linked", "info"))
		else
			table.insert(out, status_badge("Installed", "success"))
		end
		if inst.status == "failed" then
			table.insert(out, status_badge("Failed", "error"))
		elseif inst.status == "disabled" then
			table.insert(out, status_badge("Disabled", "muted"))
		end
	end
	return out
end

local function catalog_badges(entry: any, inst: any): { Node }
	local out = installed_badges(inst)
	local status = entry.status
	if status == "archived" then
		table.insert(out, status_badge("Archived", "muted"))
	elseif status == "inactive" then
		table.insert(out, status_badge("Inactive", "warning"))
	elseif status == "unavailable" then
		table.insert(out, status_badge("Unavailable", "error"))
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
			disabled = if state.busy ~= nil then "A plugin operation is in progress" else nil,
			actions = { click = "open_folder" },
		})
	end
	return ui.button(nil, {
		key = "open-folder",
		icon = "folder-open",
		variant = "quiet",
		title = "Open plugin folder",
		aria = "Open plugin folder",
		disabled = if state.busy ~= nil then "A plugin operation is in progress" else nil,
		actions = { click = "open_folder" },
	})
end

local function blocked_reason(state: State, is_busy: boolean): string?
	if state.busy and not is_busy then
		return "A plugin operation is in progress"
	end
	return nil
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
					busy = busy,
					disabled = blocked_reason(state, busy),
					actions = { click = "unlink" },
				}))
			end
		else
			local busy = action_busy("update")
			table.insert(buttons, ui.button("Update", {
				key = "update",
				icon = "refresh",
				variant = "default",
				busy = busy,
				disabled = blocked_reason(state, busy),
				actions = { click = "update" },
			}))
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
			disabled = blocked_reason(state, false),
			actions = { click = "open_repo" },
		}))
	elseif inst then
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
		ui.button("Cancel", {
			key = "cancel",
			variant = "quiet",
			size = "sm",
			actions = { click = "cancel_confirm" },
		}),
		ui.button(if remove then "Remove" else "Unlink", {
			key = "confirm",
			variant = "danger",
			size = "sm",
			actions = { click = "confirm_action" },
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

local function build_shot(state: State, entry: any): Node?
	if not entry or not entry.screenshot then
		return nil
	end
	local image = state.images[entry.key]
	if image and image.blob then
		return ui.node("image", {
			key = "shot",
			role = "store.shot",
			blob = image.blob,
			alt = entry.name .. " screenshot",
			w = 640,
			h = 320,
		})
	end
	return nil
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
	for _, badge in catalog_badges(entry, inst) do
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
	local shot = build_shot(state, entry)
	if shot then
		table.insert(out, shot)
	end

	local meta_items: { { any } } = {
		{ "Stars", tostring(entry.stars) },
		{ "Updated", if entry.pushed ~= "" then catalog.age_date(entry.pushed) else "—" },
		{ "Category", entry.section_path },
	}
	if inst then
		local kind = if inst.linked then "linked checkout" else "GitHub copy"
		table.insert(meta_items, { "Installed", "v" .. inst.version .. "  ·  " .. kind })
		local commit = short_commit(inst.origin_commit)
		if commit then
			table.insert(meta_items, { "Commit", commit })
		end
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
	for _, badge in installed_badges(inst) do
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
			local commit = short_commit(inst.origin_commit)
			if commit then
				table.insert(meta_items, { "Commit", commit })
			end
		end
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
	action: { label: string, act: string, busy: boolean?, disabled: boolean? }?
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
	if action then
		table.insert(children, ui.button(action.label, {
			key = "action",
			variant = "quiet",
			size = "sm",
			busy = action.busy,
			disabled = action.disabled,
			actions = { click = action.act },
		}))
	end
	return ui.node("row", {
		key = key,
		role = "store.notice",
		tone = if tone == "error" then "error" else "warning",
		gap = "sm",
		align = "center",
	}, children)
end

local function build_list(state: State, rows: { any }): Node
	local items: { Node } = {}
	for _, row in rows do
		local entry = row.entry
		local inst = row.installed
		local name: string
		local description: string
		local value: any = nil
		if entry then
			name = entry.name
			description = if entry.description ~= "" then entry.description else "No description provided."
			if inst then
				value = ui.span(if inst.linked then "Linked" else "Installed", if inst.linked then "muted" else "success")
			end
		else
			name = inst.name
			description = if inst.description ~= "" then inst.description else "No description provided."
			if inst.linked then
				value = ui.span("Linked", "muted")
			elseif inst.status == "failed" then
				value = ui.span("Failed", "error")
			elseif inst.status == "disabled" then
				value = ui.span("Disabled", "muted")
			end
		end
		table.insert(items, ui.node("item", {
			key = row.key,
			label = name,
			detail = description,
			value = value,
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
		elseif #state.installed == 0 and state.query == "" then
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
	return ui.node("menu", {
		key = if id == CATEGORY_ID then "category" else "sort",
		text = text,
		icon = if id == CATEGORY_ID then "layers" else nil,
		variant = "dense",
		trigger = "quiet",
		caret = true,
		align = "end",
		items = items,
	})
end

-- ------------------------------------------------------------------ view

local function view(state: State): BlockView
	local rows = rows_for(state)
	local row = find_row(rows, state.selected)

	local fresh = if state.loading_catalog
		then "Updating…"
		elseif state.catalog_fetched_at
			then "Updated " .. catalog.relative_time(state.catalog_fetched_at)
			else ""
	local subtitle_count = if state.catalog_loaded
		then plural(#state.entries, "plugin", "plugins") .. " for Tern"
		else "Community plugins for Tern"
	local head_right: { Node } = {}
	if fresh ~= "" then
		table.insert(head_right, ui.node("text", {
			key = "fresh",
			role = "store.fresh",
			spans = { ui.span(fresh, "muted") },
		}))
	end
	table.insert(head_right, ui.button(nil, {
		key = "refresh",
		icon = "refresh",
		variant = "quiet",
		title = "Refresh catalog (R)",
		aria = "Refresh catalog",
		busy = state.loading_catalog and state.busy == nil,
		disabled = if state.busy ~= nil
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

	local installed_count = 0
	for _ in state.installed do
		installed_count += 1
	end
	local toolbar_children: { Node } = {
		ui.node("tabs", {
			key = "tabs",
			variant = "segmented",
			active = state.tab,
			items = {
				{ id = "discover", label = "Discover" },
				{
					id = "installed",
					label = {
						ui.span("Installed "),
						ui.span(tostring(installed_count), "muted"),
					},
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
	end
	local toolbar = ui.node("row", {
		key = "toolbar",
		role = "store.toolbar",
		gap = "sm",
		align = "center",
		wrap = true,
	}, toolbar_children)

	local notices: { Node } = {}
	if state.catalog_problem then
		table.insert(notices, notice_node(
			"catalog-notice",
			state.catalog_problem.tone,
			state.catalog_problem.text,
			state.catalog_problem.detail,
			{
				label = "Retry",
				act = "refresh",
				busy = state.loading_catalog,
				disabled = state.loading_catalog,
			}
		))
	end
	if state.error then
		local spans: { any } = { ui.span(state.error.title, "error") }
		if state.error.detail and state.error.detail ~= "" then
			table.insert(spans, ui.span("  " .. state.error.detail, "muted"))
		end
		table.insert(notices, ui.node("row", {
			key = "error-notice",
			role = "store.notice",
			tone = "error",
			gap = "sm",
			align = "center",
		}, {
			ui.node("text", {
				key = "text",
				role = "store.notice-text",
				grow = 1,
				spans = spans,
			}),
			ui.button("Dismiss", {
				key = "dismiss",
				variant = "quiet",
				size = "sm",
				actions = { click = "dismiss_error" },
			}),
		}))
	end
	if state.tab == "installed" and state.installed_problem and state.installed_loaded then
		table.insert(notices, notice_node(
			"installed-notice",
			"error",
			"Couldn't read installed plugins.",
			state.installed_problem,
			{
				label = "Retry",
				act = "refresh",
				busy = state.loading_installed,
				disabled = state.loading_installed,
			}
		))
	end
	if state.tab == "installed" and #state.plugin_problems > 0 then
		table.insert(notices, notice_node(
			"problems-notice",
			"warning",
			plural(#state.plugin_problems, "plugin package needs attention", "plugin packages need attention")
				.. ".",
			state.plugin_problems[1],
			{ label = "Refresh", act = "refresh", busy = state.loading_installed, disabled = state.loading_installed }
		))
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
	for _, notice in notices do
		table.insert(main_children, notice)
	end
	table.insert(main_children, body)

	return {
		main = ui.node("col", { key = "root" }, main_children),
	}
end

-- ------------------------------------------------------------------ block

tern.block.define("store", {
	init = function(cx: BlockCx, _args: { string }, saved: any): State
		local state = new_state(cx, saved)
		running[cx.pane] = state
		load_cache(state)
		refresh_installed(state)
		refresh_catalog(state)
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
