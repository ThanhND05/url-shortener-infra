#!/usr/bin/env bash
set -Eeuo pipefail
manifest="${1:?Usage: validate-release.sh manifest.json}"
jq -e '
  .schema == 1 and
  ([.backend,.frontend] | all(
    (.image | type == "string") and
    (.commit | test("^[a-f0-9]{40}$")) and
    (.run_id | test("^[0-9]+$")) and
    (.repository | type == "string") and
    (.run_url | type == "string")
  ))
' "$manifest" >/dev/null
for component in backend frontend; do
  if [[ "$component" == backend ]]; then package=url_shortener_be; else package=url_shortener_fe; fi
  repository=$(jq -er ".$component.repository" "$manifest")
  [[ "${repository,,}" == "thanhnd05/$package" ]]
  image=$(jq -er ".$component.image" "$manifest")
  pattern="^ghcr\.io/thanhnd05/${package}@sha256:[a-f0-9]{64}$"
  [[ "$image" =~ $pattern ]]
  run_id=$(jq -er ".$component.run_id" "$manifest")
  run_url=$(jq -er ".$component.run_url" "$manifest")
  [[ "$run_url" == "https://github.com/$repository/actions/runs/$run_id" ]]
done
jq -r '"BACKEND_IMAGE="+.backend.image, "FRONTEND_IMAGE="+.frontend.image' "$manifest" > candidate.env
echo 'PASS release structure and image allowlist'

