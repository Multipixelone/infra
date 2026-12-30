# Link prebuild, signed-cache pull, and promotion runbook

**Status: enabled in source, not evidence of a live cache.** The repository sets
`linkCache.enable = true` and a signing public key. The checked-in Forgejo
workflow includes preparation and a separately guarded promotion job. Neither
source nor earlier offline checks establish the running generations, runner
scope, TLS, key agreement, or successful closure transfers.

**Roll out Link first.** The approved ncro migration separates ordinary
substitution from proof that Harmonia alone can serve a prepared closure.
Before changing client policy, verify both routes on Link, then prove cold
explicit-output copies on `impa`, `iot`, and `marin` without activation. Keep
Colmena for deployment. This runbook does not authorize provisioning, builds,
live probes, activation, or ref updates. Strict clients, Comin, and promotion
remain out of scope.

This replaces the [never-activated distributed-build design](link-distributed-builds.md).
The [decision record](ci-build-cache-decision-record.md) preserves the dated
changes and October incident. Fly cleanup remains independent; the owner reported
stopping Fly. Track **source implemented → provisioned → activated → live-tested**
separately: none follows automatically from the preceding state or a mock test.

## Architecture and trust

```text
Approved routing on Link:
  impa / iot / marin -> private nginx HTTPS :5050 / -> ncro 127.0.0.1:5052
  Link Nix daemon ----------------------------------> ncro 127.0.0.1:5052
    ncro -> Harmonia 127.0.0.1:5051 first, then public config.caches
  Link prebuild verification -> same HTTPS vhost /harmonia/ -> Harmonia only

Separately authorized cache proof:
  repository-scoped native Link runner -> checks -> build and root all three systems
    -> verify complete closures through /harmonia/ with the Link key
    -> cold copy via / on impa, then iot and marin; NO activation

Deployment path: Link-side Colmena build -> SSH closure push -> target activation

Later, separate project only:
  guarded exact-SHA deploy ref -> Comin/pull adapter -> pending root -> activation
```

### Ordinary substitution

The approved policy uses **ncro v2.5.0** on Link. Lower priority numbers win:

| Host                   | Primary (priority 10)                   | Direct alternative (priority 40) |
| ---------------------- | --------------------------------------- | -------------------------------- |
| Link                   | `http://127.0.0.1:5052`                 | `https://cache.nixos.org`        |
| `impa`, `iot`, `marin` | `https://nix-cache.nyc.finnrut.is:5050` | `https://cache.nixos.org`        |

These are Nix URL priorities (`?priority=10` and `?priority=40`), not ncro's
upstream order. Inside ncro, Harmonia comes first (10), then the public caches
from [`config.caches`](../modules/nixpkgs/substituters.nix) (20). Do not put ncro
or its nginx frontend in that upstream list. Keep the public verification keys
alongside Link's key: a response through ncro need not be signed by Link.

The migration removes `nixConfig.extra-substituters` from the flake while
retaining `extra-trusted-public-keys`. Accepting the flake configuration must
not append direct public URLs to the four hosts' policy. **Unmanaged consumers**
that relied on those URLs must configure their own substituters; keys alone do
not select a cache. [GitHub-hosted CI](../modules/ci.nix) configures public URLs
and keys directly from `config.caches`, independently of Link. The native
Forgejo runner builds on Link; its verification step has a separate trust policy.

Only **`impa`, `iot`, and `marin`** are prebuild/pull clients. They gain no
writable SSH store, new trusted user, remote builder, or client SSH host-key
authentication on Link.

**Keep Colmena today.** [`modules/configurations/nixos.nix`](../modules/configurations/nixos.nix)
sets `deployment.buildOnTarget = false` by default, passed into the hive by
[`modules/configurations/colmena.nix`](../modules/configurations/colmena.nix).
There is no target-build override in the inspected source. The established
[`Justfile`](../Justfile) recipes build on the invoking machine (Link for this
workflow) and push closures to targets over SSH. The signed cache does not replace
that deployment path, and a cache proof must not activate a client.

**Existing trust is not removed.** Forgejo on `impa` already controls the native
trusted Link runner. On 2026-11-13 its existing identity was re-scoped in place
from global to `tunnel/infra` (`owner_id=0`, `repo_id=1`), with labels, version,
and credential preserved; Forgejo had `tunnel` as its only user and no
collaborators, teams, or organizations. **Before any cache CI use**, re-check
that scope and who can submit trusted workflows. Stop if scope is global,
broader than intended, or unverified. Native CI is not an
untrusted-fork sandbox. Accepting Link's signing key also means trusting its
signed outputs; a signature is not independent proof of safe source or a
successful release.

Link is the owner's desktop, not an always-on cache service. During an outage,
running systems and local store objects remain usable. The direct official
cache can supply ordinary substitutions it holds, not every Link or third-party
path. Priority is not a guarantee of failover on every error. An explicit
copy from Link must stop if its source is unavailable.

The cache is **private, not a release-only object store**. An authorized reader
can retrieve any known path in Link's store, including private sources/configs,
not just the three promoted closures. Signatures protect integrity, not
confidentiality. The source ACL and TLS are security boundaries; do not publish
this listener, widen its ACL, bypass TLS, or copy private contents into logs/docs.

## Source ownership and independent gates

- [`modules/nix/link-cache.nix`](../modules/nix/link-cache.nix): ncro pin and
  upstreams, signer, HTTPS listener, firewall/ACL, hostname mapping, and host
  policy. Addresses come from [`modules/hosts.nix`](../modules/hosts.nix).
- [`modules/ci/prebuild.nix`](../modules/ci/prebuild.nix) packages
  [`lib/link-prebuild.py`](../lib/link-prebuild.py) as `link-prebuild`, supplies its
  configuration, and declares the offline check. Its `prepare --ledger`,
  `promote --run`, and `prune` entry points are CI/state-management operations,
  not activation.
- [`lib/ci.nix`](../lib/ci.nix) owns the fixed host list, cache hostname/port,
  verification prefix, and `deploy` branch;
  [`modules/ci/forgejo.nix`](../modules/ci/forgejo.nix) owns workflow guards;
  [`modules/ci.nix`](../modules/ci.nix) excludes deployment-ref builds on GitHub.
- [`modules/configurations/nixos.nix`](../modules/configurations/nixos.nix)
  exposes system-toplevel checks;
  [`modules/link/forgejo-runner.nix`](../modules/link/forgejo-runner.nix) owns the
  native runner and resource controls.
  [`modules/ci/tests/prebuild_test.py`](../modules/ci/tests/prebuild_test.py)
  exercises offline control flow with mock Nix and disposable bare Git.

Repository settings and independent gates:

- **`linkCache.enable = true`** overrides the option's disabled default. It gates
  the cache services, firewall, signing secret declaration, host policy, and
  Forgejo preparation/promotion steps. The ordinary `link-prebuild` check and
  `deploy` trigger exclusions are independent of this switch.
- **`linkCache.publicKey` is set** (option default `null`). Enabling requires a
  correctly shaped public key and encrypted `nix-cache/link.age`. File existence
  is not proof of usable material; Harmonia checks key agreement at startup.
- **`linkCache.pullOnlyHosts = [ ]`**: cache enablement configures the three
  clients' hostname mapping, substitution, signature trust, and `require-sigs = true`.
  It leaves local-build and fallback settings unchanged. Only hosts explicitly
  selected in this list get `max-jobs = 0` and `fallback = false`. Values are
  restricted to `impa`, `iot`, and `marin`; selecting a host while the cache is
  disabled fails that host's assertion. **Keep the list empty throughout the
  cache-first rollout.**
- Repository variable **`LINK_PREBUILD_PROMOTION` must equal `true`** for promotion.
  Keep it absent/false until the separately reviewed Comin/pull-adapter pass;
  there is no current consumer requiring a `deploy` ref. This interlock does
  **not** disable preparation once enabled workflows are published.

Publishing an enabled workflow, activating Link, and activating any client are
separate actions. Require Link readiness before publishing enabled preparation;
do not combine them into a fleet switch. Missing production prerequisites are
gates, not evidence of a broken running service.

## Endpoint and signing contract

**Local service naming:** use `<service>.nyc.finnrut.is`, independent of the
physical host. The cache's stable service hostname is `nix-cache.nyc.finnrut.is`;
Link is its current placement, not part of its client-facing identity. Relocating
the service should update placement and local resolution, not rename the client
URL. Naming does not grant public exposure: retain the private LAN listener,
port 5050, and existing access boundaries.

The migration uses **one nginx vhost** on `192.168.6.6:5050` with two distinct
cache roots. Neither backend should be reachable over the LAN.

- **Client substitution and explicit copies:** `https://nix-cache.nyc.finnrut.is:5050`
  routes cache requests to ncro at `127.0.0.1:5052`.
- **Link-only prebuild verification:** the helper's store URL is
  `https://nix-cache.nyc.finnrut.is:5050/harmonia`. nginx strips the `/harmonia/`
  prefix from allowed requests and forwards them directly to Harmonia at
  `127.0.0.1:5051`, bypassing ncro and all public caches. Only Link's source
  `192.168.6.6/32` may use this prefix, not other clients allowed on port 5050.
  This is a host ACL, not runner identity.

Network and TLS requirements:

- Enabled configurations give Link and the three clients a `networking.hosts`
  mapping to Link's LAN IP. The module adds no global flake `nixConfig` cache URL,
  public A record, publication registry entry, or Tunnel route.
- A dedicated DNS-01 ACME certificate uses the existing
  `/run/agenix/cloudflare-acme-dns01` credential. Propagation checks are pinned to
  **`1.1.1.1:53`**, avoiding the internal split-DNS shadow. DNS-01 needs control of
  the public challenge TXT record, **not a public A record or inbound port 80**.
  DNS authority/propagation, private credential availability, certificate-key
  handling, and successful live issuance/renewal remain unproven. A resolver
  setting is not issuance evidence; an HTTPS certificate is not permission to
  publish the cache.
- Both nginx and the early `nixos-link-cache` firewall chain restrict sources.
  The chain precedes broad `nixos-fw` accepts, including trusted `wg0`; simply
  opening TCP/5050 would not enforce this boundary. nginx ends with `deny all`.

| Reader  | Exact source IPv4 addresses          |
| ------- | ------------------------------------ |
| `impa`  | `192.168.6.50/32`                    |
| `iot`   | `192.168.8.111/32`, `192.168.5.3/32` |
| `marin` | `192.168.5.21/32`, `192.168.7.3/32`  |
| Link CI | `192.168.6.6/32`                     |

The table lists sources for TCP/5050. nginx enforces the narrower `/harmonia/`
ACL on every verification request, including NAR downloads. The firewall's
loopback exception is restricted to `lo`, not a remotely allowed loopback range.

Only GET/HEAD for `nix-cache-info`, narinfo, and allowed NAR paths are proxied,
without response buffering. At the root, ncro handles query-free metadata and
`nar/<store hash>.nar` with an optional allowed compression suffix. Two NAR
routes bypass ncro for clients with older cached narinfos: Harmonia's
`nar/<nar hash>.nar?hash=<store hash>` and the query-free nix-serve form
`nar/<store hash>-<nar hash>.nar`. Under `/harmonia/`, only the Harmonia NAR
form with that exact query is allowed. Deny other queries, writes, build logs,
and unrelated paths. Never widen the allowlist to make a probe pass.

Harmonia reuses the existing signing secret: encrypted `nix-cache/link.age` in
the private input. Its agenix name is `link-nix-cache-signing-key`, with runtime
path `/run/agenix/link-nix-cache-signing-key`, owner/group `root:root`, mode
`0400`. Pass the runtime path to `services.harmonia.cache.signKeyPaths`, never a
Nix path import or `readFile`. The NixOS module loads it as systemd credential
`sign-key-0`. Harmonia runs as a DynamicUser and reads the store database directly;
it does not need access to `nix-daemon`. Link checks that the credential matches
the configured public key at startup. Keep the signer out of ncro. Missing or
invalid signing material must block Harmonia verification, not existing nginx
sites globally.

No signing key is passed through CI secrets/environment; the cache service gets
**no Git/CI credentials**. This separation does not remove the native runner's
existing trusted-Nix authority over Link. On-demand narinfo signing must cover
dependencies, including paths obtained from public caches; signing only a system
toplevel is insufficient. The backend migration does not change the key or its
label. Keep `nix-cache/link.age`, its runtime path, and the `linkCache` option
names unchanged.

## Preparation, promotion, and retained state

Existing system checks already reference actual NixOS toplevels, but a cached
system check without persistent roots is not enough. Preparation runs only after
**Report verdict** succeeds, with cache enabled, in the authoritative repository
on a default-branch push or authorized dispatch. Checkout SHA must match the
event; tracked content, including the Tack manifest and lock, and submodules
must match that SHA. The authority is `https://git.finnrut.is/tunnel/infra.git`,
default branch `main`, eventual promotion target `refs/heads/deploy`—not the
GitHub mirror.

The helper's `lockDigest` covers **both** `.tack/pins.toml` and
`.tack/pins.lock.json`: `lock_digest()` in [`lib/link-prebuild.py`](../lib/link-prebuild.py)
hashes their names, lengths and exact bytes in that order with a format prefix.
A SHA-256 of the lock alone cannot stand in for it. Preparation rechecks the
digest after the builds; promotion compares it to the prepared manifest. If
either file changes, prepare the reviewed checkout again rather than reusing or
editing old evidence.

**The controller check is a gate, not advisory.** `lib/ci.nix` includes
`link-prebuild` in `gatingCheckPatterns`. The workflow passes the status reporter's
`resolved` ledger to `prepare --ledger`. Before building any host, the helper:

1. Requires exactly one `link-prebuild` ledger row with state `success`.
2. Evaluates this checkout's `checks.<checkSystem>.link-prebuild.outPath` and
   requires the check build's output to equal that exact path. The packaged
   `checkSystem` is the package's system (`x86_64-linux` on the native Link runner).
   An already-realized or substituted successful output is valid; a success label
   for an unsupported/skipped check without its realized output is insufficient.
3. Records `checkEvidence` in the prepared manifest; promotion rejects a manifest
   without that record. Older prepared manifests are incompatible: prepare again
   through the gated workflow, never hand-edit evidence into them.

The check confirmation builds `.#checks.<checkSystem>.link-prebuild` with
`--max-jobs 0 --builders ''` and forbids native flake-lock updates. Those Nix
flags do not check or update Tack pins.
**The evidence is the exact evaluated/realized output match, not proof that the
command never built anything or freshly reran the tests.**
This is a control-flow safeguard inside the already-trusted runner, not a new
security boundary against malicious workflows.

Preparation explicitly builds all three system toplevels through Link's daemon
with no remote builders, no lockfile mutation, and stable per-host out-links,
retaining existing `NIX_CONFIG` budgets. Native builds reuse Link's store; there
is no upload step. Native builds, closure queries, and verification stream stderr
for progress while capturing stdout for parsing; explicit Git commands keep their
output captured. Nix still inherits private-input authentication and may invoke
Git internally, so streamed diagnostics are not guaranteed credential-free.
Review logs before sharing; do not add shell tracing or dump inherited credentials
to diagnose a quiet job.

Preparation records SHA, lock digest, run/attempt, Nix version, check evidence,
host output paths, and verification. For the ncro migration, require the
**Harmonia-only HTTPS store** for both the remote recursive `nix path-info` and
`nix store verify`. Never substitute the aggregate root or loopback ncro. The
helper compares complete local and remote runtime-closure path sets and verifies
NAR contents recursively with `--sigs-needed 1`, only Link's key trusted, and
ordinary substituters cleared. Native Nix can accept content-addressed paths by
their content identity; that is not signature proof.
Unsigned/wrong-key negative tests therefore need input-addressed objects. The
helper isolates verification configuration, clears extra keys/private signers,
enforces TLS verification, uses fresh metadata state and zero narinfo TTLs, and
bounds HTTP concurrency. A local warm-store check, a `Sig` grep, cache-info
response, or top-level signature is insufficient. Preparation/verification
failure leaves `deploy` unchanged; real signing/content verification is still a
live validation gate.

Prepare a fresh run after changing the verification URL. The helper compares the
manifest's `cache` value to its configured store before promotion. A manifest
from the old root URL cannot attest to the new isolated route; never edit it to
match.

### Promotion safety, separately gated

**Promotion is not a prerequisite for cache use.** Keep its interlock off for this
rollout; the following safeguards must survive the later Comin/promotion pass.
The separate job requires successful checks, a nonempty prepared run with
controller-check evidence, the same repository/ref guards, and
`LINK_PREBUILD_PROMOTION == 'true'`. Both forges exclude `deploy` from build
triggers and retain defensive job guards; lock updates remain on the default
branch. Default-branch runs are not cancelled in favor of newer runs; correctness
must not depend on FIFO scheduling or token trigger suppression.

Promotion uses the existing `FORGE_TOKEN` through temporary credentials, not an
argv token or a new CI secret, and removes checkout's competing authorization
header. Before later enabling it, **verify the token's actual actor**, which may
be the human owner, and protect `deploy`: only the intended actor may advance it,
no force/delete or human merges, and required statuses—including
`checks / link-prebuild`—must already be successfully complete for the candidate.
Do not require the promotion job's own pending status for its push. These are
branch-protection prerequisites, not a claim that the helper queries Forgejo
statuses or configures protection itself.

Under the persistent promotion lock, the helper reconciles any unresolved intent,
validates prepared state/roots, then discovers authoritative default/deploy refs.
A missing deploy ref is distinct from a network/authentication error. Candidates
must still be the default tip, and existing deploy must be their ancestor. The
push names the **exact tested SHA** with an explicit lease on the observed old
SHA (or absence); no unconditional force or API ref replacement is allowed.
Default can advance between its check and the one-ref push: the contract is
**tested, monotonically advancing deploy**, not an atomic update of two refs or
an assurance that deploy is always the newest default tip.

### Roots, retention, and disk headroom

Persistent state is outside workspace cleanup:

```text
/var/lib/forgejo-runner/link/prebuild/
  runs/<unique-run-id>/{lock,manifest.json,roots/<host>}
  promotion.lock
  promotion-intent.json
  promoted.json
```

Never move root directories/filenames after Nix registers indirect roots. Their
visibility to the daemon across the runner's DynamicUser namespace and restart
must be demonstrated, not inferred from a symlink in a CI workspace. No manifest
commit is added: changing the source revision would change the tested closure.

Intent is durably recorded **before** push; recorded promotion is finalized
**before** pruning. Lost acknowledgement/cancellation keeps intent and roots.
On recovery, remote equal to candidate permits finalization; remote equal to old
permits safe re-evaluation/retry; unexplained state stops without pruning or
overwriting. Git and local files are not one transaction. Bookkeeping can fail
after the ref advances, so a red job does not imply rollback; inspect both states.

Retention keeps the latest promoted run for each of the **three most recent
distinct SHAs**—current plus two predecessor releases—**and every promoted run
younger than 24 hours**, plus active locks and unresolved intent. Same-SHA retries
do not consume predecessor slots. Unprotected directories must also be at least
24 hours old by directory mtime before deletion; unlocked failed/unpromoted runs
can then be cleaned. The test source covers count/grace/lock/intent retention and
same-SHA retry behavior; these tests do not prove live root visibility, storage
capacity, or production promotion.

The workflow calls lock-aware `prune` after successful preparation even when
promotion is off; promotion also prunes after durable finalization. **Do not add a
standalone pruning timer or age-only tmpfiles cleanup.** During cache-only use,
the last good prepared run is unpromoted, so promotion history does not protect it
permanently. A later prune may remove it once it is old and unlocked; without a
later successful prepare or separately authorized maintenance, eligible runs can
remain longer. A failed prepare does not invoke the workflow's subsequent prune.
Reconfirm that the chosen run's roots still exist before scheduling client copies.

**Three releases plus 24 hours is a retention rule, not a disk budget.**
[`modules/nix/settings.nix`](../modules/nix/settings.nix) sets `keep-outputs = true`,
which can retain more than runtime closures. Existing Link GC thresholds remain
10–40 GiB; they cannot reclaim rooted data or guarantee space for the next build.
Before approving recurring preparation, measure closure sizes, actual free space,
and peak headroom during a representative three-host run, then confirm that
post-prepare pruning leaves room for another run. No such measurement is supplied.
Stop new preparation on inadequate headroom; do not evict protected releases,
move registered roots, discard current roots before replacement, or wipe the
store to make a build pass.

## Approval-gated rollout

**Stop at any failed gate.** The owner authorizes each live stage. Repository
work is not permission to provision secrets, build real systems, deploy, alter
production refs, or probe services. Keep `pullOnlyHosts = [ ]`, promotion off, and
Colmena as the deployment path throughout this rollout.

### 1. Reconcile source and verify runner enrollment

- Review the ncro pin and all four hosts' effective settings against the
  [substitution policy](#ordinary-substitution). Check that accepting the flake
  adds no URLs, public keys remain trusted, hosted CI stays independent, and the
  packaged helper targets the isolated HTTPS store. Review the disabled and
  strict-client variants, missing-prerequisite failures, ACME resolver, runner
  budgets, and helper-check gating. Use synthetic public material only in
  fixtures. Offline checks do not prove TLS, signatures, or daemon roots.
- Before **any cache CI use**, the owner verifies actual `tunnel/infra`-only native
  runner enrollment and trusted workflow contributors in Forgejo. The
  2026-11-13 repair set the existing runner to `tunnel/infra`; re-check live
  enrollment before enabling cache CI. An unknown or global scope is a stop
  condition.
- Fixer owns source wiring and regeneration; Validator owns scoped checks,
  including documentation formatting/links. Stage new source files before
  Git-backed evaluation/regeneration. `nix run .#generate-files` rewrites
  `files.file` outputs such as the README and workflows. Pre-commit runs the
  writer too. Review the entire generated diff; never hand-edit outputs.

### 2. Verify prerequisites and roll out Link first

- Confirm the existing encrypted `nix-cache/link.age` and public key with the
  secrets maintainer. Do not rotate keys for the router migration. If material
  is missing, stop for separately approved private provisioning. After any
  reviewed private change is pushed, update only `secrets` in infra
  (`just update-pins secrets`) and verify its locked revision. Do not print
  private bytes, track plaintext keys, or put the signer in CI secrets/environment.
- Verify the existing ACME credential, public DNS challenge authority, and
  public-resolver reachability without exposing credentials. DNS-01 does not
  require opening port 80 or publishing a public cache A record.
- With separate deployment approval, use the established single-host procedure
  for **Link only**. Leave all three clients unchanged. Coordinate any push to
  `main`: preparation can run even with promotion off, and the new helper needs
  the `/harmonia/` route before its first run.
- Verify loopback-only backends, Link's two daemon URLs, service isolation,
  signing-key agreement, TLS chain and hostname, and exact firewall/nginx ACLs.
  Check the expected Host with and without `:5050`; reject other hosts, writes,
  unexpected queries, log paths, and unauthorized LAN and WireGuard sources.
- Distinguish a Link-local hit from a public-only path on the aggregate route.
  Verify the latter cannot satisfy a missing Harmonia path through `/harmonia/`.
  Check metadata **and NARs**, including relative URLs under the prefix and old
  cached URLs at the root. Test missing/invalid signer isolation only in an
  approved failure test without disrupting unrelated nginx sites. Never bypass
  TLS or widen the ACL to make a probe pass.

### 3. Prove real three-host preparation and storage headroom

Separately authorize an enabled default-branch CI run for the approved SHA/lock.
Require completed gating checks, including `link-prebuild` and its exact realized
output evidence. The run must build/root **all three actual host toplevels**, not
only a package subset, then verify complete remote closure equality, trusted
signatures, and NAR contents. Cache-info success, a `Sig` grep, or a warm local
store is not sufficient.

Prove the indirect roots are visible to the daemon **before and after an
authorized runner restart**, outside workspace cleanup. Record measured disk
headroom for the three-host preparation and the next run, considering
`keep-outputs`; the retention count is not a capacity estimate. Inspect
lock-aware prune behavior without deleting protected roots. Keep promotion off:
this stage neither creates nor advances `deploy`.

### 4. Cold-copy one client, then all three, without activation

Start with **`impa`**. Use an approved prepared manifest's immutable SHA, lock
digest, and exact host output; no deployment ref is needed. Verify that run's
roots still exist and that the chosen output is initially absent on the client.
Do not delete current or rollback objects to manufacture a cold test.

Link-only activation does not install the client hostname mapping or signing
trust. Before a copy, separately approve and establish scoped client resolution
and trusted-key configuration using the already-installed Nix; do not activate a
new NixOS generation or select `pullOnlyHosts` merely to set up this proof. If the
operator cannot establish that prerequisite without a client activation, stop
and return the missing setup to Fixer. Verify `ip -4 route get 192.168.6.6` and the
observed source/return path to TCP/5050 against the exact ACL—not a guessed NAT
address.

Confirm the client can read `/nix-cache-info` but not `/harmonia/nix-cache-info`.
Use the [explicit-output payload below](#copy-only-payload-for-an-authorized-proof).
It writes to the client's store, but must not build, switch profiles, or activate
a system. A cold copy tests the aggregate route, **not** Link-only signing or the
client's default priority order. Retain the separate stage 3 proof. In approved
disposable fixtures, a dependency absent from all routed sources, an unsigned
input-addressed object, an untrusted signature, TLS failure, or unavailable Link
must stop the copy without build fallback or activation. Never damage the live
cache to create a negative test.

Only after `impa` passes, repeat for **`iot`**, then **`marin`**, using each host's
recorded output and observed route. A single-host pass is not proof of all three
network paths. **Keep Colmena for actual deployments.**

### 5. Stop here

Do **not** enable strict clients, Comin, or `LINK_PREBUILD_PROMOTION` after a
successful cache proof. A later, separately authorized pass must design and test
the exact-output copy/root/activation adapter and its recovery, review Git actor
and branch protections, and only then consider per-host strict policy and
promotion. Cached objects and successful copies are not activation evidence.

For the cache-first rollout, retain the approved SHA/lock digest, real public-key
identity, runner-scope evidence, ready manifest/check output, per-host paths,
remote verification, daemon-root/restart observations, disk measurements, and
per-client route/ACL/cold-copy/negative results. Record failed gates too; review
reports for private contents. Old/candidate/observed `deploy` refs are evidence
for the later promotion pass, not a prerequisite here.

For authorized Linux Nix validation or long-running work, the background
validator follows the inherited `agent-run-long` procedure; use fresh
`direnv exec .` when a development shell is needed. For a separately approved
local system build, use the established wrapped, raw-output NH host-build form
(`--no-nom --log-format raw -L`), not raw `nix build` or `nixos-rebuild`. This does
not change the helper's explicit CI builds or authorize a target-local rebuild.
If execution/delegation is unavailable, report that limitation.

## Future client no-build contract

**A cached NixOS toplevel does not make an ordinary target-side NH rebuild a
pull-only update.** The pinned-source review supplied for this reconciliation
identifies `preferLocalBuild = true` and `allowSubstitutes = false` on the upstream
[NixOS toplevel](https://github.com/NixOS/nixpkgs/blob/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/nixos/modules/system/activation/top-level.nix).
With the output absent locally, the normal derivation build path is therefore
not a cache-copy contract. The reviewed **Nix 2.35.3** native local-build path
rejects local builds at `max-jobs = 0`; do not repeat the generic claim that
`preferLocalBuild` bypasses that limit. These are pinned-source findings, **not a
runtime NH/client proof**, nor a blanket guarantee about every Nix execution
path. Recheck the selected Nix package and upstream behavior when the lock changes.

Cache enablement alone does not set those strict job/fallback values. The optional
`pullOnlyHosts` policy applies them per host, with no distributed builders and
the same two substituters. Leave it empty until the adapter below is approved
and tested. The no-build contract comes from **evaluation with IFD disabled followed
by copying an explicit output**, not from passing a flake installable to a build
command with different settings.

For a future pull/Comin adapter, the required sequence is:

1. Resolve `deploy` once to an immutable SHA and use an authenticated, clean
   checkout at exactly that SHA. Match both Tack pin files to the prepared
   `lockDigest`; do not run a pin update on the client. Evaluate the selected
   host's system output with IFD disabled and native lock updates forbidden;
   reject evaluation failure.
2. Require the evaluated path to match the prepared release. It must be an
   explicit `/nix/store/...-nixos-system-...` **output**, not `.drv` or a flake
   installable. Copy its complete closure from the HTTPS cache; never call a
   build/realise fallback to fill gaps.
3. Only after the entire copy succeeds, establish and verify a daemon-visible
   pending GC root. Keep the current system rooted while preparing its successor.
   Client pending-root ownership and activation are not implemented by this pass.
4. Activate only through the later approved adapter. Missing/unsigned paths,
   wrong keys, TLS failures, or unavailable Link must leave the current system
   active. Already-running services do not depend on the next cache fetch.

### Copy-only payload for an authorized proof

For rollout stage 4, use the prepared manifest's immutable SHA directly; do not
create `deploy` just to test the cache. On the approved client, prerequisites are
an authenticated clean checkout at that SHA/lock, installed Nix, verified hostname
resolution/route, the real signing public key trusted by the destination daemon,
and signature/TLS checking enabled. Use installed tools rather than loading a dev
shell that might itself build. This `impa` evaluation payload must match its
manifest entry; use the corresponding host attribute on `iot` or `marin`:

```fish
nix eval --no-update-lock-file --no-write-lock-file \
  --option allow-import-from-derivation false --raw \
  .#nixosConfigurations.impa.config.system.build.toplevel.outPath
```

After matching the output to the ready manifest, copy from the **client-facing
root**, not the manifest's Link-only `cache` URL. This explicitly selects the
source; it is not an ordinary priority-based substitution:

```fish
set toplevel /nix/store/REPLACE_WITH_VERIFIED_SYSTEM_OUTPUT
nix copy --from https://nix-cache.nyc.finnrut.is:5050 --to daemon "$toplevel"
```

Replace the placeholder with the verified non-`.drv` system output. This copies
its closure into the target store; it does **not** create a system generation,
establish the future pending root, or activate anything. Require
`require-sigs = true` and `ssl-verify = true`. Do not use `--no-check-sigs`, disable
TLS, substitute a flake installable, or fall back to `nh`/`nix build` if it fails.
Failure may leave partially copied store objects but must not change the running
system. A successful copy into an already-warm store proves no transfer; use the
cold proof and negative cases from stage 4. No such live proof has been supplied.

## Recovery and rollback

During cache-only rollout, **leave promotion off and keep using Colmena**. Stop
new preparation/copy attempts at a failed gate; preserve current and rollback
roots. Link downtime blocks new Link-dependent uncached work, not running
services or the existence of public caches. Do not switch a target to local
rebuilds or weaken signature/TLS checks just to finish a cache proof.

If promotion was enabled in a later authorized pass, **disable it first**,
preserve the current ref, manifests, roots, and unresolved intent, and reconcile
ambiguous push outcomes before retrying. Do not manually delete intent to force
progress or prune to recover disk space. Fix the cause and use the guarded helper
only after review; a red job does not establish the remote ref. A reviewed revert
on the default branch followed by fresh preparation/forward promotion is
preferred to rewinding `deploy`. Emergency ref rewind is separate authorized
break-glass work, not a normal helper operation.

For a planned shutdown, inventory which client settings were actually activated.
If a later rollout selected strict clients, remove them from `pullOnlyHosts` and
restore their approved build/fallback policy one host at a time before disabling
the cache. Remove client endpoint/trust configuration only after pending copies
are resolved; do not strand clients at `max-jobs = 0` or remove a key still needed
for a pending closure. Preserve current and rollback roots. Endpoint shutdown
need not delete store contents or restore the withdrawn reverse-trust design.

Signer compromise requires stopping publication/promotion and revoking affected
client trust under an incident plan. Removing a key does not repair a compromised
Link or prove previously signed outputs safe. Keep Fly retired throughout;
rollback does not restore dead Fly consumers or authorize provider/credential
deletion.
