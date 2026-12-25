# YouTrek

YouTrek is a native Markdown todo editor for macOS, iPhone and iPad with YouTrack links and a companion macOS CLI.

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
| Create a YouTrack issue from selected text | ⇧⌘I |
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

### Create an issue from a task

Select a phrase on one line and click **Create Issue…** in the toolbar, right-click the selection, or press ⇧⌘I. Edit the summary if needed, choose the account and project, and click **Create**. YouTrek remembers the last project used on each account.

After YouTrack confirms creation, the issue ID replaces the selected text. For example, selecting `think about something else` in a task can turn it into `work:YT-42` with the title and status shown inline. The checkbox, surrounding text, and spacing stay intact. Cancel or a failed request leaves the list unchanged. Undo restores the original text and leaves the issue in YouTrack.

### Smart Areas

Open **Smart Area** at the bottom of a list. Enter a YouTrack query such as `project: ABC #Unresolved` and press Return. Replace `ABC` with your project key. The results refresh every minute while expanded. Use the refresh button to run the query immediately.

Click **+** in a Smart Area header to add another search below it. Each area remembers its account, queries and expanded state for this list. You can show two accounts at once or run different queries on the same account. Collapse an area to pause refreshes. Use **−** to remove an area when there are several. The searches stay out of the Markdown.

Select one or more issues with Shift-click or Command-click, then press ⌘C or click **Copy IDs**. Paste into an empty task or blank line with ⌘V to create one task per issue. When multiple accounts are connected, pasted IDs include the source alias, such as `work:YT-42`. Other apps receive plain IDs, one per line. Refreshing or removing a search leaves existing tasks untouched.

## iPhone and iPad

Run the **YouTrekMobile** scheme in Xcode. You can start typing without an account. Tap the list name to switch lists, create one, or open a Markdown file from Files. Edit the first heading to rename the list. Changes autosave in place. Use **… → Save a Copy** to export a separate file.

Tap a checkbox to complete a task, or use the keyboard toolbar to turn a note into a task. Tap **+** to append a task. Return continues the current task and exits an empty one. Hardware keyboards support ⌘Return, ⇧⌘Return and ⇧⌘I.

Use **… → Add Account** to connect YouTrack. Choose **Default for This List** for bare IDs, or include an account name like `work:YT-42`. Tap a linked ID or preview to open YouTrack. Select text on one line to create an issue. The **…** menu also contains Issues, Boards and New Issue for the active account.

Expand **Smart Area** below the list to run a query. Select results, then tap **Add Tasks** to append them or **Copy IDs** to paste them elsewhere. Each list remembers its own searches. The list menu switches between documents in one editor. App-managed lists are local to the device. To work on the same Markdown file across devices, open it from a shared Files location.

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
- `Sources/YouTrekMobile` contains the SwiftUI workspace, UIKit editor and Files integration.

## Build and test

```sh
xcodebuild -project YouTrek.xcodeproj -scheme YouTrek -destination 'platform=macOS' test
swift test
xcodebuild -project YouTrek.xcodeproj -scheme YouTrekMobile -destination 'platform=iOS Simulator,name=iPhone 17e' test
```

Keep `YouTrek.xcodeproj/project.pbxproj` up to date when adding source files. The `YouTrekMobile` scheme shares a subset of the engine.

[Architecture](docs/ARCHITECTURE.md) describes the current entry points and preserves the earlier desktop design for reference. See [YouTrack](docs/YOUTRACK.md) and [database notes](docs/DB.md) for API and storage details.
