#!/usr/bin/env bash
set -euo pipefail

for setting in ${!HELM_KUBE@}; do
  if [[ -n ${!setting} ]]; then
    printf 'Set the Kubernetes target through KUBECONFIG or --kube-context instead of %s.\n' "$setting" >&2
    exit 2
  fi
done

args=()
kubeconfig=
while (( $# )); do
  case $1 in
    --kubeconfig)
      if (( $# < 2 )); then
        printf '%s requires a file path.\n' "$1" >&2
        exit 2
      fi
      kubeconfig=$2
      shift
      ;;
    --kubeconfig=*) kubeconfig=${1#*=} ;;
    --args|--sync-args|--diff-args|--template-args|--args=*|--sync-args=*|--diff-args=*|--template-args=*)
      flag=$1
      value=${1#*=}
      if [[ $flag == "$value" && $# -gt 1 ]]; then
        value=$2
        args+=("$flag")
        shift
      fi
      # Helmfile splits forwarded Helm arguments on spaces.
      if [[ " $value" == *' --kube'* ]]; then
        printf 'Set the Kubernetes target through --kubeconfig or --kube-context directly.\n' >&2
        exit 2
      fi
      args+=("$1")
      ;;
    --) args+=("$@"); break ;;
    *) args+=("$1") ;;
  esac
  shift
done

normalize_config() {
  if [[ -n $config && $config != /* ]]; then
    config="$PWD/$config"
  fi
  if [[ $config == *:* ]]; then
    printf 'Use kubeconfig paths without colons because KUBECONFIG uses them as file separators.\n' >&2
    exit 2
  fi
}

if [[ -n $kubeconfig ]]; then
  config=$kubeconfig
  normalize_config
  KUBECONFIG=$config
elif [[ -n ${KUBECONFIG:-} ]]; then
  # Helmfile changes its working directory to the state file's directory.
  remaining=$KUBECONFIG
  KUBECONFIG=
  separator=
  while :; do
    config=${remaining%%:*}
    normalize_config
    KUBECONFIG+="$separator$config"
    if [[ $remaining != *:* ]]; then
      break
    fi
    remaining=${remaining#*:}
    separator=:
  done
fi

export KUBECONFIG STELLWERK_HELMFILE_SYNC=1
exec "${HELMFILE:-helmfile}" ${args[@]+"${args[@]}"}
