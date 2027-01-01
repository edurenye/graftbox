#!/usr/bin/env bash
# Disposable acceptance test against a real t3code-docker image. It uses its own
# Compose project, publishes no host ports and removes only what it created.
#
#   tests/e2e.sh [IMAGE]
set -euo pipefail

IMAGE="${1:-dizys/t3code-docker:0.32.4}"
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="graftbox-e2e-$$"
SCRATCH="$(mktemp -d)"

# The parts of t3code-docker's compose.yaml that matter here.
cat >"$SCRATCH/compose.yaml" <<YAML
services:
  t3code:
    image: $IMAGE
    volumes:
      - t3-home:/home/t3
      - ./workspace:/workspace
    environment:
      PUID: "1201"
      PGID: "1202"
      T3_PREINSTALL: none
    networks: [default, proxy]
volumes:
  t3-home:
networks:
  proxy:
YAML
cp "$ROOT/tests/compose.sidecar.yaml" "$SCRATCH/compose.docker.yaml"

# Collect deleted checkouts at once, instead of after a day.
export PGID=1202 GRAFTBOX_DIR="$ROOT" GRAFTBOX_GC_MINUTES=0
unset COMPOSE_PROFILES COMPOSE_FILE
compose() {
  docker compose --env-file /dev/null --project-directory "$SCRATCH" -p "$PROJECT" \
    -f "$SCRATCH/compose.yaml" -f "$SCRATCH/compose.docker.yaml" -f "$ROOT/compose.graftbox.yaml" "$@"
}
# A login shell, as T3 Code's terminals and agents get.
agent() { compose exec -T -u t3 t3code bash -lceu "$1"; }

# Enough to tell where a packet stopped.
  if [ "$result" -ne 0 ]; then compose logs --tail 60 >&2; fi
  set +e
  echo '--- versions'; docker version --format 'host engine {{.Server.Version}}'; uname -r
  echo '--- host bridge filtering'; cat /proc/sys/net/bridge/bridge-nf-call-iptables
  echo '--- services'; compose ps -a
  echo '--- keeper'; compose logs --tail 20 graftbox-keeper
  echo '--- t3code routes'; compose exec -T t3code sh -c 'ip route; getent hosts docker'
  echo '--- sidecar'
  compose exec -T docker sh -c 'ip -o addr; ip route; cat /proc/sys/net/ipv4/ip_forward
    iptables -vnL FORWARD; iptables -vnL DOCKER-USER; iptables -vnL DOCKER-FORWARD; iptables -vnL DOCKER
    iptables -t raw -vnL PREROUTING; iptables -t nat -vnL POSTROUTING
    docker ps -a --format "{{.Names}} {{.Status}}"'
  # Answers here but not in t3code mean the hop between t3code and the sidecar is at fault.
  echo '--- environments, asked from the sidecar'
  # shellcheck disable=SC2016 # expands in the sidecar
  compose exec -T docker sh -c 'for ip in 10.213.0.10 10.213.0.11; do echo "$ip: $(wget -qO- -T 3 http://$ip:8080 2>&1)"; done'
}

cleanup() {
  local result=$?
  if [ "$result" -ne 0 ]; then compose logs --tail 60 >&2; fi
  compose down -v --timeout 45 >/dev/null 2>&1 || true
  docker run --rm -v "$SCRATCH:/scratch" --entrypoint /bin/rm "$IMAGE" -rf /scratch/workspace >/dev/null 2>&1 || true
  rm -rf "$SCRATCH"
  return "$result"
}
trap cleanup EXIT

passed() { printf '  PASS %s\n' "$1"; }
fail() { printf '  FAIL %s\n' "$1" >&2; exit 1; }
eventually() {
  local attempt
  for attempt in $(seq 1 60); do
    if agent "$1" >/dev/null 2>&1; then return 0; fi
    sleep 2
  done
  echo "  FAIL timed out after $attempt attempts: $1" >&2
  agent "$1"
}

compose up -d --no-build >/dev/null
eventually 'docker -H unix:///var/run/docker.sock info'

# One repository with a fixed container name and port, checked out twice.
agent 'cd /workspace
  git init -q -b main app
  cd app
  git config user.email e2e@example.invalid
  git config user.name e2e
  cat > compose.yaml <<YAML
services:
  web:
    image: nginx:alpine
    container_name: web
    ports: ["8080:80"]
    volumes: ["./site:/usr/share/nginx/html:ro"]
YAML
  mkdir site
  echo main > site/index.html
  git add -A
  git commit -qm init
  mkdir -p ~/.t3/worktrees/app
  git worktree add -q -b feature ~/.t3/worktrees/app/feature-1
  echo feature > ~/.t3/worktrees/app/feature-1/site/index.html'

MAIN=/workspace/app
TREE=/home/t3/.t3/worktrees/app/feature-1

agent "cd $MAIN && docker compose up -d"
agent "cd $TREE && docker compose up -d"
passed 'two checkouts run the same container name and port'

main_ip="$(agent "cd $MAIN && graftbox host")"
tree_ip="$(agent "cd $TREE/site && graftbox host")"
[ "$main_ip" != "$tree_ip" ] || fail 'both checkouts share an address'
eventually "[ \"\$(curl -fsS --max-time 3 http://$main_ip:8080)\" = main ]"
eventually "[ \"\$(curl -fsS --max-time 3 http://$tree_ip:8080)\" = feature ]"
passed 'each is reachable from T3 Code and serves its own files'

# Daemons hand out the same private ranges, so a network inside an environment
# can cover t3code's own. Replies must still find their way back.
for subnet in $(agent "ip -4 route | awk '\$1 ~ /\\// && \$1 != \"10.213.0.0/24\" { print \$1 }'"); do
  # It may already have a network on that range, which is the same situation.
  agent "cd $MAIN && { docker network create --subnet $subnet clash-\$(echo $subnet | tr ./ --) 2>/dev/null ||
    docker network inspect -f '{{range .IPAM.Config}}{{println .Subnet}}{{end}}' \$(docker network ls -q) | grep -qx $subnet; }" >/dev/null
done
eventually "[ \"\$(curl -fsS --max-time 3 http://$main_ip:8080)\" = main ]"
passed 'a network inside an environment may overlap t3code'"'"'s own'

agent "cd $MAIN && [ \"\$(docker ps --format '{{.Names}}')\" = web ]
  cd /tmp && [ -z \"\$(docker ps --format '{{.Names}}' | grep -x web)\" ]"
passed 'the directory picks the daemon; elsewhere it is the shared one'

agent "cd $TREE && docker run --rm --user \"\$(id -u):\$(id -g)\" -v \"\$PWD:/data\" alpine:3 touch /data/made
  [ \"\$(stat -c %u:%g made)\" = 1201:1202 ]" >/dev/null
passed 'bind mounts keep the ownership'

agent "cd $TREE && graftbox exec -- sh -c '
  [ \"\$T3_ENV_HOST\" = $tree_ip ]
  [ \"\$TESTCONTAINERS_HOST_OVERRIDE\" = $tree_ip ]
  sock=\${DOCKER_HOST#unix://}
  docker run --rm -v \"\$sock:\$sock\" alpine:3 test -S \"\$sock\"'" >/dev/null
passed 'exec sets the endpoint, and its socket can be mounted'

[ "$(compose exec -T t3code bash -ceu "cd $MAIN && docker ps --format '{{.Names}}'")" = web ] || fail 'root did not reach the environment'
passed 'a root shell is stepped down to t3'

for service in t3code docker; do
  compose restart "$service" >/dev/null 2>&1
  eventually "cd $MAIN && docker start web >/dev/null && [ \"\$(curl -fsS --max-time 3 http://$main_ip:8080)\" = main ]"
  eventually "cd $TREE && docker start web >/dev/null && [ \"\$(curl -fsS --max-time 3 http://$tree_ip:8080)\" = feature ]"
  passed "same addresses after restarting $service"
done

agent 'docker -H unix:///run/t3-docker/docker.sock logs graftbox-mirror 2>&1 | grep -q library/nginx'
passed 'environments pull through the shared cache'

state() { agent "graftbox status | awk -v path=$1 '\$NF == path { print \$2 }'"; }

agent "cd $TREE && graftbox stop"
[ "$(state $TREE)" = stopped ] || fail 'stop did not stop'
agent "cd $TREE && docker start web >/dev/null"
[ "$(state $TREE)" = running ] || fail 'a docker command did not start it again'
passed 'stop keeps the data; the next command starts it again'

agent "cd $TREE && (graftbox exec -- sleep 20 >/dev/null 2>&1 &) && sleep 3 && graftbox stop 2>/dev/null"
[ "$(state $TREE)" = busy ] || fail 'a busy environment was stopped'
if agent "cd $MAIN && graftbox stop && GRAFTBOX_MAX_ENVS=1 GRAFTBOX_EVICT_AFTER_MINUTES=0 graftbox up" >/dev/null 2>&1; then
  fail 'the cap was exceeded while the only slot was busy'
fi
sleep 20
passed 'a busy environment is neither stopped nor evicted'

agent "cd $MAIN && GRAFTBOX_MAX_ENVS=1 GRAFTBOX_EVICT_AFTER_MINUTES=0 graftbox up" >/dev/null 2>&1
[ "$(state $TREE)" = stopped ] || fail 'the idle one was not evicted'
[ "$(state $MAIN)" = running ] || fail 'the new one is not running'
passed 'at the cap, the idle environment makes room'

agent 'graftbox status --size' | grep -E '[0-9](k|M|G)B' >/dev/null || fail 'no size'
passed 'status shows disk use'

agent 'touch -d "1 day ago" ~/.local/state/graftbox/*/used'
eventually "sleep 15; [ \"\$(graftbox status | awk -v path=$MAIN '\$NF == path { print \$2 }')\" = stopped ]"
passed 'the keeper stops idle environments'

agent "cd $MAIN && git worktree remove --force $TREE"
eventually "sleep 15; ! graftbox status | grep -q feature-1"
# shellcheck disable=SC2016 # expands in the container
agent '[ "$(docker -H unix:///run/t3-docker/docker.sock volume ls -q --filter label=graftbox.id | wc -l)" = 1 ]
  [ "$(ls /run/t3-docker/envs | wc -l)" = 1 ]'
passed 'the keeper removes the environment of a deleted worktree'

agent "cd $MAIN && graftbox rm && [ \"\$(graftbox status | wc -l)\" = 1 ]"
passed 'rm removes an environment'

# The turn-off commands from the README.
sed -n "/<<'SCRIPT'$/,/^SCRIPT$/p" "$ROOT/README.md" | sed '1d;$d' >"$SCRATCH/off.sh"
[ -s "$SCRATCH/off.sh" ] || fail 'no turn-off commands in the README'
compose exec -T docker sh -eu <"$SCRATCH/off.sh" >/dev/null
[ -z "$(compose exec -T docker sh -c 'docker ps -aq; docker volume ls -q --filter name=graftbox; docker network ls -q --filter name=graftbox')" ] ||
  fail 'the turn-off commands left something behind'
passed 'the turn-off commands remove everything graftbox made'

printf '\ngraftbox acceptance passed.\n'
