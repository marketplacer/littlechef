#!/usr/bin/env bash
# End-to-end test: runs `fix` from a "laptop" container against a node that
# can only be reached through a bastion, with real Chef 13.12.14 on the node.
#
#   laptop --(public net)--> bastion --(private net)--> target
#
# The target's gateway comes from `ssh_gateway` in its node file. Needs Docker.
# The first run builds Ruby and OpenSSL for the node image, so it takes a while.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
work="$(mktemp -d)"
prefix="lc-e2e"

remove_containers() {
  docker rm -f "$prefix-bastion" "$prefix-target" >/dev/null 2>&1 || true
  docker network rm "$prefix-public" "$prefix-private" >/dev/null 2>&1 || true
}
trap 'remove_containers; rm -rf "$work"' EXIT
remove_containers  # in case an earlier run was killed before cleaning up

echo "--- Building images"
docker build -q -t "$prefix-node" -f "$here/Dockerfile.node" "$here" >/dev/null
docker build -q -t "$prefix-laptop" -f "$here/Dockerfile.laptop" "$here" >/dev/null

echo "--- Starting bastion and target"
docker network create "$prefix-public" >/dev/null
docker network create "$prefix-private" >/dev/null
docker run -d --name "$prefix-target" --hostname target \
  --network "$prefix-private" --network-alias target "$prefix-node" >/dev/null
docker run -d --name "$prefix-bastion" --hostname bastion \
  --network "$prefix-public" --network-alias bastion "$prefix-node" >/dev/null
docker network connect "$prefix-private" "$prefix-bastion"

ssh-keygen -q -t ed25519 -N '' -f "$work/id"
for c in bastion target; do
  docker exec -i "$prefix-$c" sh -c \
    'mkdir -p ~testuser/.ssh && cat > ~testuser/.ssh/authorized_keys &&
     chown -R testuser ~testuser/.ssh && chmod 600 ~testuser/.ssh/authorized_keys' \
    < "$work/id.pub"
done
cp -R "$here/kitchen" "$work/kitchen"

laptop() {
  docker run --rm --network "$prefix-public" \
    -v "$repo:/src:ro" -v "$work:/work" -w /work/kitchen \
    "$prefix-laptop" "$@"
}

echo "--- Checking the laptop can't reach the target directly"
if laptop python3 -c 'import socket; socket.create_connection(("target", 22), 5)' 2>/dev/null; then
  echo "FAIL: laptop reached the target without the bastion" >&2
  exit 1
fi

echo "--- Running fix node:target"
# Keys come from an agent, as they do from our laptops
laptop sh -c 'eval "$(ssh-agent -s)" >/dev/null && ssh-add -q /work/id && python3 /src/fix node:target'

echo "--- Checking what Chef did on the target"
expected="greeting=from the role
message=from the node
env_attr=from the environment
environment=e2e
colour=blue"
actual="$(docker exec "$prefix-target" cat /tmp/littlechef-e2e.txt)"
if [ "$actual" != "$expected" ]; then
  echo "FAIL: /tmp/littlechef-e2e.txt was not what we expected" >&2
  diff <(echo "$expected") <(echo "$actual") >&2 || true
  exit 1
fi

# node.json should be cleaned up after the run; solo.rb stays, root-owned
# and read-only
leftovers="$(docker exec "$prefix-target" sh -c \
  'ls /etc/chef/node.json 2>/dev/null; stat -c "%a %U" /etc/chef/solo.rb')"
if [ "$leftovers" != "400 root" ]; then
  echo "FAIL: unexpected state in /etc/chef: $leftovers" >&2
  exit 1
fi

echo "PASS"
