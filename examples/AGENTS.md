## Docker in this machine

Each Git checkout has its own Docker daemon (graftbox). `docker` and
`docker compose` pick it from the current directory, so run them inside the
checkout. Fixed container names and ports are fine.

- Published ports are **not** on `localhost` or `docker`. Reach them at
  `$(graftbox host):<port>`. Publish with `-p 5432:5432`, not `127.0.0.1:…`.
- Run tools that talk to Docker without the `docker` command (Testcontainers,
  `act`) as `graftbox exec -- <command>`.
- A server started outside Docker must listen on a port from this checkout's
  block: `PORT=$(graftbox ports)`, then up to nine above it.
- Bind mounts work from `/workspace` and `/home/t3` only, not `/tmp`.
