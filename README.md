<div align="center">
  <img alt="GitLoom app icon" src="docs/assets/gitloom-icon.png" width="104">
  <h1>GitLoom</h1>
  <p><strong>See what changed in a Git repository and share a report.</strong></p>
  <p>A native, offline Git history browser for macOS.</p>
  <p><code>macOS 15+</code> · <code>Apple silicon</code> · <code>Swift 6</code> · <a href="LICENSE">MIT</a></p>
  <p><a href="#build-and-run">Build and run</a> · <a href="#screenshots">Screenshots</a> · <a href="#contributing">Contributing</a></p>
</div>

GitLoom opens a local checkout or linked worktree and brings its commit timeline, branch history, and pending changes into one workspace. Compare branches or tags, then export Markdown release notes or a PDF snapshot that teammates can read without repository access.

## Screenshots

### Review Workspace

Search the timeline with <kbd>⌘</kbd><kbd>F</kbd>, select a commit, and inspect the patch for a changed file.

![GitLoom Review Workspace showing the Atlas Notes commit timeline and a selected unified diff](docs/assets/review-workspace.png)

### Branch Map and Working Tree

| Branch Map | Working Tree |
| --- | --- |
| See how branches merge and which commits are at the tips. | Inspect staged and unstaged changes separately. |
| [![Branch Map showing Atlas Notes merge topology](docs/assets/branch-map.png)](docs/assets/branch-map.png) | [![Working Tree showing pending files and an unstaged diff](docs/assets/working-tree.png)](docs/assets/working-tree.png) |

The screenshots use the fictional Atlas Notes repository from the test suite.

## What you can do

- **Find a change.** Search commits by ID, author, message, or ref. Follow a file through renames or open a folder’s activity for the selected period.
- **Compare local refs.** Pick two branches, tags, or commits to see each side’s unique commits and the net file changes. Export the comparison as Markdown.
- **Inspect your working tree.** See pending paths and patches, pin worktrees, and check ahead or behind counts against local tracking refs.
- **Share a PDF snapshot.** Choose the sections you want and save reusable presets. **External Summary** keeps aggregate activity while hiding repository and ref names, commit IDs, authors, messages, and paths.

Repository inspection runs offline and read-only. GitLoom uses the system Git executable and keeps recent repositories, pinned worktrees, and report presets on your Mac.

## Build and run

You’ll need a Mac with Apple silicon, macOS 15 or newer, and Xcode or Command Line Tools with Swift 6 and Git.

```sh
git clone https://github.com/GZVS/GitLoom.git
cd GitLoom
./scripts/package-app.sh
open dist/GitLoom.app
```

The packaging script builds an ad-hoc signed app for local use. Choose **Open Repository** and select a checkout or worktree.

### Export a PDF from Terminal

```sh
./dist/GitLoom.app/Contents/MacOS/GitLoom \
  --export-pdf /path/to/repository \
  --output /path/to/report.pdf \
  --summary-only
```

Omit `--summary-only` for the full report. To select a date range, add `--start YYYY-MM-DD --end YYYY-MM-DD --tz Europe/Athens` with your preferred time zone.

## Contributing

Bug reports and pull requests are welcome. When reporting an issue, include the macOS version, the steps to reproduce it, and sample data you can share publicly. For changes to Git parsing or reporting, add a small reproducible fixture where possible.

```sh
swift test
```

| Module | Responsibility |
| --- | --- |
| `GitLoomCore` | Local Git inspection, graph layout, and report generation |
| `GitLoomUI` | SwiftUI workspace, state, and report preview |
| `GitLoomApp` | macOS application and command-line entry points |

## License

GitLoom is available under the [MIT License](LICENSE) and was developed by [Georgios Zacharidis](https://gzvs.github.io/).
