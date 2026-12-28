#!/usr/bin/env bash
# =====================================================================
# v27b — Ré-échelonner le digest amont AVANT chaque lecture du manifeste.
# Cause explicite (run 52205094698, job "Publier + signer") : seuls les jobs
# build-and-test ont l'auto-rebase (avec commit) ; publish/iso relisaient le
# manifeste tel que commité → si quay a GC le digest depuis, "manifest unknown".
# Patch IN-WORKSPACE, SANS commit (le commit officiel reste celui de
# build-and-test — pas de course git entre jobs).
# =====================================================================
set -euo pipefail
CURRENT=$(curl -fsSL "https://quay.io/api/v1/repository/fedora/fedora-kinoite/tag/?limit=100&onlyActiveTags=true" \
  | python3 -c "import json,sys; tags={t['name']:t['manifest_digest'] for t in json.load(sys.stdin)['tags']}; print(tags.get('45','ABSENT'))")
PINNED=$(grep -oP '^\s+digest:\s+"\K[^"]+' build/manifest.yaml)
echo "figé=$PINNED · courant=$CURRENT"
if [ "$CURRENT" != "$PINNED" ] && [ "$CURRENT" != "ABSENT" ]; then
  echo "::notice::Digest amont GC — ré-échelonnement local du manifeste (sans commit)"
  sed -i "s|^  digest: .*|  digest: \"$CURRENT\"|" build/manifest.yaml
  sed -i "s|^  verified_at: .*|  verified_at: \"$(date -u '+%Y-%m-%d')\"|" build/manifest.yaml
else
  echo "Digest figé toujours servi — pas de ré-échelonnement"
fi
