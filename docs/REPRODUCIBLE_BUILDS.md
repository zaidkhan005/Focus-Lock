# Reproducible builds — investigation notes

Status: **investigation only; builds are not verified reproducible.** The
PROJECT_BIBLE asks that build reproducibility, or its limits, be documented.
This page records what is and is not pinned today and what to test on a Mac.

## What is pinned

- No third-party Swift packages, so there is no `Package.resolved` surface to
  drift.
- SQLite is vendored in `Vendor/SQLite` (source is fixed in the repository in
  each commit).
- CI uses a fixed runner image label (`ubuntu-24.04`, `macos-15-intel`) and
  Swift 6.1 (`swift-actions/setup-swift` with `swift-version: "6.1"`).

## What is not pinned

- The Swift 6.1 **patch** toolchain on macOS comes from the runner image's
  Xcode; GitHub-hosted runner images change over time and are not versioned
  by tag.
- The macOS SDK (Xcode version) on `macos-15-intel` is chosen by the runner
  and can change when GitHub updates the image.
- Ubuntu package updates inside `ubuntu-24.04` happen over time.
- `actions/checkout@v4` and `swift-actions/setup-swift@v2` are major-version
  tags, not commit SHAs.
- Release builds are not yet built with explicit flags such as `-fdebug-prefix-map`
  or with a pinned SDK path; Mach-O binaries normally embed build paths,
  timestamps and linker UUIDs.

## Known limits

- Mach-O release output is not byte-for-byte reproducible in general because
  of embedded UUIDs, timestamps (`--timestamp` signatures are not
  deterministic by design) and Xcode/SDK updates.
- Code signing (`codesign --timestamp`) produces different signature blobs
  each time and is expected to break byte equality. Reproducibility, if
  pursued, must compare the unsigned build products or the source plus
  dependency hashes, not the signed app.
- SwiftPM embeds absolute workspace paths in debug builds; release builds
  still embed some paths in dSYM and debug info unless stripped.

## What to test on a Mac

1. Clean checkout of a tag in two different directories, run
   `swift build -c release` in both, and compare SHA-256 of each unsigned
   binary (`FocusLockCore` objects, `focuslock-cli`, `FocusLockDaemon`, the
   app, both extensions).
2. Compare the two `Package.resolved` files (there should be none) and the
   `Vendor/SQLite` tree hash.
3. Record the exact `swift --version`, `xcodebuild -version`, `sw_vers` and
   SDK path for each build in DEVELOPMENT_LOG.md.
4. Re-run after a runner image update to measure drift.
5. If byte equality is required, investigate
   `SOURCE_DATE_EPOCH`-equivalent linker flags (`-no_uuid`, dead-stripping,
   `-fdebug-prefix-map`) and document what cannot be made reproducible
   (signature timestamps).

## Decision for now

No release exists. When the first signed build is produced, record the
toolchain versions and a checksum list in the release notes, and state
plainly that builds are "built from the tagged source with the recorded
toolchain", not "reproducible", until the tests above pass.
