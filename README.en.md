<div align="center">

<img src="VOTkraken/Assets.xcassets/AppIcon.appiconset/icon_256.png" width="128" alt="VOTkraken icon">

# VOTkraken

**A native Git client for macOS that shows what will happen before it happens.**

macOS 15 or later · Swift 6 and SwiftUI · No dependencies · In English and Spanish

[Leer en español](README.md)

</div>

![The commit graph, with the branches on the left and the details of a commit on the right](docs/images/graph-en.png)

VOTkraken uses the `git` you already have, with your settings, hooks and keys. It keeps nothing in a format of its own: switch to the terminal whenever you like and the app updates by itself.

- [What it does](#what-it-does)
- [Installation](#installation)
- [First steps](#first-steps)
- [Privacy and security](#privacy-and-security)
- [Development](#development)

## What it does

### Everyday work

- **Commit graph** with its branches and tags. Search by message, author, file or content; more commits load as you scroll.
- **Stage files, hunks or single lines**, with the changed words highlighted and the diff unified or side by side.
- **Undo and redo** commits, merges, resets, rebases and branch switches, with a warning if they were already pushed.
- **What you discard is not lost**: a copy stays for 30 days, to compare it or bring it back. Deleted stashes too.
- **Drag a branch onto another** to merge or rebase it, and commits onto commits to reorder or join them.
- **Early warnings**: conflicts before you merge or rebase, and passwords or huge files before you commit.
- Partial stash, worktrees, submodules, Git LFS, Git Flow, guided bisect, reflog, patches, `.gitignore` and commit signing.

![Uncommitted changes, with the diff of a file and the commit message](docs/images/changes-en.png)

### Tentacle: compare and combine

Both whole versions face to face, with curves that join each change. It tells apart what was added, removed, modified or only moved. From there you copy changes from one side to the other, combine two versions block by block, and solve merge conflicts with the result in view. It also compares any two files, and two folders, branches or tags as a tree.

![Tentacle comparing two versions of a file](docs/images/tentacle-en.png)

### Ink: the life of a file

A timeline through every version of a file, even if it was renamed. Each line has the colour of whoever wrote it, or of when it was written, and one click takes you to the commit where it was born.

![Ink, with each line in the colour of its author](docs/images/ink-en.png)

### Codemap: the project at a glance

A diagram of folders and files with arrows for who uses whom, circular dependencies marked, and the files a change may affect. Add notes and guided tours to show the code to someone else. It reads Swift, Kotlin, Java, C#, Rust, Dart, Python, JavaScript, TypeScript, CSS and the C family. Relations are approximate: they come from reading the text, not from compiling.

![Codemap of a small project](docs/images/codemap-en.png)

### Pull requests and issues

- **Live checks**: how many are left, which step each one is on and how long it has been running. They update by themselves.
- **Merge when they pass**: choose the method and get on with something else. If a check fails, conflicts appear or someone pushes another commit, it does not merge and tells you why.
- **Run again** a check that failed, and read its log without leaving the app.
- **Review** with line comments, viewed files, suggestions you can apply, resolved threads and approval.
- **Stacked pull requests**, issues with their comments, and a new branch from an issue.

![A pull request with its checks running](docs/images/review-en.png)

| | GitHub | GitLab | Bitbucket |
| --- | :---: | :---: | :---: |
| Sign in with the browser | Yes | Yes | With a token |
| Pull requests, review and merge | Yes | Yes | Yes |
| State of the checks | Yes | Yes | Yes |
| Steps of a running check | Yes | No | No |
| Run a check again | Yes | Yes | No |
| Issues | Yes | Yes | No |
| Self-hosted server, with a token | Yes | Yes | No |

GitHub, GitLab and Bitbucket have been tested with real accounts. If something fails, [open an issue](https://github.com/VictorOrts/VOTkraken/issues).

### Commit workshop

Interactive rebase with the result next to it while you decide: reorder, join, reword, drop or split a commit in two. It warns about conflicts before starting.

### Messages written on your Mac

On macOS 26 or later, with Apple Intelligence, the app suggests the commit message and explains what a commit or a branch changes. Apple's model does it on the computer itself, so your code never leaves it.

## Installation

You need a Mac with **macOS 15 or later**, and **Xcode 27** to build it. There is no version to download yet.

```bash
git clone https://github.com/VictorOrts/VOTkraken.git
```

```bash
cd VOTkraken && scripts/instalar.sh
```

The script builds the Release version, copies it to Applications and then deletes everything it built. To install it in another folder, pass it as an argument: `scripts/instalar.sh ~/Applications`.

If you have an “Apple Development” certificate in your keychain, the script signs the app with it, and macOS stops asking for access to the keychain after each version.

If `git` is missing, the app offers to install it with Homebrew or with Apple's tools.

## First steps

1. Press **⌘O** to open a repository, or **⇧⌘N** to clone one.
2. For pull requests and private repositories, sign in from **Settings (⌘,)**. Self-hosted GitHub and GitLab servers are added on the same screen.
3. To open repositories from the terminal, choose **VOTkraken → Install the votkraken Command…** and then:

```bash
votkraken .
```

| Shortcut | What it does |
| --- | --- |
| ⌘1 to ⌘6 | Changes, Graph, Codemap, Review, Pull requests and Issues |
| ⌘K | Search actions and branches |
| ⌘↩ | Commit |
| ⌘B | New branch |
| ⇧⌘F, ⇧⌘L, ⇧⌘P | Fetch, Pull and Push |
| ⌥⌘Z, ⌥⇧⌘Z | Undo and redo the last git action |
| ⌘D | Open the file in Tentacle |
| ⇧⌘D | Open the file in Ink |
| ⌥⌘T | Open the terminal in the repository |
| ⇧⌘T | Reopen the last closed tab |

## Privacy and security

- **No telemetry and no servers of our own.** The app only connects to the services of your remotes and to those you add in Settings.
- **Tokens are kept in the macOS keychain**, never in a preferences file.
- **Git passwords do not go through the app.** It uses git's credential helper and the SSH agent. If there is none for a server, the session or token you have in the app is used: also for push, pull and clone.
- **It asks before trusting.** A repository can bring hooks and settings that run programs just by opening it, or that expose your credentials. If it finds any in a folder you have not opened before, it shows them and opens nothing until you decide.
- **Nothing is overwritten blindly.** Force push uses `--force-with-lease` and `--force-if-includes`, and a pull request is only merged at the commit you reviewed.

If you find a security problem, please report it in private: the steps are in [SECURITY.md](SECURITY.md#security).

## Development

Open `VOTkraken.xcodeproj` and run the `VOTkraken` scheme. There are no dependencies to download. To open a repository on launch, pass the arguments `-openRepo /path/to/repo`.

| Folder | Contents |
| --- | --- |
| `VOTkraken/Git` | Running `git`, reading its answers, diffs and graph layout. No interface |
| `VOTkraken/GitHub` | GitHub, GitLab and Bitbucket clients, sign-in and keychain |
| `VOTkraken/Codemap` | Relations between files and diagram |
| `VOTkraken/AI` | Messages and explanations with Apple's model |
| `VOTkraken/App` | State of the app (`AppModel`) and of each repository (`RepositoryStore`) |
| `VOTkraken/Views` | SwiftUI views |
| `VOTkrakenTests` | Unit and integration tests, with temporary git repositories |
| `VOTkrakenUITests` | Interface and accessibility tests |

The unit tests take a few seconds and touch neither the network nor your preferences:

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkraken -destination 'platform=macOS' test
```

The interface tests take about ten minutes and move the mouse. macOS asks for permission to automate the interface. They use another app identifier, so they do not touch your preferences either:

```bash
xcodebuild -project VOTkraken.xcodeproj -scheme VOTkrakenUI -destination 'platform=macOS' test
```

### Contributing

Bugs and ideas go in the [issues](https://github.com/VictorOrts/VOTkraken/issues). Before a big change, open one to talk about it. In a pull request:

- If you fix a bug, add a test that fails without the fix.
- Texts are written in Spanish in the code, and their English translation goes in `VOTkraken/Localizable.xcstrings`.
- Code comments are in English and explain why, not what.

The version number comes from the last tag: with `v1.3`, the app says 1.3. What is done and what is pending is in [TAREAS.md](TAREAS.md), in Spanish.

If you distribute your own version, register your own OAuth apps on GitHub and GitLab and change the `clientID` values in `VOTkraken/GitHub/ForgeLogin.swift`. They are public identifiers, not secrets, but they stand for this app.

## License

[MIT](LICENSE). You can use, modify and distribute the code, as long as you keep the copyright notice.

VOTkraken is not affiliated with GitKraken, GitHub, GitLab, Bitbucket or Apple. Their names belong to their owners.
