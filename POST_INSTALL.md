# New workspace setup

Replace `<my-workspace>` with your workspace name.

## One-time setup on your laptop

Do these once per laptop, not once per workspace. Each step has a check; skip
the step if its check already passes.

1. Install or upgrade the Workspaces command-line tool:

   ```bash
   dogbrew install workspaces
   ```

   Check: `workspaces list` prints your workspaces and no "new version" notice.

2. In 1Password, enable **Settings → Developer → Integrate with 1Password SDKs**.
   Workspaces uses it to set up commit signing when it creates a workspace.

   Check (prints `True`):

   ```bash
   python3 -c 'import json,os; print(json.load(open(os.path.expanduser("~/Library/Group Containers/2BUA8C4S2C.com.1password/Library/Application Support/1Password/Data/settings/settings.json"))).get("developers.sdkSharedLockState.enabled"))'
   ```

3. Link the `workspaces create` defaults (region `us-east-1`, shell `zsh`) from
   this repository. `install.sh` also does this on macOS.

   ```bash
   mkdir -p ~/.config/datadog/workspaces && ln -sfn ~/dotfiles/workspaces-config.yaml ~/.config/datadog/workspaces/config.yaml
   ```

   Check: `ls -l ~/.config/datadog/workspaces/config.yaml` shows
   `-> /Users/<you>/dotfiles/workspaces-config.yaml`.

4. Run `workspaces secrets list` and make sure all of these secrets are set
   and exportable:

   | Secret | What it is | Used by |
   |---|---|---|
   | `GITLAB_TOKEN` | GitLab personal access token for `gitlab.ddbuild.io` | `scripts/fetch-mosaic-ci-log.mjs` (downloads CI job logs) |
   | `OPENAI_API_KEY` | OpenAI API key | Tools that call OpenAI models directly; nothing in this repository |
   | `GEMINI_API_KEY` | Google Gemini API key | Tools that call Gemini models directly; nothing in this repository |
   | `AI_SLACK_WEBHOOK_URL` | Slack incoming-webhook URL | `pi-extensions/slack-notify.mjs` (posts to Slack when a Pi turn completes) |
   | `DD_API_KEY` | API key for the **staging** Datadog org (`dd.datad0g.com`), from `pass` entry `Datadog/dd.datad0g.com_api-key` | Tools that send data to staging Datadog |
   | `DD_APP_KEY` | Application key for the **staging** Datadog org, from `pass` entry `Datadog/dd.datad0g.com_app-key` | Tools that read from the staging Datadog API, with `DD_API_KEY` |

   Set a missing one with `workspaces secrets set --export <KEY>=-`.

## Create a workspace

On your laptop:

```bash
workspaces create <my-workspace> --repo ddoghq/dd-source
```

```bash
workspaces force-auth <my-workspace>
```

`workspaces create` sets up commit signing. `force-auth` refreshes GitHub
tokens and Vault sessions (credentials for internal services) and sets up
`gh-shim`, which selects the correct GitHub account for each organization.
Follow the login prompts with the employee account `ping-xia_ddog` for
`ddoghq`, and the personal account `pingxia23` for `DataDog`. Rerun it when
authentication expires. The Pi shortcuts in `zshrc` also run it through
`agent_auth` before they start Pi.

`force-auth` finds the GitHub organizations to log in to from the repositories
directly under `~/dd`, such as `~/dd/dd-source` (`ddoghq`) and `~/dd/devtools`
(`DataDog`). Workspaces clones both by default.

## Inside the workspace

`workspaces create` already cloned this repository to `~/dotfiles`. It runs
`users/ping.xia/install.sh` from the `ddoghq/workspaces-dotfiles` repository,
which only does the clone. After your first SSH login, run:

```bash
~/dotfiles/install.sh
```

It is safe to run again. Check that `~/dotfiles` is your clone with
`git -C ~/dotfiles remote get-url origin`, which must show
`pingxia23/dotfiles`. 

## Personal dotfiles push authentication

`ping-xia_ddog` is an Enterprise Managed User and cannot be added as a
collaborator to the personal `pingxia23/dotfiles` repository. `install.sh`
therefore sets the remote to
`https://pingxia23@github.com/pingxia23/dotfiles.git` and sets the credential
helper to `bin/gh-personal`, which selects the `pingxia23` account. These
settings are stored in `~/dotfiles/.git/config`.

Validate the configuration without uploading commits:

```bash
cd ~/dotfiles
~/dotfiles/bin/gh-personal api user --jq .login
```

```bash
GIT_TERMINAL_PROMPT=0 git push --dry-run
```

The first command must print `pingxia23`. The second must show
`To https://github.com/pingxia23/dotfiles.git` and must not contain
`ping-xia_ddog`.

If a push is rejected with `fetch first`, integrate the remote commit before
pushing:

```bash
git fetch origin master
git rebase origin/master
git push
```
