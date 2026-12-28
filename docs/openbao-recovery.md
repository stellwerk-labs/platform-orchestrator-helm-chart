# Recover an interrupted OpenBao setup

The Helmfile setup uses `openbao-keys.json`, or the absolute file path in
`OPENBAO_KEYS_FILE`. Keep the file on protected, durable storage and make a secure
backup after initialization. Run the setup with `scripts/helmfile-sync.sh` and
the intended Kubernetes context. Run one setup per cluster at a time.

On a new installation the hook captures the initialization response in
`openbao-keys.json.pending` with file mode `0600`. It validates the complete
response and saves it to `openbao-keys.json` without replacing an existing file.
If the run stops after capturing a complete response, retry with both the
pending file and the volumes in place. The hook validates and promotes it.

If the hook refuses the key file, check the OpenBao status and keep the volume
claims and both files. Avoid printing the files. If the server is initialized
and the response is missing or incomplete, recover the original key file from
your secure backup. A retry cannot reconstruct unseal material OpenBao has
already generated. If the server still reports uninitialized, verify you are
working with the intended fresh volumes, then move the incomplete file aside
in a protected directory before retrying.

If `openbao-0` lost its data but other Raft voters remain healthy, rejoin it to
the active cluster and unseal it using the original key. With one voter and no
remaining volume, recover the data from a snapshot. Never initialize over the
volumes of an existing cluster or overwrite its key file.
