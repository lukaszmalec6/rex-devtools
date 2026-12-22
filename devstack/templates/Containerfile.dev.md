# Containerfile.dev: when and how

## When
Write `.devstack/Containerfile.dev` only if the repo `Dockerfile` cannot build locally.

| Cause | Example |
|---|---|
| Build secret missing | `--mount=type=secret,id=private_repo_token` |
| Stage needs a private clone or long build | Rust tool, fork clone |
| Base image not reachable | registry needs login |

If the repo `Dockerfile` builds as is, point `build.dockerfile` at it. Write no Containerfile.dev.

## How
1. Copy the repo `Dockerfile` to `.devstack/Containerfile.dev`.
2. Remove the stages and `COPY --from` lines that need the secret.
3. Turn off the features that used them (env flag, e.g. `<FEATURE>_ENABLED=false`).
4. Keep base image, dependency layer, and `CMD` the same as the repo file.
5. Add a header comment: what was removed, why, and the build command.
6. Set in compose.yaml: `build.context: ../<api-repo>`, `build.dockerfile: ../.devstack/Containerfile.dev`.
7. Test: `cd .devstack && podman compose build migrate`.

Build context = the repo folder. `dockerfile` path is relative to the context.
Never write secrets into the file. Never edit the repo `Dockerfile`.
