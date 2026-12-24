# YouTrek

YouTrek is a native macOS todo editor with YouTrack links and a companion CLI. The experimental iOS app remains a separate target.

## Run

```sh
./youtrek.sh
```

YouTrek opens your most recently edited list or starts one with an empty task. The toolbar shows the current list name. Click it to open another list in a native macOS tab or return to an already open list. Editing the first `#` heading updates both the toolbar and tab title.

Use **File → Open…** or Finder’s **Open With** to edit a UTF-8 Markdown file in place. Edits autosave to the original file. Changing the heading leaves the filename alone. **Save a Copy…** exports a separate Markdown file.

| Action | Shortcut |
| --- | --- |
| Continue a task or leave an empty task | Return |
| Toggle the current task or turn a note into a task | ⌘Return |
| Append a task | ⇧⌘Return |
| Create a list | ⌘N |
| Create a list in a new tab | ⌘T |
| Open a Markdown file | ⌘O |
| Close the current tab or window | ⌘W |
| Find text | ⌘F |
| Save immediately | ⌘S |
| Save a copy | ⇧⌘S |

The editor works without signing in. The list menu groups existing lists by account and includes local lists. Checking a box only changes your local list.

With an active account, type or paste an ID like `YT-42` to see its title and status beside the task. Command-click the ID to open it in YouTrack. Hover over a shortened preview for the full title. Previews never enter the saved Markdown or copied text. If YouTrack is unavailable, the editor shows cached details when available and leaves other IDs as links.

### Multiple accounts in one list

Choose **YouTrack → Add Account…** for each account. Enter the server URL, a permanent token, and an optional short name such as `work` or `home`. YouTrek verifies the user and stores the token in Keychain. You can connect two users on the same server.

Choose the default account for the current list in the **YouTrack** menu. You can mix references in the same task.

- `YT-42` uses this list’s default. Changing the default updates the preview and link.
- `work:YT-42` and `home:YT-42` always use their named accounts.
- A pasted issue URL uses the matching server. If several accounts share that server, YouTrek uses the list default when it matches. Otherwise, use a short name to specify the account.

Unknown names and unrecognized URLs stay plain text. Short names and list defaults are local settings. When sharing Markdown, use issue URLs or agree on the same short names.

### Smart Area

Open **Smart Area** at the bottom of a list. Enter a YouTrack query such as `project: ABC #Unresolved` and press Return. Replace `ABC` with your project key. The results refresh every minute while expanded. Use the refresh button to run the query immediately.

Select one or more issues with Shift-click or Command-click, then press ⌘C or click **Copy IDs**. Paste into an empty task or blank line with ⌘V to create one task per issue. Other apps receive plain IDs, one per line.

With multiple accounts, choose a source beside the query field. Smart Area shows one account at a time and pastes qualified IDs such as `work:YT-42` into the editor. Each list remembers its source, a separate query per account, and whether Smart Area is open. Clear the query to remove the source. Refreshing never changes your working list, even when an issue stops matching. The query and results stay out of the Markdown.

## CLI

```sh
./youtrek.sh --help
./youtrek.sh auth status
./youtrek.sh issues list --query 'project: ABC sort by: updated desc' --top 20
```

The script sends build output to stderr. Commands run directly in the app executable. Existing aliases can continue to point to `YouTrek.app/Contents/MacOS/YouTrek`. Choose **YouTrack → Reload Accounts** after adding or switching accounts in the CLI. Existing lists keep their selected defaults.

See [CLI commands and authentication](docs/CLI.md) for setup, saved searches, boards, comments, and offline queries.

## Engine

- `Sources/YouTrek/Domain` contains models, repository interfaces, Markdown parsing, and nonvisual state for issue drafts and sync.
- `Domain/Todo` contains checklist parsing, issue ID detection, and the document editing model. `Infra/Support/TodoListMarkdownStore.swift` persists local Markdown files and attachments by account.
- `Data` contains the YouTrack REST clients, authentication, SQLite caches, and the sync coordinator and queue.
- `Infra/Support/AppContainer.swift` connects those services, including issue resolution and pending YouTrack changes from todos.
- `App/AppMain.swift` launches the editor or dispatches to `CLI/CLIEntrypoint.swift`. `App/TodoTextView.swift` renders the editable document.
- `Sources/YouTrekMobile` contains the experimental iOS app.

## Build and test

```sh
xcodebuild -project YouTrek.xcodeproj -scheme YouTrek -destination 'platform=macOS' test
swift test
```

Keep `YouTrek.xcodeproj/project.pbxproj` up to date when adding source files. The `YouTrekMobile` scheme shares a subset of the engine.

[Architecture](docs/ARCHITECTURE.md) describes the current entry points and preserves the earlier desktop design for reference. See [YouTrack](docs/YOUTRACK.md) and [database notes](docs/DB.md) for API and storage details.
