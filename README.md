<img src="docs/images/logo.png" alt="" width="128">

# Safa Clean

A native Mac app that scans your whole disk, sorts what it finds, and shows the biggest things first so you can delete them one at a time or all together. Built with Swift and SwiftUI, with no third-party code. Made by Arjin Joshi.

![The overview, showing how much is safe to clean and what is using space](docs/images/overview.jpg)

## What it does

- **Scans everything you can reach**, including your folders, apps, caches, logs, developer files and the Trash. On an 8-core Mac, 1.1 million files took about 7 seconds.
- **Clean My Cache** clears caches and logs that your apps rebuild on their own, in one click. Apps that are open are left out.
- **Clean Up Media** shows your videos, photos and audio as previews. Click a preview to see the file in Finder.
- **Uninstalls apps** along with their support files. Mac apps, web apps and games are listed separately.
- **Finds the rest**: installers, archives, large files, device backups, `node_modules`, Xcode build data, and data left by apps you removed.
- **Folders** lets you walk through your disk, largest folder first.
- **Organize** puts related files together. Pick a folder such as Downloads, and it suggests a folder for each group: “Trek day 1.mov” and “Trek budget.xlsx” go into “Trek”, and the rest are sorted by type. You can rename a folder, untick files, and undo it later.
- **Trash** shows what's in it and where each item came from. Select items to put them back or delete them forever, or empty it all at once.
- **Never Delete** is a list of files and folders you pick in Finder. The app won't delete them, even if you rename or move them.
- **Light and dark mode** follow your Mac, or you can choose one.

Colour only ever means one thing: teal is safe to clean, amber is your call, and grey is view-only.

![Media shown as previews, largest first](docs/images/media.jpg)

![The Trash, with buttons to put things back or delete them forever](docs/images/trash.jpg)

![The Never Delete list](docs/images/never-delete.jpg)

![Organize, showing which files would go into which folder](docs/images/organize.jpg)

## Install

Needs macOS 14 or later, on Apple silicon or Intel.

1. Download the `.dmg` from [Releases](../../releases/latest), open it, and drag **Safa Clean** to **Applications**.
2. Open it. macOS will say it can't check the app, because this build isn't notarized by Apple. Go to **System Settings > Privacy & Security**, scroll down, and click **Open Anyway**. You only do this once for each version.
3. Turn on **Full Disk Access** when the app asks. After installing an update, you may need to turn it on again.

Until version 1.2 this app was called Clean My App. If you have it, quit it before you open Safa Clean, then drag the old app to the Trash. Your settings, history and Never Delete list come along.

Only do step 2 for a copy you downloaded from this page. Each release lists a SHA-256 checksum you can compare with `shasum -a 256 <file>`.

## How it keeps your files safe

- Nothing is deleted until you've seen the list and confirmed it.
- Caches and logs that rebuild themselves are deleted right away. Everything else goes to the Trash, so you can put it back.
- macOS itself, Mail, Messages, Photos libraries, passwords, keys, and the data of apps you still have can't be deleted with this app. The tests ask to delete every path on macOS's own list of protected files, and each one has to be refused.
- Anything on your Never Delete list is refused too, along with any folder that contains it. If the list can't be read, the app deletes nothing until you fix that.
- Organize only moves files after you've seen the list. It never replaces a file, and it leaves folders, projects, app data and anything on your Never Delete list where they are.
- Every path is checked a second time, by separate code, just before it's deleted. The app never follows links, and it refuses anything that changed after the scan.
- The app has no network code. History stays in a file on your Mac that only you can read.

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how this works.

## Good to know

- Sizes are what files take up on disk. Copies made by APFS share space, so deleting one can free less than its size.
- "Leftovers" are matched by name, so check them before you delete. They go to the Trash.
- Put Back needs to know the original folder. The app remembers what it moved while it's open, and reads the rest from macOS's own record in the Trash. When macOS didn't save it, drag the file out of the Trash in Finder.
- The Never Delete list only applies to this app. Finder and other apps can still delete those files.
- Organize matches files by name and type, not by what's inside them, so check its list. Apps that remember where a file was, such as video editors, may ask you to find it again after it moves.
- Purgeable space, Time Machine snapshots and other disks aren't scanned.

## Build it yourself

```bash
scripts/test.sh        # run the tests
scripts/build-app.sh   # build dist/Safa Clean.app
scripts/make-dmg.sh    # pack it into a disk image
```

You can also open `Package.swift` in Xcode. To see what a scan finds without opening the app, run `swift run scan-report --top`. Add `--check` to ask the safety checks about every item. It can't delete anything.

## Terms and license

By using the app you agree to the [Terms and Conditions](TERMS.md). The code is under the [MIT License](LICENSE).

Safa Clean is an independent project by Arjin Joshi. It isn't connected to Apple or to MacPaw, the maker of CleanMyMac.
