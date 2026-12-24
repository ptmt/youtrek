# YouTrek CLI

Run `./youtrek.sh --help` to build the macOS executable and print its help. Running without arguments opens the todo editor. Pass arguments to the same script to run a command. An installed copy can also be run directly.

```sh
/Applications/YouTrek.app/Contents/MacOS/YouTrek --help
```

## Authentication

`auth login` accepts a YouTrack base URL and personal token. You can supply the values through `YOUTRACK_BASE_URL` and `YOUTRACK_TOKEN`. The command verifies the token through `users/me`, saves it in Keychain, activates the account and runs an initial sync. Logging in again with the same server and user updates that account. A different user on the same server gets a separate account.

Use `auth list` to find an account ID and `auth switch --id <uuid>` to change the active CLI account. Choose **YouTrack → Reload Accounts** in an open editor to pick up changes. Each list has its own default for bare issue IDs.

```sh
./youtrek.sh auth login
./youtrek.sh auth status
./youtrek.sh issues list --offline --json
```

## Alias

Run `./youtrek.sh install-cli` to symlink the built executable as `youtrek`. The installer tries `/usr/local/bin` first and falls back to Homebrew or user directories on permission errors. Use `--path` for a custom destination. If you move the executable, update the alias.

## Current Command Surface

- `youtrek auth status`
- `youtrek auth list`
- `youtrek auth switch --id <uuid>`
- `youtrek auth login --base-url <url> --token <PAT>`
- `youtrek issues list [--query <ytql>] [--saved <name>] [--top <n>] [--offline] [--json]`
- `youtrek issues comment --id <id> --text <text> [--json]`
- `youtrek issues statuses --project <id|shortName|name> [--fields <fields>]`
- `youtrek agile-boards list [--favorites] [--offline] [--json]`
- `youtrek agile-boards show --id <id> [--sprint <name> | --backlog] [--top <n>]`
- `youtrek agile-boards show --name <name> [--sprint <name> | --backlog] [--top <n>]`
- `youtrek saved-queries list [--json]`
- `youtrek install-cli [--path <path>] [--force]`
