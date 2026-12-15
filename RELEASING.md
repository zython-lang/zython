# Releasing Zython

The release has two parts: the packages (built once, published to GitHub Releases
and the website) and the static website (`zython-lang.org`, maintained in its
own folder/repository alongside this one). Nothing here needs anything
installed beyond `git`, `python3`, `tar`, `zip` and `curl`: `./build.sh` sets
up the compiler toolchain.

## 1. Check

```sh
./build.sh test              # compiler unit tests
./build.sh test-all          # every parity suite; all must pass
```

Set the version in `src/cli/mod.zig` (`VERSION`) and in `CHANGELOG.md`.

## 2. Build the packages

```sh
./build.sh                                   # sets up the toolchain
tools/release.sh 0.1.0 --site /path/to/WebSite/zython-site-dist
```

This cross-compiles `zy` for Linux (x86-64, aarch64), macOS (Intel, Apple
silicon) and Windows (x86-64), one after another (in parallel they exhaust
memory), packs each with the standard library into `dist/releases/0.1.0/`,
writes `SHA256SUMS`, and — when `--site` is given (or a sibling
`WebSite/zython-site-dist` is detected locally) — copies the archives into
`<site>/releases/0.1.0/`, updates `releases/latest` and `releases/latest.json`,
and fills the download table of `releases/index.html`.

> **Platform status:** Linux x86-64 is tested. macOS and Windows packages are
> cross-compiled and have not yet been tested on native hardware, so issues on
> those platforms are expected in 0.1.0.

Refresh the playground WebAssembly compiler and website timings when needed:

```sh
zig build playground --prefix /path/to/WebSite/zython-site-dist
./tests/bench/clasicos/tabla.sh > table.txt
tools/site_timings.py table.txt --site /path/to/WebSite/zython-site-dist --collatz-wasm 4.0
```

## 3. GitHub

```sh
git init && git add -A && git commit -m "Zython 0.1.0"
git branch -M main
git remote add origin git@github.com:zython-lang/zython.git
git push -u origin main
git tag v0.1.0 && git push origin v0.1.0
```

Pushing the tag runs `.github/workflows/release.yml`, which builds the packages
into `dist/releases/<version>/` and attaches them, with `SHA256SUMS`, to a
GitHub release whose text is `CHANGELOG.md`. To attach locally built packages
by hand instead:

```sh
gh release create v0.1.0 --title "Zython 0.1.0" --notes-file CHANGELOG.md \
  dist/releases/0.1.0/zy-* dist/releases/0.1.0/SHA256SUMS
```

Turn on, in the repository settings: Issues, Discussions, private vulnerability
reporting (Security → Advisories) and branch protection for `main` (CI must
pass).

## 4. Cloudflare Pages (website)

The static site lives in `WebSite/zython-site-dist/` (with `WebSite/wrangler.toml`).
The installers download from `https://zython-lang.org/releases/<version>/...`
(with automatic fallback to GitHub Releases), so the release archives should be
uploaded alongside the site using a **direct upload**:

```sh
cd /path/to/WebSite
npx wrangler login
npx wrangler pages project create zython-site --production-branch main    # once
npx wrangler pages deploy zython-site-dist --project-name zython-site
```

Then in the Cloudflare dashboard: Pages → `zython-site` → Custom domains → add
`zython-lang.org` (and `www`, redirecting to the apex). Headers come from
`zython-site-dist/_headers`. Limits that matter: 20 000 files per deployment and
25 MiB per file (each archive is ~6–10 MiB).

Check after deploying:

```sh
curl -fsSL https://zython-lang.org/install.sh | sh
zy version
```

## 5. Before announcing

- Verify the Discord invite link in `README.md` and `zython-site-dist/community/index.html`
  does not expire.
- Verify `conduct@zython-lang.org` forwarding is configured (referenced in
  `CODE_OF_CONDUCT.md` and `zython-site-dist/community/index.html`).
- Read `README.md` and the site once as a new user would.
