#!/usr/bin/env bash
# Functional check of patch 0006 (SBI-based SMS in the UDM).
#
#   tests/udm-sms/run.sh <patched-build-dir> [<unpatched-build-dir>]
#
# Starts MongoDB and one test container that shares MongoDB's network
# namespace (nothing on the host's network), provisions two subscribers,
# and runs checks.sh in the container: NRF, SCP, UDR and UDM from the
# patched build, fakenf as IP-SM-GW, SMSF, SMS-IWMSC, SMS-GMSC and EE
# callback. With an unpatched build dir as well, the UDM with sms_sbi off is
# compared with the unpatched UDM, request by request.
#
# Needs docker, Go 1.24+ (to build fakenf) and an image with Open5GS's
# runtime libraries: IMAGE (default o5gs-ext-test, an Ubuntu 24.04 with them,
# see Dockerfile.test next to this script). Results: $OUT/results.txt.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
build=$(cd "${1:?usage: run.sh <patched-build-dir> [<unpatched-build-dir>]}" && pwd)
base=${2:+$(cd "$2" && pwd)}
IMAGE=${IMAGE:-o5gs-ext-test}
OUT=${OUT:-$here/out}
M=o5x-udmsms-mongo C=o5x-udmsms-test

rm -rf "$OUT"; mkdir -p "$OUT"
(cd "$here/fakenf" && CGO_ENABLED=0 go build -o "$OUT/fakenf" .)

# -v: the mongo image makes anonymous volumes
docker rm -fv $M $C >/dev/null 2>&1 || true
trap 'docker rm -fv $M $C >/dev/null 2>&1 || true' EXIT
docker run -d --name $M --network none --cpus 1 --memory 1g mongo:8 \
  --bind_ip 127.0.0.1 --wiredTigerCacheSizeGB 0.25 >/dev/null
for _ in $(seq 60); do
  docker exec $M mongosh --quiet --eval 'db.runCommand({ping:1}).ok' 2>/dev/null | grep -q 1 && break
  sleep 1
done
docker exec $M mongosh --quiet open5gs --eval '
for (const [imsi, msisdn] of [["999700000000101", "999700101"], ["999700000000102", "999700102"]]) {
  db.subscribers.deleteMany({imsi: imsi});
  db.subscribers.insertOne({schema_version: 1, imsi: imsi, msisdn: [msisdn], imeisv: [],
    mme_host: [], mme_realm: [], purge_flag: [],
    slice: [{sst: 1, default_indicator: true, session: [{name: "internet", type: 3,
      qos: {index: 9, arp: {priority_level: 8, pre_emption_capability: 1, pre_emption_vulnerability: 2}},
      ambr: {downlink: {value: 1, unit: 3}, uplink: {value: 1, unit: 3}}, pcc_rule: []}]}],
    security: {k: "465B5CE8B199B49FAA5F0A2EE238A6BC", op: null,
      opc: "E8ED289DEBA952E4283B54E88E6183CA", amf: "8000", sqn: NumberLong(97)},
    ambr: {downlink: {value: 1, unit: 3}, uplink: {value: 1, unit: 3}},
    access_restriction_data: 32, network_access_mode: 0, subscriber_status: 0,
    operator_determined_barring: 0, subscribed_rau_tau_timer: 12, __v: 0});
}
print("subscribers: " + db.subscribers.countDocuments({}));'

# fixed paths in the container: /t (this directory), /out, /build, /base
mounts=(-v "$here:/t:ro" -v "$OUT:/out" -v "$build:/build:ro")
[ -n "$base" ] && mounts+=(-v "$base:/base:ro")
docker run --name $C --network container:$M --cpus 2 --memory 2g \
  --user "$(id -u):$(id -g)" "${mounts[@]}" -e BASE="${base:+/base}" \
  "$IMAGE" bash /t/checks.sh
