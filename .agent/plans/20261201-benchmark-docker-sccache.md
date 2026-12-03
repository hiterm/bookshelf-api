# Benchmark sccache for Docker CI

This ExecPlan is a living document. Update Progress, Surprises & Discoveries, Decision Log, and Outcomes & Retrospective as the experiment proceeds.


## Purpose / Big Picture

Measure whether the GitHub Actions backend in sccache 0.20.0 can replace the transfer of compiled Cargo artifacts for the Docker image CI job. The benchmark reports linked job durations and preserves the image health and TLS checks.


## Progress

- [x] Inspect the current Docker image build and cache scopes.
- [x] Implement the experimental workflow and validate its syntax, Dockerfile, and summary calculation.
- [x] Run the full benchmark on GitHub Actions and record its results.
- [x] Apply the adoption criteria. Keep the regular CI cache.


## Surprises & Discoveries

The build action needs a path context to see a source edit made on the runner. A warm unchanged-source build may skip Cargo entirely because BuildKit can reuse the build layer. The altered-source samples must therefore show a Cargo elapsed time in their build logs. Local Docker could not resolve github.com while fetching the sccache archive. On the host, the published SHA-256 matched and the extracted binary for the first run reported version 0.20.1. GitHub Actions run 46566505306 passed the cold health and TLS checks in both modes. Its sccache job had 1,119 cache misses and 1,119 write errors. OpenDAL selects v1 without the runner’s ACTIONS_CACHE_SERVICE_V2 flag, which was absent in the Docker build. The next run explicitly selects v2.


## Decision Log

Upstream PR 3067 reverted the entire retry layer in sccache 0.20.1. Use 0.20.0, the release with PR 2911, and skip its optional storage probe to avoid the startup timeout from that layer. Keep raw sccache error logs inside the Docker build and print only aggregate classifications.

The experiment serializes cache writers and starts fresh runners between samples. It uses separate cache namespaces for each workflow run attempt. The sccache job reuses the registry-only archive across source edits. The baseline continues saving a new compiled-target archive for each changed source, matching regular CI's per-commit key.


## Outcomes & Retrospective

[GitHub Actions run 46568134213](https://github.com/hiterm/bookshelf-api/actions/runs/46568134213) passed the health and TLS checks in all ten builds. The times below are measured from the first to the last line in each job log and rounded to seconds.

| Sample | Existing job (s) | sccache job (s) | Existing Cargo (s) | sccache Cargo (s) |
| --- | ---: | ---: | ---: | ---: |
| Cold | 345 | 495 | 198 | 417 |
| Same source, warm | 82 | 89 | — | — |
| Source change 1 | 179 | 223 | 52 | 146 |
| Source change 2 | 219 | 221 | 63 | 151 |
| Source change 3 | 223 | 223 | 62 | 146 |

The median source-change job took 219 seconds with the existing cache and 223 seconds with sccache, an increase of 1.8%. The corresponding Cargo medians were 62 and 146 seconds. BuildKit reused the Cargo build layer in both same-source warm jobs. All three sccache source-change samples reported 99.75% Rust hits, zero read/write errors, and zero rate-limit log entries. The cold sccache sample recorded 108 rate-limit log entries and zero final write errors.

The candidate missed the 10% improvement threshold. Retain the existing target cache and cache-dance configuration in regular CI.


## Context and Orientation

The production image and the TLS check image share the build stage in Dockerfile. The ordinary test image job in .github/workflows/ci.yml imports the Cargo registry and target directory using cache-dance. The experiment uses .github/workflows/sccache-benchmark.yml to schedule five pairs and .github/workflows/sccache-benchmark-build.yml to build and check each image. BuildKit mounts the GitHub Actions cache credentials for its build command. The release Dockerfile and ordinary workflows do not enable the experiment.


## Steps and Validation

From the repository root run actionlint and docker buildx build --check . for workflow and Dockerfile validation. Before committing, run cargo fmt --check, cargo clippy --all-targets --locked -- -D warnings, and cargo test --locked in order. Push the experiment commit to experiment/sccache to start the five pairs. A fresh workflow run or a rerun of all jobs creates fresh namespaces.

Use the GitHub Actions summary for the end-to-end, Cargo cache restore, Docker build, and post-step times. Check the detailed logs for Cargo compile time, cache hit rates, final write errors, and any HTTP 429 responses. All three source-change samples must compile and pass the health and TLS checks. Adopt sccache for the CI image job if the median end-to-end time falls by at least 10% and the sample logs show no final write failures attributable to 429. On adoption, remove /app/target from that job's transported cache and retain the registry and Docker layer caches. Keep the benchmark results with links to the jobs. The release workflow requires its own measurement before adoption.


## Dependency update follow-up

Run a separate benchmark for reqwest 0.13.4 → 0.13.5 and Tokio 1.53.1 → 1.54.1. Both updates were in Renovate PR 307. The experiment isolates the relevant Cargo.lock entries on the same application source. The reqwest update includes the base64 version it requires. The updated baseline is the same for both cases. Each case gets its own cache namespace, populated by building the earlier lockfile, and measures its first build with the updated lockfile. Both modes restore the prior registry cache and can save newly downloaded dependencies under the updated lockfile key. Only the existing mode transfers the target cache. Retain the ordinary CI configuration while measuring these two cases.

[GitHub Actions run 46648569652](https://github.com/hiterm/bookshelf-api/actions/runs/46648569652) passed the health and TLS checks in all eight jobs. Both post-update builds in each case restored their pre-update archive. Job times are measured from the first to last log line, rounded to seconds.

| Update | Existing job (s) | sccache job (s) | Existing Cargo (s) | sccache Cargo (s) | sccache Rust hit rate |
| --- | ---: | ---: | ---: | ---: | ---: |
| reqwest 0.13.4 → 0.13.5 | 226 | 262 | 67 | 160 | 99.00% |
| Tokio 1.53.1 → 1.54.1 | 273 | 312 | 103 | 207 | 94.01% |

Both sccache post-update builds reported zero cache write errors and zero rate-limit log entries. The reqwest seed had three final write errors and 449 rate-limit log entries. The Tokio seed had zero final write errors and 112 rate-limit log entries. There was one post-update measurement per mode and dependency. Both updates favored the existing target cache.


## Empty target follow-up

Seed both modes on the same source and lockfile. Measure a second build on fresh runners with both Cargo registry caches available. Both jobs omit target restoration and use a new BuildKit cache scope, forcing Cargo to run without previously built artifacts. Only the sccache mode can use its remote compiler outputs from the seed build. Report end-to-end times, Cargo times, Rust hits and errors, and confirmation that the build and image checks ran.

[GitHub Actions run 46672973512](https://github.com/hiterm/bookshelf-api/actions/runs/46672973512) completed all four jobs. Both measured builds restored the registry archive and ran Cargo, health, and TLS checks. With an empty target, the job took 229 seconds without sccache and 212 seconds with a warm sccache, a 17-second reduction (7.4%). Cargo took 161 and 125 seconds respectively. The measured sccache build had 1,119 hits, zero misses, zero write errors, and zero rate-limit log entries. In the sccache seed build, Cargo took 394 seconds and logged 128 rate-limit entries with zero final write errors. Each measured mode ran once on identical source and lockfile.


## Fixed target follow-up

Compare a fixed target cache with and without sccache on the same source. Seed both target archives once, then edit the library, server binary, and TLS binary in sequence. Keep earlier edits in each sample and keep the lockfile fixed. Both modes restore their seed archive on every later sample and skip target extraction and saving. Only the sccache archive can accumulate new compiler outputs across the edits. The package's library and binaries are separate Rust crate targets. Report both the total including seed and the total for the three source edits.

[GitHub Actions run 47025944793](https://github.com/hiterm/bookshelf-api/actions/runs/47025944793) completed all eight jobs. Both modes restored the exact seed archive in each source-edit job. Job times are first-to-last log timestamps rounded to seconds.

| Job | Fixed target (s) | Fixed target + sccache (s) | Cargo only (s) | Cargo with sccache (s) |
| --- | ---: | ---: | ---: | ---: |
| Seed | 376 | 495 | 248 | 387 |
| Library edit | 138 | 143 | 64 | 68 |
| Server edit | 144 | 122 | 63 | 24 |
| TLS edit | 150 | 131 | 63 | 28 |
| Source edits only | 432 | 396 | 190 | 120 |
| Including seed | 808 | 891 | 438 | 507 |

The hybrid saved 36 seconds (8.3%) over the three source edits and added 83 seconds including seed. The first edit wrote one new cache entry. Each later build recorded one hit and zero misses, consistent with reuse of the edited library. No edit recorded a final write error or a rate-limit log entry. The seed logged 184 rate-limit entries and zero final write errors. This is one sequence of comment-only edits. The production configuration stays unchanged.
