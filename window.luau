--!strict
-- Open the store in a tab of its own, or focus the one already open.

local KIND = "plugin-store.store"

local function open_store(cx: WindowCx)
	for _, pane in cx.session:panes() do
		if pane.block == KIND then
			cx.layout:focus(pane.pane)
			return
		end
	end
	if cx:new_block(KIND, nil, "tab") == nil then
		cx:toast("error", "Plugin Store is not loaded on this host")
	end
end

tern.command({
	id = "open",
	title = "Open Plugin Store",
	icon = "package",
	run = open_store,
})

tern.bind("alt+shift+cmd+p", "plugin.plugin-store.open")
