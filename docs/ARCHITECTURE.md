# Architecture

## The parts

```
CleanMyApp (SwiftUI)          CleanCore (no UI)
┌──────────────┐   scan    ┌─────────────┐  asks about each folder  ┌──────────┐
│   AppModel   │──────────▶│ DiskScanner │─────────────────────────▶│ RuleBook │
│  and views   │           └─────────────┘                          └──────────┘
│              │   clean   ┌────────────────┐  may I delete this?  ┌──────────────┐
│              │──────────▶│ CleanupService │─────────────────────▶│ SafetyPolicy │
└──────────────┘           └───────┬────────┘                      └──────────────┘
                                   ├─▶ KeepList       (the user's Never Delete list)
                                   ├─▶ SecureRemover  (delete for good)
                                   ├─▶ system Trash, or Finder when an admin is needed
                                   └─▶ HistoryStore
```

Organize goes through `Organizer`, which moves files with the same `SafetyPolicy`, `KeepList` and `SecureRemover`.

`CleanCore` holds all the logic and has no interface code, so the tests cover it without launching the app. `scan-report` is a read-only command built on the same scanner.

## Scanning

`DiskWalker` runs up to eight threads that share a stack of folders. Each thread lists one folder with `getattrlistbulk`, which returns names and sizes for many files in a single system call, and then publishes the result in one locked step. Folders are numbered as they're found, so a parent always has a lower number than its children. One backwards pass at the end adds up every folder's size.

For each folder, `RuleBook` returns one of three answers:

| Answer | Meaning |
|---|---|
| `enter` | Look inside, and apply the given rules to what's there. |
| `claim` | Treat this folder as one item. Everything inside counts towards it. |
| `skip` | Don't open it. |

A claim can be *carvable*. An app's data is view-only, but the caches inside it can still be listed separately. No byte is counted twice.

The scan stays on the startup disk, counts a hard-linked file once, and never downloads files that exist only in iCloud.

### Adding a rule

Most new tools need one line in `RuleBook.makeExactRules`, plus the same path in `SafetyPolicy`. A test fails if the two disagree. Choose the safety level like this:

- `safe`: comes back by itself and holds nothing personal.
- `review`: anything a person might want to keep.
- `protected`: view-only. Anything the rules don't recognise ends up here.

## Deleting

Every deletion goes through `CleanupService.clean`. For each item:

1. `KeepList` refuses anything on the user's Never Delete list, inside it, or containing it.
2. `protected` items are refused.
3. `SafetyPolicy` checks the path again. It's an allowlist that knows nothing about the scan, so a mistake in a rule can't delete something private.
4. The file on disk is checked. It must be the one that was scanned, compared by device and inode number, and its name must match the disk's own spelling. Files that macOS marks as its own, or that the user locked in Finder, are refused.
5. Items already in the Trash are deleted. So are `safe` items, but only where `SafetyPolicy.rebuildsItself` agrees. Everything else is moved to the Trash, even if the scan called it safe.

Mac disks usually ignore letter case, so `~/library/mail` opens the real Mail folder. `SafetyPolicy` and `KeepList` compare in lowercase for that reason.

`ProtectedFilesTests` tries to get past all of this. It asks for every path in macOS's own list of protected files (`/System/Library/Sandbox/rootless.conf`), for the system folders of the Mac it runs on, and for a made-up home folder full of keychains, mail and keys that are all labelled safe.

### Other programs on the same Mac

This app can have Full Disk Access when other programs don't, so they mustn't be able to steer it. `TamperingTests` covers these cases:

- **Odd names.** Swift reads a slash and a combining mark after it as one character, which can hide where a folder ends. `PathTools` splits and compares paths by byte.
- **Swapped folders.** The system call for the Trash takes a path, so a folder could be replaced by a link at the last moment. Afterwards the app checks that the scanned file is the one in the Trash, and only then calls it done. If it can't confirm that, it says so and leaves everything where it is. Moving it back would mean trusting the same path again.
- **Forged history.** Any program can write the history file, so it never decides where Put Back puts something. That comes from what the app moved itself since it opened, or from macOS's own record in the Trash.
- **Links while putting back.** Missing folders are created one at a time inside the open folder above, never through a link.
- **Copied app IDs.** An app chooses its own bundle ID and name, and folders can be named after either. When another app's ID or name matches one of them, uninstalling leaves the support files alone.

Permanent deletion doesn't have the swapped folder problem, because `SecureRemover` works on open folders. When Finder moves something with an administrator's permission, a swap can't be prevented. It's noticed unless the scanned file ends up in the Trash as well.

### The Never Delete list

Each entry stores a path and the file's inode number. APFS never reuses those numbers, so a file is found again after a rename or a move, and `KeepList` looks for it again before each deletion. If an editor replaces the file when saving, the entry follows the path. If a new file takes the old name, both are kept.

If the list can't be read, `KeepList` refuses everything until the user starts a new one.

### The Trash

`TrashStore` lists the Trash and works out where each item came from. It uses what the app moved itself since it opened, and then the Trash's `.DS_Store`, where macOS keeps the original folders. `PutBackRecords` reads that file. The format isn't documented, so it checks every offset, and treats anything unexpected as "not known". Put Back passes the same path checks as deleting, and never replaces an existing file.

### Why deletion doesn't use paths

With Full Disk Access, this app can reach files that other apps can't. Another program could try to exploit that by replacing a cache folder with a link to, say, Messages, right after a scan. `SecureRemover` opens the parent folder with `O_NOFOLLOW_ANY`, which fails if any part of the path is a link, and then deletes relative to folders it already holds open. A link found inside a folder is removed, never followed.

Moving to the Trash uses the system call for it, which takes a path. The same checks run just before, but a very small gap remains. Anything moved that way can be put back.

### What the app can't do

- It has no root helper. If an app needs an administrator to remove it, Finder is asked to do it, and macOS shows its own password prompt.
- It has no network code and runs no shell commands.
- It isn't sandboxed, because the App Sandbox doesn't allow scanning the whole disk. It does use the hardened runtime.

## Organizing

`FileGrouping` decides what belongs together, from file names alone. It splits each name into words, drops the ones that say nothing (such as “final”, “IMG”, months, and the user's own name), and looks for words that several files share. One word in common takes three files, or two when it's all that one of the names says. Files without a topic are grouped by type. A photo stays with its Live Photo clip, and a video with its subtitles.

`Organizer` does the moving:

1. `SafetyPolicy.organizingRefusal` only allows ordinary folders in the home folder, and iCloud Drive. Folders that belong to a project are refused too, because their files refer to each other by location.
2. Only loose files are taken. Folders, links, hidden files, unfinished downloads, unknown types and small `.key` files stay.
3. The list for undoing is saved before the first file moves. If it can't be saved, nothing moves.
4. Each file is checked again and moved with `SecureRemover.move`, which never follows a link or replaces a file.

Any program can write the saved list, so undoing trusts nothing in it. It holds plain names, not paths, and each move has to pass the same checks again.

## Decisions

| Decision | Why |
|---|---|
| Swift package, not an Xcode project | Opens in Xcode, and also builds with only the Command Line Tools. |
| Leftovers need a bundle ID as their name, and no installed app from the same developer | Missing a leftover wastes space. Getting one wrong loses someone's data. |
| `node_modules` and similar need their project file next to them | A folder with that name may belong to an installed tool, which would break. |
| Caches of open apps aren't preselected | Clearing them while the app runs can cause glitches. |
| Organize doesn't look inside files | Reading them would be slow, and would download files that exist only in iCloud. |
| Simulators are view-only | Deleting their folders directly leaves Xcode's records wrong. |
