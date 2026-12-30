# Publishing: Homebrew and npm

The project is packaged in two ways:

- **Homebrew** – `packaging/homebrew/Formula/cutter.rb`, which builds the binary from source
  (suitable for a personal tap; `homebrew-core` usually needs more popularity).
- **npm** – the `npm/` directory, which ships a native binary and a small JS launcher
  (`@siilak/cutter`).

Before publishing, replace the `USERNAME` placeholder everywhere with your GitHub/npm username
and `REPLACE_WITH_COMMIT_SHA` with the correct commit SHA:

```bash
grep -rl USERNAME . --exclude-dir=target
grep -rl REPLACE_WITH_COMMIT_SHA . --exclude-dir=target
```

## 1. Git repository and first release

```bash
git init
git add .
git commit -m "cutter 0.1.0"
gh repo create cutter --public --source=. --push

git tag v0.1.0
git push origin v0.1.0
gh release create v0.1.0 --generate-notes
```

## 2. Homebrew tap

Homebrew formulae live in a separate tap repository (`homebrew-cutter`):

```bash
gh repo create homebrew-cutter --public --clone
mkdir -p homebrew-cutter/Formula
cp packaging/homebrew/Formula/cutter.rb homebrew-cutter/Formula/cutter.rb
```

Fill in `USERNAME`, the tag, and `revision` (full commit SHA) in the formula:

```bash
git rev-parse v0.1.0   # cutter repo SHA
```

Then publish the tap and install:

```bash
cd homebrew-cutter
git add . && git commit -m "cutter 0.1.0" && git push
brew tap USERNAME/cutter
brew install USERNAME/cutter/cutter
```

Check: `brew test USERNAME/cutter/cutter` and `brew audit --strict cutter`.

> Alternative: if you want to distribute a prebuilt binary without building Rust,
> create a **cask** (`Casks/cutter.rb`) instead, which downloads the `.tar.gz`
> from the GitHub release and verifies it with sha256.

## 3. npm

```bash
cd npm
npm login
./scripts/prepare.sh   # builds the release binary and copies it to npm/bin/cutter-<platform>
npm publish
```

Usage:

```bash
npx @siilak/cutter video.mp4
# or globally
npm install -g @siilak/cutter
cutter video.mp4
```

`prepare.sh` adds only the binary for the platform you run it on. For a public
package, add the other platforms too, e.g.:

```bash
rustup target add x86_64-apple-darwin
cargo build --release --target x86_64-apple-darwin
cp target/x86_64-apple-darwin/release/cutter npm/bin/cutter-darwin-x64
```

The launcher `bin/cutter.js` selects the binary by `process.platform` + `process.arch` and
gives a clear error if the package has no binary for that platform.

## 4. Publishing a new version

1. Bump the version in `Cargo.toml` and `npm/package.json`.
2. Update the Homebrew formula's `tag` and `revision`.
3. `git tag vX.Y.Z && git push origin vX.Y.Z` + GitHub release.
4. `brew` tap: commit + push; npm: `./scripts/prepare.sh && npm publish`.

## Notes

- The license is MIT (`LICENSE`) – change it freely if you prefer another one.
- Publishing to `crates.io` (`cargo publish`) is also possible, but the package name
  `cutter` may already be taken – check `cargo search cutter`.
