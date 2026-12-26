# Settings sync

Settings → Sync & backup. All settings (every profile, HUD, action, macro and
shortcut) are kept the same on your Macs through one shared copy. You choose
where it lives:

| | Cloud sync | Settings file |
| --- | --- | --- |
| Where | Rota's sync service, encrypted | `settings.yaml` in a folder you pick |
| Setup on each Mac | sign in with the same email and password | pick the same iCloud Drive, Dropbox or git folder |
| Readable and editable | no | yes, plain YAML |
| API keys | included, encrypted | never; read from `~/.env` |

**Load & save** works with either, or with neither: load a YAML file, save one,
copy or paste it, or go back to earlier settings under **Restore**.

## How it behaves

- An edit is sent within about a second. Other Macs pick it up within five
  minutes, or a couple of seconds after you use the HUD, open Settings, wake
  the Mac or regain the network.
- **Edits on different Macs combine.** Change the cursor speed on one and add a
  bookmark on the other, and both Macs get both. If both changed the same
  setting, the newer edit wins and Rota says which setting it was. An edit beats
  a deletion.
- Which profile is active, whether Rota is on, and Open at login belong to each
  Mac and are never synced.
- Rota never overwrites a shared copy it cannot read (a typo in the file, a
  newer Rota, another password). It pauses, says why, and offers *Try again* or
  *Replace it with this Mac's settings*.
- Before sync changes this Mac, the current settings go to **Restore** (the last
  ten are kept). Restoring is an edit, so it reaches your other Macs.
- The first sync on a Mac loads the shared copy, if there is one.

## Settings file

Update Rota on every Mac before sharing a file: versions before 1.1.256 cannot
read this format.

The file lists each profile once. Edit it in any editor and Rota loads it as
you save. Rota rewrites the file when you change something in the app, so YAML
comments are not kept. A misspelled setting is reported by name and the file is
left alone. Symbolic links are followed, so it works in a dotfiles repository.

If the folder is a git repository, Rota can commit and push each change and pull
automatically. When two Macs both committed, Rota combines the settings
themselves and commits the result; it never leaves conflict markers. iCloud
conflict copies are combined the same way. A folder joined with `git remote add`
loads the settings already in the remote. Rota leaves git alone while a merge or
rebase is unfinished or no branch is checked out, and says so.

## Cloud sync

Rota signs in with a key derived from the password, not the password itself. PBKDF2-HMAC-SHA256 (600 000 rounds, salted
with the email) makes a master key, and HKDF derives two keys from it: the
*login secret*, which the server sees and hashes again, and the *settings key*,
which seals the document with AES-GCM. The revision number is authenticated, so
an old copy cannot be passed off as a new one. There is no password reset.

One exception: accounts made before 1.1.248 still use the password as typed. After
a refused sign-in, Rota offers "I made this account before Rota 1.1.248". Only
with that checked does it send the password, once and over HTTPS, and then move
the account to the derived key. A mistyped password is never sent.

Logins last 30 days and renew themselves with the saved key. Rota asks for the
password again only when it was changed on another Mac.

The API is `GET`/`PUT /v1/settings` with a revision that must match on write; an
unchanged poll is a 304 with no body. See `SyncBackend/README.md`.

## How it works

`SettingsSync` runs one cycle for both homes, one at a time:

1. Read the shared copy, or learn that it has not changed.
2. `SyncPlan.make` compares three versions: this Mac's settings, the shared copy,
   and the version both last agreed on (`SyncState`).
3. Apply the result here if it differs, write it there if it differs, and
   remember it. If another Mac wrote first, start again.

If settings change here during a cycle, the plan is made again before anything
is applied. `SettingsMerge` works on plain data rather than Swift types, so a
setting written by a newer Rota survives an older one. It matches list entries by
identity (binding, macro and layer IDs, tile directions, bookmark URLs) and
treats a shortcut or action as one value. A combination that would be invalid,
such as two actions on one key, falls back to choosing setting by setting, then
to the newer side whole.

Tests: `SettingsMergeTests` (rules), `LocalSyncTests` (file, watcher, git) and
`SettingsSyncTests` (whole Macs against an in-memory server, including random
edits on three Macs that must converge).
