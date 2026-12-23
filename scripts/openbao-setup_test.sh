#!/usr/bin/env bash
set -euo pipefail

# The OpenBao StatefulSet replaces only deleted pods, and a restarted pod is
# sealed. After an upgrade the setup script restarts and unseals each outdated
# pod, the active one last.

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$PWD

# A cluster of two pods, openbao-0 active, both from an older revision.
mkdir "$work/bin" "$work/sealed" "$work/outdated"
touch "$work/log" "$work/outdated/openbao-0" "$work/outdated/openbao-1"
echo '{"unseal_keys_b64": ["key"], "root_token": "token"}' >"$work/openbao-keys.json"
cat >"$work/bin/kubectl" <<'EOF'
#!/usr/bin/env bash
case "$*" in
  "get statefulset openbao "*) echo current ;;
  "get pods "*'openbao-active!=true,'*'controller-revision-hash!=current'*) ls outdated | grep -v openbao-0 | xargs ;;
  "get pods "*'controller-revision-hash!=current'*) ls outdated | xargs ;;
  "get pods "*) echo openbao-0 openbao-1 ;;
  "delete pod "*) echo "restart $3" >>log; rm "outdated/$3"; touch "sealed/$3" ;;
  "wait "*) pod=${3#pod/}; test ! -e "sealed/$pod" ;;
  "exec "*" bao operator unseal key") echo "unseal $2" >>log; rm "sealed/$2" ;;
  "exec "*"bao status"*)
    sealed=false; [ ! -e "sealed/$2" ] || sealed=true
    initialized=true; [ ! -e empty ] || initialized=false
    ha='"leader_address": "http://active"'; [ ! -e standalone ] || ha='"ha_enabled": false'
    echo "{\"initialized\": $initialized, \"sealed\": $sealed, $ha}" ;;
  "exec "*" bao operator init "*) echo init >>log; echo '{}' ;;
  "exec "*" list -format=json") echo '{"secret/": {}, "transit/": {}, "kubernetes/": {}}' ;;
esac
EOF
chmod +x "$work/bin/kubectl"

# The second run finds nothing to restart, and has no leader because it runs
# without high availability.
for _ in 1 2; do
  (cd "$work" && PATH="$work/bin:$PATH" bash "$root/scripts/openbao-setup.sh" >/dev/null)
  touch "$work/standalone"
done
diff -u - "$work/log" <<'EOF'
restart openbao-1
unseal openbao-1
restart openbao-0
unseal openbao-0
EOF

# An empty openbao-0 is never initialized over the keys of an existing cluster.
cp "$work/openbao-keys.json" "$work/keys-before.json"
touch "$work/empty"
if (cd "$work" && PATH="$work/bin:$PATH" bash "$root/scripts/openbao-setup.sh" >/dev/null); then
  echo "setup initialized OpenBao although a key file exists" >&2
  exit 1
fi
cmp "$work/keys-before.json" "$work/openbao-keys.json"
if grep -q init "$work/log"; then exit 1; fi

# Kubernetes refuses to change this field of an existing StatefulSet, and the
# OpenBao chart's default differs from what the installations have.
grep -qx '          podManagementPolicy: Parallel' helmfile.yaml.gotmpl
