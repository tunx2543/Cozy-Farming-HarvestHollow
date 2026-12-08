# Vercel + Render + Supabase deployment plan

This repository already has an asset-hosting protocol in `server/asset-origin.js` and
`server/static.js`. It is safer to use that protocol than to move the game page or
WebSocket connection to a serverless function:

- Render remains the authoritative page, HTTP API, and WebSocket origin.
- Vercel serves only immutable, build-pinned browser assets under
  `/b/<BUILD_HASH>/{public,shared,vendor/three}/...`.
- The browser keeps API and WebSocket traffic on the Render origin. This preserves
  the current same-origin security checks and the existing `/ws` handshake.
- Supabase is the intended durable data store for hosted farms, but the current
  `Persist` and `FarmRegistry` implementations still depend on local filesystem
  snapshots, journals, farm metadata, and per-farm directories.

## Vercel asset deployment

The root `vercel.json` builds `dist/public`, `dist/shared`, and
`dist/vendor/three` from the checked-in game source and installed Three.js package.
The rewrites preserve the exact versioned paths emitted by the Render server.
The server's pack endpoint is not copied as a static file; the client's existing
asset fallback can request packs from Render when the Vercel asset host does not
have a generated pack.

After the Vercel project is connected to this repository, set its root directory
to the repository root and deploy this branch. The resulting Vercel origin is then
set as `HH_ASSET_ORIGIN` on the Render service. Do not set that variable until
the Vercel deployment has been verified to return the pinned paths with CORS.

## Render service

The existing Render services named `cozy-farming-2d-preview` and
`cozy-farming-l65c` are connected to a different repository (`Cozy-farming`).
Do not repoint or overwrite them for this project.

Create a separate Render web service from this repository, using the existing
Dockerfile and `HH_MODE=multi`. Use one instance only: the farm registry and
scheduler are process-local, and multiple instances would create divergent copies
of the same farm.

## Persistence safety gate

**Do not expose farm creation to players on an ephemeral filesystem.** The current
`server/persist.js` writes atomic snapshots, append-only journals, archives and
backups to disk. `server/farms.js` also writes farm metadata and per-farm data
directories. A Render free instance has no persistent disk, so a restart or
suspension could lose acknowledged player progress.

Before public launch on a free backend, implement and test a Supabase-backed
persistence adapter for snapshots, journal events, farm metadata, and the
farm lifecycle. Preserve the existing replay ordering, crash recovery, schema
migrations, per-farm isolation, and single-writer invariant. Do not simply upload
occasional snapshots: that would leave a window in which acknowledged actions
could be lost.

Until that adapter is complete and tested, use the existing local/test mode only.
A paid persistent disk is an alternative, but is not assumed by this plan.

## Required verification before launch

1. Vercel returns HTTP 200 for the current build's main module, shared modules,
   and Three.js import-map target under the exact `/b/<BUILD_HASH>/...` paths.
2. Those paths include `Access-Control-Allow-Origin: *` and immutable caching.
3. Render's `/api/status` reports the same build hash and asset-origin state
   `match`; the browser only receives the hosted asset variant after its SRI probe.
4. `/api/farms`, farm status, invite/rekey/delete, and `/ws?farm=<id>` work on
   the Render origin.
5. A forced process restart after acknowledged game actions restores the exact
   farm state from Supabase; journal replay and backup recovery tests pass.
6. Verify one Render instance only. Do not scale horizontally until registry,
   scheduler, rate limits, and farm ownership are coordinated through shared state.
