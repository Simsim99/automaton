#!/bin/bash
# scripts/chaos.sh — break the stack on purpose, watch it heal (R7).
# Green before, green after: that's the whole test.

set -eu
trap 'echo "chaos: FAIL — the stack did not come back green"' ERR

cd "$(dirname "$0")/.."     # run from the repo root, wherever we were called from

# 1. green before — no point breaking an already-broken stack
make check

# 2. the universe picks the victim — chaos doesn't take requests
victim=$(shuf -n 1 -e db backend nginx)
echo "chaos: the universe picks: $victim"

# 3. Find the container and its main process on the host then kill PID1.

container_id=$(docker compose ps -q "$victim")
host_pid=$(docker inspect --format '{{.State.Pid}}' "$container_id")

echo "chaos: killing $victim main process (host PID $host_pid)"
kill -9 "$host_pid"
# 4. patience — up to 90s for the restart policy and the healthchecks
#    (-aq: a restarting container is not a running one; plain -q can miss it)
printf 'chaos: waiting for %s ' "$victim"
i=0
until [ "$(docker inspect --format '{{.State.Health.Status}}' "$(docker compose ps -aq "$victim")")" = "healthy" ]; do
  i=$((i+1))
  if [ "$i" -gt 45 ]; then
    echo; echo "chaos: $victim never came back healthy within 90s" >&2
    exit 1
  fi
  sleep 2
  printf .
done
echo ' healthy'

# 5. the receipt — the policy fired on THIS container, not a replacement
docker inspect --format 'chaos: RestartCount={{.RestartCount}} Policy={{.HostConfig.RestartPolicy.Name}}' "$(docker compose ps -aq "$victim")"


# 6. Green after — wait until the entire application works again.
printf 'chaos: waiting for the full application '

i=0
until make check >/dev/null 2>&1; do
    i=$((i+1))

    if [ "$i" -gt 45 ]; then
        echo
        echo "chaos: application never came back green within 90s" >&2

        # Run once more without hiding output to show the failure.
        make check || true
        exit 1
    fi

    sleep 2
    printf .
done

echo ' green'

echo "chaos: OK — broke $victim, healed, green before and after"