# Avaldamine: Homebrew ja npm

Projekt on pakendatud kahel viisil:

- **Homebrew** – `packaging/homebrew/Formula/cutter.rb`, mis ehitab binaari allikast
  (sobib isikliku tap'i jaoks; `homebrew-core` vajab tavaliselt suuremat tuntust).
- **npm** – `npm/` kaust, mis saadab kaasa natiivse binaari ja väikese JS-käiviti
  (`@siilak/cutter`).

Enne avaldamist asenda kõikjal platshoidik `USERNAME` oma GitHubi/npm kasutajanimega
ning `REPLACE_WITH_COMMIT_SHA` õige commiti sha-ga:

```bash
grep -rl USERNAME . --exclude-dir=target
grep -rl REPLACE_WITH_COMMIT_SHA . --exclude-dir=target
```

## 1. Git repositoorium ja esimene release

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

Homebrew valemid elavad eraldi tap-repos (`homebrew-cutter`):

```bash
gh repo create homebrew-cutter --public --clone
mkdir -p homebrew-cutter/Formula
cp packaging/homebrew/Formula/cutter.rb homebrew-cutter/Formula/cutter.rb
```

Täida valemis `USERNAME`, tag ja `revision` (täispikk commit sha):

```bash
git rev-parse v0.1.0   # cutter repo sees
```

Seejärel avalda tap ja paigalda:

```bash
cd homebrew-cutter
git add . && git commit -m "cutter 0.1.0" && git push
brew tap USERNAME/cutter
brew install USERNAME/cutter/cutter
```

Kontroll: `brew test USERNAME/cutter/cutter` ja `brew audit --strict cutter`.

> Alternatiiv: kui tahad levitada valmis binaari ilma Rusti ehitamiseta, tee
> hoopis **cask** (`Casks/cutter.rb`), mis laeb GitHubi release'ist `.tar.gz` ja
> kontrollib sha256-ga.

## 3. npm

```bash
cd npm
npm login
./scripts/prepare.sh   # ehitab release-binaari ja kopeerib selle npm/bin/cutter-<platvorm>
npm publish
```

Kasutamine:

```bash
npx @siilak/cutter video.mp4
# või globaalselt
npm install -g @siilak/cutter
cutter video.mp4
```

`prepare.sh` lisab ainult selle platvormi binaari, kus seda jooksutad. Avalikuks
paketiks lisa ka teised platvormid, nt:

```bash
rustup target add x86_64-apple-darwin
cargo build --release --target x86_64-apple-darwin
cp target/x86_64-apple-darwin/release/cutter npm/bin/cutter-darwin-x64
```

Käiviti `bin/cutter.js` valib binaari `process.platform` + `process.arch` järgi ja
annab selge vea, kui selle platvormi binaar paketis puudub.

## 4. Uue versiooni avaldamine

1. Tõsta versiooni `Cargo.toml`-is ja `npm/package.json`-is.
2. Uuenda Homebrew valemis `tag` ja `revision`.
3. `git tag vX.Y.Z && git push origin vX.Y.Z` + GitHubi release.
4. `brew` tap: commit + push; npm: `./scripts/prepare.sh && npm publish`.

## Märkused

- Litsents on MIT (`LICENSE`) – vaheta vabalt, kui eelistad teist.
- `crates.io` avaldamine (`cargo publish`) on samuti võimalik, kuid paketi nimi
  `cutter` võib olla juba hõivatud – kontrolli `cargo search cutter`.
