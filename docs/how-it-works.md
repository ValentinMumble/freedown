# How Freedown works

Freedown is one Mac app. It has no server and no account: it reads your Photos library and your disk, and changes them
only when you ask. What it can do, and why it measures things the way it does, is in the [README](../README.md). This page
is about what happens when you use it, what can be undone, and where to look when something is wrong.

## The parts

```
                         ┌───────────────────────────────┐
 Photos ◀──PhotoKit─────▶│ Freedown                      │──▶ ffmpeg (Homebrew): shrinks a video, scores the copy
   │                     │                               │
   ▼                     │ Library    what the app shows │──▶ Finder: trashes what macOS keeps from other apps,
 iCloud Photos           │ Analysis   Vision and hashes  │            empties the Trash
                         │ Shrinker   the video queue    │
 Photos' database ──────▶│ Cleanup    this Mac's disk    │──▶ docker, brew, simctl, git, gh: their own clean-ups
 iCloud's quota cache ──▶│ DiskUsage  what grew          │
 brctl quota ───────────▶│                               │──▶ ~/Library/Application Support/Freedown
                         └───────────────────────────────┘                    │
                                                                             ▼
                                                             Usage, a dashboard of mine (reads two files)
```

- **Photos** is only changed through PhotoKit, Apple's way in for other apps. Photos then syncs the change to iCloud:
  Freedown never talks to iCloud Photos itself.
- **Photos' own database** is only read, for two things PhotoKit does not tell: what is in Recently Deleted, and which
  scanner made a photo.
- **iCloud's storage** has no official way in. The split by app is an answer macOS keeps from Apple's servers, and the
  free space comes from the `brctl quota` command.
- **ffmpeg** is only needed to shrink videos.
- **Usage** reads `icloud-free.json` and `savings.json` from the data folder. It goes by their field names and by the kinds
  of saving, so renaming one breaks it there.

## What happens when the app opens

1. It asks Photos for every item. The files behind each one are slow to ask for, so they are kept from the last time, and
   only new or changed items are asked about again.
2. It looks for exact copies and film scans, then reads the iCloud storage.
3. It puts back the videos that were still waiting to be shrunk, and goes on.

A change in Photos, made there or here, shows about a second later. iCloud's and the Mac's free space are read every
minute, and when you come back to the app. Vision only looks at the photos once you open a view that needs it. The disk is
measured about once a day while the app is open.

Clean Up, Disk Usage, Large Files and Unused Apps do not need Photos: they open while the library is still loading, or
without access to it.

## What happens when a video is shrunk

1. The video joins a queue, kept on disk. Slow-motion videos are left out, and so are videos already shrunk and their
   copies.
2. One video is shrunk at a time. The next two are fetched from iCloud meanwhile. An edited video is taken as it looks
   now.
3. ffmpeg makes the copy, then the copy is checked:

   | Check                                    | If it fails                                          |
   | ---------------------------------------- | ---------------------------------------------------- |
   | Smaller than the original                | The copy is thrown away                              |
   | The same number of frames, give or take 1 | It waits for you: its quality could not be measured |
   | At least 20% smaller                     | It waits for you                                     |
   | Its quality score reaches the bar        | It waits for you                                     |

4. A good copy goes into Photos **next to** the original, with its date, place, favorite and albums.
5. **Nothing is freed yet.** Both are in iCloud until you press Delete Originals.

A copy that waits is not in Photos. Compare plays it against the original, and you save it anyway or discard it. The saving
and the quality bar are in Settings; a video keeps the bar it was queued with.

## What happens when duplicates are removed

Exact copies are items with the same second, the same dimensions and the same original size. Freedown keeps a favorite
first, then an edited one, then the one in the most albums, then the biggest. You can change its pick, but one of each group
always stays.

The others are simply deleted. **Nothing is carried over to the one that stays**: an album only the deleted copy was in
does not get the other one.

Similar shots work the same way, except that the pick is a favorite, then an edited one, then the best Vision score.

## What happens when an item is replaced

Remove Motion, Keep Edited Version, Convert to HEIC and splitting a half-frame scan all work alike:

1. Photos gives the item as it looks now, and the new version is made in a temporary folder.
2. The new item is added and the old one deleted **in one change**, for up to 200 items. macOS asks once for each. Say no,
   and that batch is as it was: nothing added, nothing deleted.
3. For all but the scans, the new items are read back from Photos. The space shown as freed is what they really take, and a
   new item that still holds a motion clip, or lost the one it should have, is named.

The new item keeps the date, place, favorite and albums. It loses its title, its keywords and the names of the people in it.

## What can be undone

| What you did                                  | Can it be undone?                                                                                     |
| --------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Deleted photos, videos, duplicates, originals | Yes, for 30 days: Recently Deleted, in Photos                                                         |
| Replaced an item, or split a scan             | Yes, for 30 days: recover the old one there, then delete the new one. After that the original is gone |
| Shrunk a video, original still there          | Yes: delete the copy                                                                                  |
| Changed a date                                | Yes: Photos keeps the original date, in Image › Adjust Date and Time                                  |
| Added to an album or to Favorites             | Yes, in Photos                                                                                        |
| Trashed an iCloud Drive file                  | Yes: from the Trash, or for 30 days on iCloud.com. Until then it is gone from all your devices        |
| Trashed an app, a large file, `node_modules`  | Yes, until the Trash is emptied                                                                       |
| Trashed a git worktree                        | Its folder, until the Trash is emptied. Git has already forgotten it; the branch is still there       |
| Cleaned a cache                               | No, but the tool or app fills it again                                                                |
| Deleted a simulator, or Docker images         | No. Xcode and Docker download them again; an image you built must be built again                      |
| Pruned Docker's containers or volumes         | **No.** What they held is gone                                                                        |
| Emptied the Trash                             | **No**                                                                                                |

The saved total does not go down when you recover something.

## When something fails

| Case                                          | What happens                                                                                                 |
| --------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| You say no to macOS                           | Nothing changes for that batch, and the ones after it are not tried                                          |
| Photos refuses a batch                        | An alert says why. Nothing in that batch changed, and the ones after it are not tried                        |
| One item can't be read, or has no iCloud copy | It is left out and named. The rest of the batch goes on                                                      |
| A photo makes no good HEIC                    | It stays a JPEG, and is not offered again                                                                    |
| A video fails (no network, an ffmpeg error)   | It shows as Failed with the reason, and the next one starts. It is not tried again by itself                 |
| ffmpeg is missing                             | The Shrink window says how to install it, and its button is off                                              |
| A video is deleted while being shrunk         | No copy is saved                                                                                             |
| The app quits while shrinking                 | The queue is kept. The video being shrunk starts over                                                        |
| The app quits while replacing                 | Batches you confirmed are done, the others are untouched. Start again on what is left                        |
| No Full Disk Access                           | No Recently Deleted, no size for the Trash or other apps' folders, and film scans are found by file name only |
| macOS holds no iCloud answer                  | No split by app. The free space still shows. Opening iCloud in System Settings makes macOS ask again         |
| `gh` is missing or signed out                 | A git worktree is offered only when its commits are already in the main branch                               |
| The disk pass can't list the home folder, or another place it measures | It stops and saves nothing. Disk Usage and Large Files keep the last good pass and say so. It tries again an hour later |
| It can't read a folder further down           | That folder counts as 0, and nothing says so                                                                 |
| A data file is damaged                        | It counts as empty, and the next save writes over it                                                         |

## The files it keeps

In `~/Library/Application Support/Freedown`:

| File                                  | What is in it                              | If it is lost                                          |
| ------------------------------------- | ------------------------------------------ | ------------------------------------------------------ |
| `savings.json`                        | What each change freed                     | The totals start from zero                             |
| `icloud-free.json`                    | iCloud's free space, at most once an hour  | That history is gone                                   |
| `shrink.json`                         | Every video tried, its copy, its score     | Freedown no longer knows which videos have a copy      |
| `queue.json`                          | The videos still to shrink                 | Queue them again                                       |
| `heic-refused.json`                   | Photos that make no good HEIC              | They are offered, and tried, again                     |
| `disk-history.json`                   | The sizes of big folders, one day at a time | "Grew since" starts over                              |
| `disk-usage.json`, `large-files.json` | The last disk pass                         | Made again by the next one                             |
| `resources.json`, `analysis.json`     | The files behind each item, Vision's answers | Made again: a slower launch, then a few slow openings |

Copies that wait to be compared are in `~/Library/Caches/Freedown/Previews`. Saving or discarding one removes its file.
Deleting its original does not: the file then stays, shown nowhere. Settings are in macOS's own preferences
(`com.valentinmumble.freedown`).

Work in progress sits in `freedown-*` folders in the Mac's temporary folder, removed when it ends. A crash leaves them there.

## Building and installing it

There is no release to download and no update by itself: the installed app is a build of this checkout. After a change:

1. Run the tests. They run inside the app, which then leaves Photos alone.

   ```sh
   xcodebuild test -project Freedown.xcodeproj -scheme Freedown -destination 'platform=macOS,arch=arm64' -derivedDataPath build
   ```

2. Build the version to keep:

   ```sh
   xcodebuild -project Freedown.xcodeproj -scheme Freedown -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build build
   ```

3. Check that no video is being shrunk and nothing is being replaced, then quit Freedown and replace it:

   ```sh
   rm -rf /Applications/Freedown.app && ditto build/Build/Products/Release/Freedown.app /Applications/Freedown.app
   ```

macOS ties its permissions to the bundle id. Change the id and it asks again for Photos, Full Disk Access, notifications
and Finder, and the settings start empty.

| Permission       | Asked                               | What it is for                                              |
| ---------------- | ----------------------------------- | ----------------------------------------------------------- |
| Photos           | At the first launch                 | Everything about photos                                     |
| Full Disk Access | Never: turn it on in System Settings | Recently Deleted, scanners, the Trash, other apps' folders |
| Finder           | The first time Finder has to help   | Files macOS keeps from other apps, emptying the Trash       |
| Notifications    | When a long job starts              | Saying how it went while you are in another app             |

## When something looks wrong

| What you see                                | Where to look                                                                                          |
| ------------------------------------------- | ------------------------------------------------------------------------------------------------------ |
| iCloud's free space did not move            | Shrunk videos: are the originals deleted? The split by app is macOS's last copy and can be old         |
| The Mac's free space did not move           | What went to the Trash is still there                                                                  |
| A video can't be picked for shrinking       | The Shrink button's tooltip says why                                                                   |
| A replacement left items out                | The window names the first five and why. The log below names them all                                  |
| An unused app is not listed                 | It ran in the background, wrote to its own data, or is in the apps to keep (Settings)                  |
| A `node_modules` folder is not listed       | Its project or its git repository changed lately, or it is outside the usual code folders              |
| Disk Usage says macOS would not list a place | Measure Again. The log below has macOS's reason                                                        |
| The window froze                            | No crash report is made then: `sample Freedown 2` shows what it is busy with                           |
| It crashed                                  | `~/Library/Logs/DiagnosticReports`                                                                     |

The app's log says what each load, shrink and failure did, with the names of the items. In zsh, `log` alone is another
command, so give its full path:

```sh
/usr/bin/log show --last 1h --style compact --predicate 'subsystem == "com.valentinmumble.freedown"'
```

## Changing it

- **A new view** starts in `Destination.swift`: its case, section, label, hint and filter. A view that is not a grid also
  needs its page in `ContentView.swift`.
- **Every change to the library** goes in `Library+Changes.swift`, and what it frees through `addSaving()`. A new kind of
  saving also goes in Usage's own list, or it counts there as space freed on the Mac.
- **A saved name never changes**: the keys in `Settings.swift`, the kinds in `Savings.swift` and the file names are on
  people's disks.
- **Never rename the temporary folders** without the check before installing: `freedown-*` is how a running job shows.
- **New files** in `Freedown/` and `FreedownTests/` join the build by themselves: the Xcode project follows the folders.
- **Code handed to Photos or Vision runs off the main thread.** Keep it out of `@MainActor` types, or mark it
  `nonisolated`: Swift 6 stops the app when such code turns out to belong to the main thread, and the compiler does not
  always warn.
