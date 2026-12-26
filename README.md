> **This repository is a mirror.**
> The original repository is [llaa33219/gitlab-github-mirror on GitLab](https://gitlab.com/llaa33219/gitlab-github-mirror).
> Issues, pull requests, and releases are handled there. This copy is synchronised from GitLab automatically, and anything pushed here is overwritten.

# GitLab → GitHub mirror

## What this is

GitLab is the canonical repository, and the GitHub repository with the same path is a one-way mirror, synchronised by GitLab's native push mirror. Nothing is pushed from GitHub to GitLab.

This repository contains:

- `README.md` — this document
- `scripts/setup-mirror.sh` — script to create the push mirror
- `.github/workflows/mirror-notice.yml` — GitHub Actions workflow that maintains the GitHub-only README notice

This repository is itself mirrored from <https://gitlab.com/llaa33219/gitlab-github-mirror> the same way.

## How it works

The native push mirror pushes every branch and tag to GitHub after each push to GitLab. The mirror needs a credential for GitHub: GitLab generates an SSH key pair for the mirror, its public half is registered on GitHub as a deploy key with write access, and the private half never leaves GitLab.

The mirror overwrites the default branch with the GitLab tip, so anything committed on GitHub alone is removed at the next sync. Tags and non-default branches are byte-identical to GitLab; only the default branch carries one extra commit, the README notice described next.

## The GitHub-only README notice

The workflow writes these four lines at the top of `README.md` on GitHub (from the `printf` lines in `.github/workflows/mirror-notice.yml`):

```bash
printf '%s\n' "$first"   # first='> **This repository is a mirror.**'
printf '> The original repository is [%s on GitLab](%s).\n' "$GITHUB_REPOSITORY" "$GITLAB_URL"
printf '> Issues, pull requests, and releases are handled there. This copy is synchronised from GitLab automatically, and anything pushed here is overwritten.\n'
printf '\n'
```

For a repository `<owner>/<repo>` they render as these exact four lines (the fourth line is a blank line separating the notice from the original README):

```text
> **This repository is a mirror.**
> The original repository is [<owner>/<repo> on GitLab](https://gitlab.com/<owner>/<repo>).
> Issues, pull requests, and releases are handled there. This copy is synchronised from GitLab automatically, and anything pushed here is overwritten.

```

`.github/workflows/mirror-notice.yml` lives in the GitLab project, so the mirror carries it to GitHub. After each mirror sync overwrites the GitHub default branch, the workflow re-adds the notice as one commit on the current GitLab tip. GitLab's `README.md` is never changed. A run started by the workflow's own push does not start another run, because events triggered by the repository's `GITHUB_TOKEN` do not create a new workflow run (apart from documented exceptions such as `workflow_dispatch`).

## Prerequisites

- `glab` and `gh` logged in with access to both repositories.
- The GitHub repository already exists. If it is empty, give it one commit first (for example GitHub's "add a README" option), because a push mirror cannot push into a repository with no default branch.

## Set up a mirror

Run:

```bash
scripts/setup-mirror.sh <gitlab-namespace/project>
```

The script uses `github.com/<gitlab-namespace/project>` as the GitHub target. What it does, in order (the six numbered steps in its header):

1. Refuses to run twice (an existing mirror, or a GitHub deploy key titled `gitlab-push-mirror`, is left alone unless `--force` is given).
2. Reads GitHub's host keys from `https://api.github.com/meta` and verifies the keys it fetches with `ssh-keyscan` against the published fingerprints.
3. Creates the GitLab push mirror (`ssh://` URL, `auth_method` `ssh_public_key`, the verified host keys).
4. Reads the mirror's generated public key and registers it on GitHub as a deploy key with write access.
5. Triggers a sync and waits for it to finish.
6. Compares branches and tags on both sides and prints the result.

`--force` removes an existing mirror and the `gitlab-push-mirror` deploy key first and creates them again. If setup fails — for example the deploy key cannot be registered or the mirror never completes a successful update — rollback removes the GitHub deploy key and the GitLab mirror that the script created.

Then commit `.github/workflows/mirror-notice.yml` on GitLab and push it to GitLab, so the mirror carries the workflow file to GitHub.

## Do it by hand

The same steps as API calls (GitLab REST API under `/api/v4`, GitHub REST API):

- **Create:** `POST /projects/:id/remote_mirrors` with `url` = `ssh://git@github.com/<owner>/<repo>.git`, `auth_method` = `ssh_public_key`, `enabled` = `true`, and `host_keys` = the verified host keys (bare `ssh-ed25519 AAAA…` keys or `hostname ssh-ed25519 AAAA…` format). The SCP form `git@github.com:<owner>/<repo>.git` is rejected by GitLab with `url: is blocked: URI is invalid`.
- **Read the key:** `GET /projects/:id/remote_mirrors/:mirror_id/public_key` (response field `public_key`).
- **Register:** `POST /repos/<owner>/<repo>/keys` with `title`, `key`, and `read_only: false` (use `title` = `gitlab-push-mirror` so `scripts/setup-mirror.sh` recognises it).
- **Sync:** `POST /projects/:id/remote_mirrors/:mirror_id/sync`.
- **Inspect:** `GET /projects/:id/remote_mirrors` (or `GET /projects/:id/remote_mirrors/:mirror_id`) — check `last_error`, `last_successful_update_at`, and `update_status` (`none`, `scheduled`, `started`, `finished`, or `failed`).

## Verify

- [ ] The mirror record from `GET /projects/:id/remote_mirrors` shows no error (`last_error` is null) and a non-empty `last_successful_update_at`, with `update_status` `finished`.
- [ ] `git ls-remote <gitlab> 'refs/heads/*' 'refs/tags/*'` equals the same command for GitHub, except for the default branch, which on GitHub is the GitLab tip plus one commit.
- [ ] That extra commit's only changed file is `README.md` (`git show --stat <commit>`).
- [ ] The GitHub README after the first four lines is byte-identical to GitLab's `README.md`.
- [ ] The GitLab README is unchanged.

## Behaviour to know

- **Latency:** A push mirror carries a commit within about five minutes. `POST …/sync` forces an update but does not shorten the wait.
- **Divergence:** A branch that diverged on GitHub is overwritten by GitLab. If the GitHub default branch is protected against force push, the mirror push fails, the mirror shows an error, and it retries.
- **Deletions:** A branch or tag deleted on GitLab is deleted on GitHub at the next sync. A GitHub-only branch or tag is removed.
- **Deploy-key pushes start GitHub Actions.** A workflow left on GitHub that publishes on tags would publish again on every mirrored tag — move publishing to GitLab CI/CD before mirroring.
- **Notice gap:** The notice is absent from the moment a mirror sync overwrites the default branch until the `mirror-notice` run finishes.
- **Three rejected pushes:** If the mirror keeps moving, the notice job fails after three rejected pushes; the next sync, or a manual run of the workflow (`workflow_dispatch`), restores it.
- **Default branch only:** Only the default branch has the notice. A tag still points at the released source.
- **Tiers:** GitLab.com Free includes push mirroring. Pull mirroring (GitLab pulling from elsewhere) is a Premium feature.

## Sources

- Push mirroring — <https://docs.gitlab.com/user/project/repository/mirror/push/> (HTTP 200). Quoted: "When you push a change to the upstream repository, the push mirror receives it in five minutes, or one minute if the setting Only mirror protected branches is on." and "By default, if any ref (branch or tag) on the remote (downstream) mirror diverges from the local repository, the upstream repository overwrites any changes on the remote".
- Remote mirrors API — <https://docs.gitlab.com/api/remote_mirrors/> (HTTP 200). Documents `POST /projects/:id/remote_mirrors` (`url`, `auth_method` accepted values `ssh_public_key`, `password`, `enabled`, `host_keys` in bare `ssh-ed25519 AAAA...` or full `hostname ssh-ed25519 AAAA...` format), `GET /projects/:id/remote_mirrors/:mirror_id/public_key` ("Retrieves the public key of a specified remote mirror that uses SSH authentication."), `POST /projects/:id/remote_mirrors/:mirror_id/sync` ("Force an update to a push mirror."), and the fields `last_error` ("Error message from the last mirror attempt. null if successful."), `last_successful_update_at` ("Timestamp of the last successful mirror update. ISO 8601 format."), and `update_status` ("Status of the mirror update. Possible values: none, scheduled, started, finished, failed").
- Pull mirroring — <https://docs.gitlab.com/user/project/repository/mirror/pull/> (HTTP 200). Quoted availability: `Tier: Premium, Ultimate`.
- GitHub workflow syntax — <https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-syntax> (HTTP 200). Quoted (`workflow_dispatch`): "This trigger only receives events when the workflow file is on the default branch."
- GitHub `GITHUB_TOKEN` and secure use — <https://docs.github.com/en/actions/reference/security/secure-use> (HTTP 200; `GITHUB_TOKEN` guidance quoted: "It's good security practice to set the default permission for the GITHUB_TOKEN to read access only for repository contents."). Note: the rule that events triggered by `GITHUB_TOKEN` do not create a new workflow run currently appears on GitHub's "Triggering a workflow" reference page, <https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow> (HTTP 200), quoted: "When you use the repository's GITHUB_TOKEN to perform tasks, events triggered by the GITHUB_TOKEN will not create a new workflow run, with the following exceptions:" (the first listed exception is that `workflow_dispatch` and `repository_dispatch` events always create workflow runs).
