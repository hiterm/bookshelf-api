# Benchmark sccache for Docker CI

This ExecPlan is a living document. Update Progress, Surprises & Discoveries, Decision Log, and Outcomes & Retrospective as the experiment proceeds.


## Purpose / Big Picture

Measure whether the GitHub Actions backend in sccache 0.20.1 can replace the transfer of compiled Cargo artifacts for the Docker image CI job. The benchmark reports linked job durations and preserves the image health and TLS checks.


## Progress

- [x] Inspect the current Docker image build and cache scopes.
- [x] Implement the experimental workflow and validate its syntax, Dockerfile, and summary calculation.
- [ ] Run the full benchmark on GitHub Actions and record its results.
- [ ] Apply the adoption criteria before changing the regular CI job.


## Surprises & Discoveries

The build action needs a path context to see a source edit made on the runner. A warm unchanged-source build may skip Cargo entirely because BuildKit can reuse the build layer. The altered-source samples must therefore show a Cargo elapsed time in their build logs. Local Docker could not resolve github.com while fetching the sccache archive. On the host, the published SHA-256 matched and the extracted binary reported version 0.20.1.


## Decision Log

The experiment serializes cache writers and starts fresh runners between samples. It uses separate cache namespaces for each workflow run attempt. The sccache job reuses the registry-only archive across source edits. The baseline continues saving a new compiled-target archive for each changed source, matching regular CI's per-commit key.


## Outcomes & Retrospective

The benchmark is implemented. GitHub Actions measurements are pending.


## Context and Orientation

The production image and the TLS check image share the build stage in Dockerfile. The ordinary test image job in .github/workflows/ci.yml imports the Cargo registry and target directory using cache-dance. The experiment uses .github/workflows/sccache-benchmark.yml to schedule five pairs and .github/workflows/sccache-benchmark-build.yml to build and check each image. BuildKit mounts the GitHub Actions cache credentials for its build command. The release Dockerfile and ordinary workflows do not enable the experiment.


## Steps and Validation

From the repository root run actionlint and docker buildx build --check . for workflow and Dockerfile validation. Before committing, run cargo fmt --check, cargo clippy --all-targets --locked -- -D warnings, and cargo test --locked in order. Push the experiment commit to experiment/sccache to start the five pairs. A fresh workflow run or a rerun of all jobs creates fresh namespaces.

Use the GitHub Actions summary for the end-to-end, Cargo cache restore, Docker build, and post-step times. Check the detailed logs for Cargo compile time, cache hit rates, final write errors, and any HTTP 429 responses. All three source-change samples must compile and pass the health and TLS checks. Adopt sccache for the CI image job if the median end-to-end time falls by at least 10% and the sample logs show no final write failures attributable to 429. On adoption, remove /app/target from that job's transported cache and retain the registry and Docker layer caches. Keep the benchmark results with links to the jobs. The release workflow requires its own measurement before adoption.
