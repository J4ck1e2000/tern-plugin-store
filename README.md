# Plugin Store for Tern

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

- **Discover** lists installable plugins from Awesome Tern with their description, category, stars and last push.
- **Search** matches names, descriptions, repositories and categories as you type. `/` jumps to the field.
- **Categories** narrow the catalog to Agents, Workspace, Development, Media and fun, or Building for Tern. **Sort** switches between stars, recent pushes and name.
- **Details** show a plugin’s full description, GitHub repository, category, stars, last push and a screenshot when one is listed. Installed plugins also show their linked or copied version and commit.
- **Installed** lists every plugin in Tern’s plugin folder, including plugins that are not in the community catalog and local checkouts linked with `tern plugin link`.
- **Installed copies** offer **Update** (reinstall the latest commit from GitHub) and **Remove** with an inline confirmation.
- **Linked checkouts** show **Linked**, their path and an **Unlink** action that leaves the checkout on disk.
- The store hides its own **Remove** action so it cannot uninstall itself while open.

Plugin changes run through the official `tern plugin` commands. Installed copies record their source in `.tern-origin.json`, so the store keeps track of what it installed even after a Tern restart. The catalog is cached in the plugin’s key-value store: reopening the store shows the cached list immediately and refreshes it in the background. When offline, the last catalog stays browsable.

## Keyboard shortcuts

| Key | Action |
| --- | --- |
| `↑` / `↓` or `k` / `j` | Move the selection |
| `Page Up` / `Page Down` | Jump eight rows |
| `Home` / `End` or `g` / `G` | Jump to the first or last result |
| `Enter` | Show the selected plugin’s details in a narrow pane |
| `i` | Install the selected catalog plugin when it is not already installed |
| `/` | Search plugins |
| `Tab` / `Shift+Tab` | Switch between Discover and Installed |
| `r` | Refresh the catalog and installed plugins |
| `Esc` | Close a confirmation, leave details or search, or clear the query |

Clicking a row selects it; on compact panes a second tap or **Enter** opens its detail view, and **Plugins** returns to the list.

## Data and privacy

The catalog is fetched from Awesome Tern’s `list.yml` and `metadata.json` on GitHub. Nothing about your account is sent. Plugin installs clone the public GitHub repositories you choose. The store only reads Tern’s plugin folder to show link and origin information.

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

## License

[MIT](LICENSE). The original Tern copyright notice is preserved.
