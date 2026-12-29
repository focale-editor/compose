# Contributing to Focale Compose

Thanks for helping improve Focale Compose. Bug reports, focused fixes, documentation improvements, and well-scoped features are welcome.

Please keep discussions constructive and follow these guidelines. An issue or pull request that lacks the information needed to review it might be closed until it can be completed.

## Before you start

- Search [existing issues](https://github.com/focale-editor/compose/issues) before opening a new one.
- Include a minimal reproduction for bugs: the layers, their settings and the pixel you expected.
- For a substantial feature or breaking change, open an issue and wait for maintainer feedback before investing in an implementation.
- If you plan to fix an existing issue, leave a comment so work is not duplicated.

Security-sensitive reports should not include secrets, private files, or personal data in a public issue.

## Development setup

Focale Compose follows the SDK constraint in [`pubspec.yaml`](pubspec.yaml). Install a compatible stable Dart SDK, fork the repository, and run:

```sh
git clone https://github.com/YOUR_ACCOUNT/compose.git
cd compose
dart pub get
```

Create a focused branch from `main`:

```sh
git switch main
git pull --ff-only
git switch -c fix/short-description
```

## Making changes

- Keep each pull request focused on one fix or feature.
- Match the existing architecture, naming, and formatting conventions. The [architecture notes](docs/architecture.md) explain the boundaries of each module.
- Keep the rendering core independent of Flutter, `dart:io` and file formats. Import PsdKit and XcfKit only from the dedicated adapters. The application opens files, manages colour profiles and caches, and chooses rendering limits.
- Add or update tests for behavior changes and bug fixes.
- Update the API documentation, the guides under `docs/`, the example and the README when behavior changes.
- Preserve compatibility unless the accepted issue explicitly calls for a breaking change.
- Do not bump the package version or edit the changelog unless a maintainer asks you to.

For breaking changes, document the migration path and use deprecation before removal when practical.

## Quality checks

Before opening a pull request, run:

```sh
dart format --output=none --set-exit-if-changed .
dart analyze
dart test
dart test --platform chrome
```

Set `CHROME_EXECUTABLE` if Chrome is not in its default location. Run both suites: the
package ships to browser workers, where integers are doubles.

Add any narrower platform, corpus, or integration checks relevant to the files you changed. If a check cannot run in your environment, explain why in the pull request.

### What to test

- Compare a blend or effect with a value worked out by hand, not with the output of the same code.
- Render a new effect in one piece and in tiles. Both must give the same pixels.
- Cover transparent and partially transparent pixels, and layers that cross the canvas edges.
- Check that invalid settings throw before any pixel is rendered.

### Changes that affect Focale

Focale keeps its own colour-managed renderer and compares it with this package on complete
layer stacks. This repository has no continuous integration. Maintainers run those comparisons,
and the tests of Focale Convert, before updating the commit that each application pins.

To try local changes in an application, add an untracked `pubspec_overrides.yaml` to it:

```yaml
dependency_overrides:
  compose:
    path: ../FocalePackages/Compose
```

Remove that file and run `flutter pub get` before committing the application's lockfile.

## Package illustration

Keep `screenshots/overview.svg` and its PNG together, with the shared Focale aperture and palette:

```sh
rsvg-convert -w 512 -h 512 screenshots/overview.svg -o screenshots/overview.png
```

## Pull requests

Open the pull request against `main` and:

- explain the problem and the chosen solution;
- link the related issue with `Fixes #123` when applicable;
- describe the tests you ran and the platforms you exercised;
- call out compatibility, performance, licensing, or migration implications;
- keep review follow-up commits on the same branch.

Pull request titles must use a [Conventional Commits](https://www.conventionalcommits.org/) type:

- `fix:` for bug fixes;
- `feat:` for new features;
- `docs:` for documentation;
- `test:` for tests;
- `refactor:` for behavior-preserving restructuring;
- `perf:` for performance work;
- `build:`, `ci:`, or `chore:` for maintenance;
- `revert:` for reverts.

Add `!` for an accepted breaking change, for example `feat!: revise the public API`.

A maintainer may ask for changes before merging. Continue pushing to the pull request branch; the pull request updates automatically.
