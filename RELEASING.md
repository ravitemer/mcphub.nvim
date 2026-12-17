# Releasing `mcphub.nvim`

This guide covers solo-maintainer releases for `mcphub.nvim` and coordinated releases with [`mcp-hub`](https://github.com/ravitemer/mcp-hub).

## Which Release Path Do I Need?

| What changed? | Path |
|---|---|
| Plugin only (UI, extensions, native servers, docs) | **Case A — Plugin-only release** |
| Backwards-compatible `mcp-hub` fix/feature (`5.x` with `7.x`) | **Case B — Backend release** (in `mcp-hub`) + optional plugin pin bump |
| Breaking / protocol change or new minimum backend version | **Case C — Coordinated release** (strict 4-step order) |

> **Automatic CI & Docs Deploy:** Every push to `main` runs cross-platform CI (`.github/workflows/ci.yml`) and automatically deploys VitePress documentation to `https://ravitemer.github.io/mcphub.nvim/` (`.github/workflows/deploy.yml`).

---

## Case A: Plugin-Only Release (`mcphub.nvim`)

1. Commit your code/doc changes on `main`.
2. Add a `## [X.Y.Z] - YYYY-MM-DD` section to `CHANGELOG.md` and commit it.
3. If you edited `doc/**/*.md`, verify the VitePress build locally:
   ```bash
   (cd doc && npm ci && npm run build && rm -rf node_modules .vitepress/dist .vitepress/cache)
   ```
4. Run the release script (formats, runs MiniTest, rebuilds `doc/mcphub.txt`, checks `:helptags`, bumps `lua/mcphub/utils/version.lua`, commits, tags, pushes `main` + tag, and creates the GitHub Release):
   ```bash
   ./scripts/release.sh patch      # or: minor | major | 7.0.1
   ```
   *(Dry-run locally without pushing: `RELEASE_PREPARE_ONLY=1 ./scripts/release.sh patch`.)*

---

## Case B: Backwards-Compatible `mcp-hub` Release (`5.0.x` / `5.1.0`)

`mcphub.nvim 7.x` accepts any `mcp-hub >= 5.0.0, < 6.0.0`, so global installs pick up `5.x` updates automatically.

1. Release `mcp-hub` first using its `./scripts/release.sh patch` (publishes to npm `--tag next` first, then promote with `npm dist-tag add mcp-hub@<version> latest`).
2. *(Optional)* To also update bundled-binary users (`bundled_build.lua` installs exact `REQUIRED_NODE_VERSION`), bump both versions in `mcphub.nvim`:
   ```bash
   # After adding ## [7.0.1] to mcphub.nvim/CHANGELOG.md:
   ./scripts/release.sh patch --backend 5.0.1
   ```

---

## Case C: Coordinated / Breaking Release (e.g. `mcp-hub 6.0.0` + `mcphub.nvim 8.0.0`)

**Always follow this exact order** so `bundled_build.lua` can fetch the new `mcp-hub` tarball immediately while older users on `@latest` aren't broken mid-flight:

1. **Publish `mcp-hub` to npm under `--tag next` first** (in the `mcp-hub` repo):
   ```bash
   ./scripts/release.sh major next
   ```
   Verify npm serves it:
   ```bash
   npm view mcp-hub@6.0.0 version engines dist-tags
   ```
2. **Release `mcphub.nvim` immediately** (in the `mcphub.nvim` repo, after updating `CHANGELOG.md`):
   ```bash
   ./scripts/release.sh major --backend 6.0.0
   ```
3. **Smoke-test a clean bundled install** (`bundled_build.lua`) against public npm and run `:checkhealth mcphub`.
4. **Promote `mcp-hub` to `@latest`:**
   ```bash
   npm dist-tag add mcp-hub@6.0.0 latest
   ```

---

## Rollback

- **Before promoting `@latest`:** Do not promote `next`. Fix forward as a new patch (`+0.0.1`), update `REQUIRED_NODE_VERSION` if needed, and deprecate the broken version (`npm deprecate mcp-hub@<broken> "..."`).
- **After promoting `@latest`:** Ship a fixed patch pair (`+0.0.1`). Never advise users to downgrade across a security boundary.
