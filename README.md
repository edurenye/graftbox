# graftbox

Isolated Docker environments for every Git repository and worktree, so parallel
coding agents can run CI without port or container conflicts.

graftbox is a Compose overlay for
[t3code-docker](https://github.com/dizys/t3code-docker) with its Docker sidecar.
It needs no fork and no custom image. Each checkout gets its own Docker daemon,
nested in the sidecar, so two worktrees can run the same Compose file, with the
same container names and ports, at the same time.

> [!WARNING]
> **This is not a security boundary.** The environments are privileged
> containers, agents control them, and they can reach each other. Read
> t3code-docker's
> [Docker security notes](https://github.com/dizys/t3code-docker/blob/main/docs/docker.md#security).

## Requirements

- t3code-docker with `compose.docker.yaml` (tested with `0.32.4`)
- Docker Engine 28 or newer in the sidecar (the default `docker:29-dind` is)

## Install

In the folder that holds `compose.yaml`:

```sh
git clone https://github.com/edurenye/graftbox.git
echo 'COMPOSE_FILE=compose.yaml:compose.docker.yaml:graftbox/compose.graftbox.yaml' >> .env
docker compose up -d
```

If `.env` already sets `COMPOSE_FILE`, edit that line instead.

To update, run `git -C graftbox pull && docker compose up -d --force-recreate`.

> [!IMPORTANT]
> If your workspace is not `./workspace`, set `T3_WORKSPACE_HOST` in `.env`
> rather than editing `compose.yaml` alone. graftbox mounts the same variable to
> see which checkouts still exist, and removes the environments of missing ones.

## Use

Run `docker` inside a checkout, as usual. The first command starts that
checkout's environment.

```sh
cd /workspace/app
docker compose up -d
curl "http://$(graftbox host):8080"
```

| Command | Does |
|---|---|
| `graftbox up` | Start this checkout's environment |
| `graftbox exec -- CMD` | Run CMD against it |
| `graftbox host` | Print its IP address |
| `graftbox ports` | Print the first of its 10 reserved ports |
| `graftbox status [--size]` | List environments |
| `graftbox stop [--force] [PATH\|ID]` | Stop it, keeping its data |
| `graftbox rm [PATH\|ID]` | Delete it and its data |
| `graftbox gc` | Delete environments whose checkout is gone |

**A checkout** is a Git repository or worktree under `/workspace` or
`/home/t3`. Submodules belong to their superproject, and a T3 thread with
several repositories is one checkout. Elsewhere, `docker` uses the sidecar's
own daemon, as before.

Environments see requests from T3 Code as coming from the sidecar, not from T3
Code's own address. This lets a Compose network inside an environment use the
same IP range as your T3 Code network without cutting it off.

## With T3 Code

- [`examples/t3.json`](examples/t3.json) starts the environment when a worktree
  is created and stops it when the thread settles. Add the actions under
  **Settings → Projects → Actions**. T3 runs one setup and one settle action, so
  join `graftbox up` with yours: `graftbox up && pnpm install`.
- Add [`examples/AGENTS.md`](examples/AGENTS.md) to your agents' global
  instructions. Without it they tend to try `localhost`.

## Lifecycle

- At most 3 environments run at once. Starting another stops the one idle
  longest, if it has been idle for 10 minutes.
- An environment with no `docker` command for 4 hours is stopped, **even if
  detached containers are still running in it**.
- A command that is still running keeps its environment from being stopped.
- A deleted checkout's environment, with its images and volumes, is removed
  after 24 hours.

Stopping keeps everything. The next command starts the environment again, and
containers with a restart policy come back with it.

## Settings

Set these in `.env`, then run `docker compose up -d`.

| Variable | Default | |
|---|---|---|
| `GRAFTBOX_MAX_ENVS` | `3` | Environments running at once |
| `GRAFTBOX_IDLE_MINUTES` | `240` | Idle stop; `0` turns it off |
| `GRAFTBOX_EVICT_AFTER_MINUTES` | `10` | Idle time before making room |
| `GRAFTBOX_GC_MINUTES` | `1440` | Grace period for deleted checkouts |
| `GRAFTBOX_MIRROR` | `1` | Shared Docker Hub cache; `0` turns it off |
| `GRAFTBOX_SUBNET` | `10.213.0.0/24` | A `/24` unused on your network |
| `GRAFTBOX_IMAGE` | the sidecar's image | Image for the environments |
| `GRAFTBOX_DIR` | `./graftbox` | Where this repository is |

## Limits

- Tools that skip the `docker` command (Testcontainers libraries, `act`) use
  the shared daemon unless run with `graftbox exec --`.
- The daemon follows the current directory, not `compose -f` or
  `--project-directory`.
- T3's Ports page and `t3-expose` do not see ports inside environments.
- Each environment has its own images and build cache. The shared cache saves
  downloads, not disk. Check usage with `graftbox status --size`.
- Servers run outside Docker only avoid each other if they use `graftbox ports`.

## Turn it off

First remove what graftbox made. **This deletes every environment's images and
volumes.**

```sh
docker compose exec -T docker sh <<'SCRIPT'
docker ps -aq --filter label=graftbox.id --filter status=running | xargs -r docker stop
docker ps -aq --filter label=graftbox.id | xargs -r docker rm
docker rm -f graftbox-mirror graftbox-nat 2>/dev/null || true
docker volume ls -q --filter name=graftbox | xargs -r docker volume rm
docker network rm graftbox
SCRIPT
```

Then take `graftbox/compose.graftbox.yaml` out of `COMPOSE_FILE` and run
`docker compose up -d --remove-orphans`.

## Develop

```sh
tests/unit.sh                  # no Docker daemon needed
tests/e2e.sh [t3code image]    # disposable stack; needs privileged containers
```

## License

MIT. `tests/compose.sidecar.yaml` is copied from t3code-docker, also MIT.
