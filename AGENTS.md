# Version reporting

## Delivery

- After each completed, verified change, commit the task's changes and push to `origin/main` without waiting for a separate push request. Do not create a PR unless requested.
- Preserve unrelated user changes, never force-push, and report any verification or push blocker instead of claiming delivery. Report the pushed version/build and commit when applicable.

## Builds and releases

The copy in `/Applications/Rota.app` is always a published release, installed and updated the way customers get it. Working-tree builds run only from `Rota/build` (`scripts/dev.sh`). See docs/release.md.

- After every verified app change is committed and pushed, ship it with `scripts/tag-release.sh --notes "<user-visible change>"` (one `--notes` per line). It runs the test suite, bumps CFBundleShortVersionString (patch) and CFBundleVersion in Rota/Info.plist, commits and tags, builds/signs/publishes to rotahud.com (in CI once Developer ID secrets exist, otherwise on this Mac), creates the GitHub release, and updates this Mac through the app's own updater (`scripts/install-release.sh`). Use a Sol subagent for the release workflow when available. Do not stop at a built artifact or wait for a separate install request.
- Do not bump the version by hand; `tag-release.sh` does. Multiple implementation edits for the same user-requested update share one release.
- Never install a working-tree build into /Applications for routine updates (no `launch.sh`). To try a change before releasing it, use `scripts/dev.sh`.
- Verify delivery with `scripts/install-release.sh --check` (installed equals published) and the running executable under `/Applications/Rota.app`; report any build/publish/install blocker explicitly.
- Keep version labels sourced from bundle metadata, not hardcoded UI strings.
- Report the version and build in the final response, and explicitly distinguish published from installed. Never imply the user is testing a fix that has not been installed.
- Signing is never ad hoc. `Rota/build.sh` signs with Developer ID once set up (`Rota/.signing/developer-id`, or `ROTA_SIGN_IDENTITY` in CI), else with the Apple Development identity from Xcode (`Rota/.signing/apple-development`, `scripts/apple-development-setup.sh`), otherwise with the persistent Rotagivan Development identity pinned by Rota/.signing/certificate.pem. Never regenerate these identities, try to export the non-extractable development key, or weaken the designated requirements (certificate-pinned for the self-signed identity, team-pinned for Apple-issued ones). Do not reset permissions or modify signing trust without authorization.

## Worktree cleanup

- Work in the current checkout by default. Create a worktree only when several agents will edit this repo at the same time.
- After a change is finished, remove every worktree you or your subagents created for it. The agent that started the work does this once its subagents are done; never remove the worktree you are running in.
- Before removing one, confirm that no process or agent is using it, `git status --porcelain` is empty, and its commits are pushed (or merged into the main branch if the repo has no remote). Check ignored files for anything worth keeping, such as `.env` files or local data.
- Remove it with `git worktree remove <path>`, then run `git worktree prune`. Never use `--force` or `rm -rf`, and keep the branch.
- Leave worktrees you did not create alone. In your final message, list any worktree you kept and why.
