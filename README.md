# Plugin Store for Tern

English | [简体中文](README.zh-CN.md)
Browse [Awesome Tern](https://github.com/theblazehen/awesome-tern), inspect a plugin’s screenshots and details, and install, update or remove it without leaving [Tern](https://github.com/stencil-hq/tern).

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="images/store-dark.webp">
  <img src="images/store-light.webp" alt="Plugin Store in Tern with a plugin list on the left and details, actions and a screenshot on the right" width="1280">
</picture>

## Install

From a checkout of this repository:

```sh
tern plugin link .
```

To install a published copy instead:

```sh
tern plugin install github.com/J4ck1e2000/tern-plugin-store
```

Open **Open Plugin Store** from Tern’s command palette, or press **⌥⇧⌘P** on macOS or **Ctrl+Alt+Shift+P** on Windows and Linux. Opening it again focuses the existing store tab.

Tern finds its own CLI through `TERN_EXE`. For installs and updates, the host also needs `git` and network access to GitHub.

## Browse and install

- **Discover** lists installable plugins from Awesome Tern with their description, category, stars and last push. Rows show the star count or last-push age matching the current sort.
- **Search** matches names, descriptions, repositories and categories as you type, highlights matches, and ranks name matches ahead of description or repository hits. `/` jumps to the field. Discover and Installed keep separate queries, and the subtitle shows the result count while a search or category filter is active. `Esc` leaves search and keeps the query; press `Esc` again to clear it.
- **Categories** narrow the catalog to Agents, Workspace, Development, Media and fun, or Building for Tern. **Sort** switches between stars, recent pushes and name.
- **Details** show a plugin’s full description, GitHub repository, category, stars, last push, install source and a screenshot when one is listed. Screenshots show a placeholder while loading, offer a retry if loading fails, and open full size in your browser. Installed plugins also show their linked or copied version and commit. Buttons copy the install source, commit, checkout or plugin folder.
- **Installed** lists every plugin in Tern’s plugin folder, including plugins that are not in the community catalog and local checkouts linked with `tern plugin link`. It sorts outdated plugins first by default; switch to **Name** from the sort menu.
- **Update checks** compare each installed copy’s recorded commit with the repository’s latest commit on GitHub. The **Installed** tab shows how many updates are available, the toolbar shows while checks run, and a failed check offers **Retry** instead of reporting plugins up to date. Outdated plugins show **Update available**, and **Update all** or `Shift+U` updates every outdated copy in turn. An up-to-date copy offers **Reinstall**.
- **Installed copies** that are not in the catalog can still be updated from the origin recorded at install time. **Remove** asks for an inline confirmation (`y` / `n` work too).
- **Store updates** check this repository’s manifest at most once a day. When a newer version is available, a bar above the list offers **Update now** to install it and reload the plugin, or **Copy git pull** for a linked checkout; **Dismiss** hides the notice for that version.
- **Linked checkouts** show **Linked** (in Discover too, when their git origin matches a catalog entry), their path and an **Unlink** action that leaves the checkout on disk.
- The store hides its own **Remove** and per-plugin **Update** actions; its own updates come from the update bar above the list.
- Operation progress stays visible above the panes with elapsed time and a **Cancel** button. A failed install, update or removal offers **Retry**, copies its details, and expands the full command output.
- Press `?` or **Shortcuts** for a keyboard shortcut dialog; keys no longer act on the store behind it.

Plugin changes run through the official `tern plugin` commands. Installed copies record their source in `.tern-origin.json`, so the store keeps track of what it installed even after a Tern restart. The catalog is cached in the plugin’s key-value store: reopening the store shows the cached list immediately and refreshes it in the background. When offline, the last catalog stays browsable.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| `↑` / `↓` or `k` / `j` | Move the selection |
| `Page Up` / `Page Down` | Jump eight rows |
| `Home` / `End` or `g` / `G` | Jump to the first or last result |
| `Enter` | Open details on narrow panes, or confirm a pending action |
| `i` | Install the selected catalog plugin when it is not already installed |
| `u` | Update or reinstall the selected installed copy |
| `Shift+U` | Update all outdated installed copies |
| `x` | Remove or unlink the selected installed copy (asks to confirm) |
| `o` | Open the selected plugin’s repository on GitHub |
| `f` | Open the selected plugin’s folder |
| `y` / `n` | Confirm or cancel a pending removal or unlink |
| `/` | Search plugins |
| `Tab` / `Shift+Tab` | Switch between Discover and Installed |
| `r` | Refresh the catalog and installed plugins |
| `?` | Show or hide the keyboard shortcuts |
| `Esc` | Close shortcuts or a confirmation, go back from details, leave search, or clear the query |

Clicking a row selects it; on compact panes a second tap (double-click) or **Enter** opens its detail view, and **Plugins** returns to the list.

## Data and privacy

The catalog is fetched from Awesome Tern’s `list.yml` and `metadata.json` on GitHub. Nothing about your account is sent. Plugin installs clone the public GitHub repositories you choose. To check for updates, the store also asks GitHub for the latest commit of each installed plugin’s recorded origin (`git ls-remote`). The store only reads Tern’s plugin folder to show link and origin information. At most once a day the store also fetches this repository’s `plugin.toml` from `raw.githubusercontent.com` to look for a newer version; set `PLUGIN_STORE_UPDATE_URL=off` to disable that check, or point it at another manifest URL.

Awesome Tern is a separate community project. Catalog entries, descriptions and screenshots belong to their authors.

## Development

The package is four files:

- `host.luau` — state, catalog refresh, plugin operations and the block view.
- `catalog.luau` — parser for Awesome Tern’s catalog and source/date formatting.
- `window.luau` — the **Open Plugin Store** command and shortcut.
- `store.css` — the responsive light/dark surface.

Reload it in Tern with **Reload plugins** or:

```sh
tern plugin reload plugin-store
```

Run the scenario tests with `./tests/run.sh` (it sets `PLUGIN_STORE_UPDATE_URL=off` so update checks stay offline).

## License

[MIT](LICENSE). The original Tern copyright notice is preserved.
