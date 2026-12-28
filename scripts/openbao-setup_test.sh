#!/usr/bin/env bash
set -euo pipefail

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
root=$PWD

# A three-voter cluster with an active first pod and an old StatefulSet revision.
mkdir "$work/bin" "$work/sealed" "$work/outdated"
touch "$work/log" "$work/initialized" "$work/outdated/"openbao-{0,1,2}
printf '%s\n' '{"unseal_keys_b64": ["fixture-key"], "root_token": "fixture-token"}' >"$work/openbao-keys.json"
chmod 0644 "$work/openbao-keys.json"
cat >"$work/bin/kubectl" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --namespace && $2 == openbao && $3 == --context && $4 == fixture ]] || exit 2
shift 4
[[ $1 != --request-timeout=* ]] || shift
case "$1" in
  get)
    if [[ $2 == statefulset ]]; then
      case "$5" in
        jsonpath*) echo 9 ;;
        json) printf '%s\n' '{"metadata":{"generation":9},"spec":{"replicas":3},"status":{"updateRevision":"current"}}' ;;
        *) exit 2 ;;
      esac
    elif [[ -e outdated/${2#pod/} ]]; then
      echo old
    else
      echo current
    fi ;;
  delete) echo "restart $3" >>log; rm "outdated/$3"; touch "sealed/$3" ;;
  wait)
    if [[ $3 == statefulset/openbao ]]; then
      [[ $2 == '--for=jsonpath={.status.observedGeneration}=9' ]]
    else
      test ! -e "sealed/${3#pod/}"
    fi ;;
  exec)
    shift
    if [[ $1 == -i ]]; then shift; fi
    pod=$1
    shift 2
    case "$*" in
      'bao status -format=json')
        sealed=false; [[ ! -e sealed/$pod ]] || sealed=true
        initialized=false; [[ ! -e initialized ]] || initialized=true
        active=false; [[ $pod != openbao-0 ]] || active=true
        printf '{"initialized":%s,"sealed":%s,"is_self":%s,"storage_type":"raft"}\n' "$initialized" "$sealed" "$active"
        [[ $sealed == false ]] || exit 2 ;;
      'bao write -format=json sys/unseal key=-')
        [[ $(cat) == fixture-key ]] || exit 1
        echo "unseal $pod" >>log; rm "sealed/$pod" ;;
      'bao operator init -key-shares=1 -key-threshold=1 -format=json')
        echo init >>log; touch initialized
        if [[ -e interrupted ]]; then printf '{'; exit 1; fi
        printf '%s\n' '{"unseal_keys_b64": ["fixture-key"], "root_token": "fixture-token"}' ;;
      'sh -ec '*)
        # Verify the credential came through stdin, not an exec argument.
        IFS= read -r token
        [[ $token == fixture-token ]] || exit 1
        case "${@: -1}" in
          'bao operator raft autopilot state -format=json')
            printf '%s\n' '{"Healthy":true,"Voters":["id-0","id-1","id-2"],"Servers":{"id-0":{"Healthy":true},"id-1":{"Healthy":true},"id-2":{"Healthy":true}}}' ;;
          'bao secrets list -format=json') echo '{"secret/": {}, "transit/": {}}' ;;
          'bao auth list -format=json') echo '{"kubernetes/": {}}' ;;
        esac ;;
      *) exit 2 ;;
    esac ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$work/bin/kubectl"

run() {
  (cd "$work" && umask 022 && KUBERC=off PATH="$work/bin:$PATH" bash "$root/scripts/openbao-setup.sh" fixture >output 2>&1)
}

run
run
# Standbys first, and a repeat on the new revision leaves the pods alone.
diff -u - "$work/log" <<'EXPECTED'
restart openbao-1
unseal openbao-1
restart openbao-2
unseal openbao-2
restart openbao-0
unseal openbao-0
EXPECTED

# An initialized cluster with a complete pending response can recover it.
mv "$work/openbao-keys.json" "$work/openbao-keys.json.pending"
run
[[ ! -e $work/openbao-keys.json.pending ]]
mode=$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$work/openbao-keys.json")
[[ $mode == 0o600 ]]

# An existing key file is never overwritten when openbao-0 reports no data.
cp "$work/openbao-keys.json" "$work/keys-before.json"
rm "$work/initialized"
if run; then echo 'initialized OpenBao over an existing key file' >&2; exit 1; fi
cmp "$work/keys-before.json" "$work/openbao-keys.json"
if grep -qx init "$work/log"; then exit 1; fi

# The remote server can persist init before a local response is complete.
rm "$work/openbao-keys.json"
touch "$work/interrupted"
if run; then echo 'accepted an interrupted init' >&2; exit 1; fi
[[ ! -e $work/openbao-keys.json && -f $work/openbao-keys.json.pending ]]
if run; then echo 'accepted a truncated key file' >&2; exit 1; fi
[[ $(grep -cx init "$work/log") == 1 ]]
if grep -Eq 'fixture-(key|token)' "$work/output"; then exit 1; fi

# Fresh init under the installer's ordinary umask still uses mode 0600.
rm "$work/initialized" "$work/interrupted" "$work/openbao-keys.json.pending"
run
mode=$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777))' "$work/openbao-keys.json")
[[ $mode == 0o600 ]]

# Preserve the immutable StatefulSet policy of existing installations.
grep -qx '          podManagementPolicy: Parallel' helmfile.yaml.gotmpl
