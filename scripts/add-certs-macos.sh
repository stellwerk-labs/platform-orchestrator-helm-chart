#!/bin/bash

set -e

# The chart's CA issues the api, console and keycloak certificates; read it from the cluster
kubectl get secret api-platform-orchestrator-cert -n platform-orchestrator -o jsonpath='{.data.ca\.crt}' | base64 -d > platform-orchestrator-ca.crt

# Add the CA to the Keychain to trust it (needs root password)
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain platform-orchestrator-ca.crt

# Remove cert file
rm -f platform-orchestrator-ca.crt
