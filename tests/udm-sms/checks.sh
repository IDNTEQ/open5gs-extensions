#!/usr/bin/env bash
# Runs in the test container (see run.sh): /build patched Open5GS build,
# /base unpatched build (optional), /out results, /out/fakenf.
set -uo pipefail

B=/build/src O=/out F=/out/fakenf
UDM=http://127.0.0.12:7777 UDR=http://127.0.0.20:7777
NRF=http://127.0.0.10:7777 SCP=http://127.0.0.200:7777
IPSMGW_ID=5a7b0000-0000-4000-8000-0000000000a1
SUPI1=imsi-999700000000101 GPSI1=msisdn-999700101
SUPI2=imsi-999700000000102 GPSI2=msisdn-999700102
SUPI9=imsi-999700000009999 GPSI9=msisdn-999709999
SMSF_ID=5a7b0000-0000-4000-8000-0000000000b1
RES=$O/results.txt
: > "$RES"
npass=0 nfail=0

pass() { npass=$((npass + 1)); echo "PASS $1" | tee -a "$RES"; }
fail() { nfail=$((nfail + 1)); echo "FAIL $1" | tee -a "$RES"; }

# call [-H 'N: v']... METHOD URL [BODY]: sets ST, LOC, BODY
call() {
  local out
  out=$("$F" req "$@" 2>&1)
  ST=$(sed -n '1s/^HTTP //p' <<<"$out")
  LOC=$(sed -n 's/^Location: //p' <<<"$out")
  BODY=$(sed '1,/^$/d' <<<"$out")
}

# call in the background, then its result: hold ... ; held
hold() { "$F" req "$@" > "$O/held.out" 2>&1 & held_pid=$!; }
held() {
  wait "$held_pid"
  ST=$(sed -n '1s/^HTTP //p' "$O/held.out")
  BODY=$(sed '1,/^$/d' "$O/held.out")
}

# expect NAME STATUS [PATTERN]...: the last call answered STATUS, body
# matches every PATTERN (grep -E); a PATTERN starting with ! must not match
expect() {
  local n=$1 s=$2 p
  shift 2
  [ "$ST" = "$s" ] || { fail "$n: HTTP $ST, want $s: $BODY"; return 1; }
  for p in "$@"; do
    if [ "${p:0:1}" = "!" ]; then
      grep -qE -- "${p:1}" <<<"$BODY" && { fail "$n: '${p:1}' in $BODY"; return 1; }
    else
      grep -qE -- "$p" <<<"$BODY" || { fail "$n: no '$p' in $BODY"; return 1; }
    fi
  done
  pass "$n"
}

lines() { [ -f "$1" ] && wc -l < "$1" || echo 0; }

# wait_lines FILE N: until FILE has N lines (3 s)
wait_lines() {
  local i
  for i in $(seq 30); do [ "$(lines "$1")" -ge "$2" ] && return 0; sleep 0.1; done
  return 1
}

waitport() {
  local i
  for i in $(seq 100); do
    (: < "/dev/tcp/${1%:*}/${1##*:}") 2>/dev/null && return 0
    sleep 0.1
  done
  echo "port $1 not up" >&2
}

conf() { # name yaml-body
  printf 'logger: {file: {path: %s/%s.log}, level: info}\nglobal: {max: {ue: 64}}\n%s\n' \
    "$O" "$1" "$2" > "$O/$1.yaml"
}

conf nrf  'nrf:
  serving: [{plmn_id: {mcc: 999, mnc: 70}}]
  sbi: {server: [{address: 127.0.0.10, port: 7777}]}'
conf scp  'scp:
  sbi: {server: [{address: 127.0.0.200, port: 7777}], client: {nrf: [{uri: "http://127.0.0.10:7777"}]}}'
conf udr  'db_uri: mongodb://127.0.0.1/open5gs
udr:
  sbi: {server: [{address: 127.0.0.20, port: 7777}], client: {scp: [{uri: "http://127.0.0.200:7777"}]}}'
conf udm-on 'udm:
  sms_sbi: true
  sbi: {server: [{address: 127.0.0.12, port: 7777}], client: {scp: [{uri: "http://127.0.0.200:7777"}]}}'
conf udm-nrf 'udm:
  sms_sbi: true
  sbi: {server: [{address: 127.0.0.12, port: 7777}], client: {nrf: [{uri: "http://127.0.0.10:7777"}]}}'
conf udm-off 'udm:
  sbi: {server: [{address: 127.0.0.12, port: 7777}], client: {scp: [{uri: "http://127.0.0.200:7777"}]}}'

profile() { # file id type ip [service]
  local svc=""
  [ -n "${5:-}" ] && svc=",\"nfServices\":[{\"serviceInstanceId\":\"$5\",\"serviceName\":\"$5\",\"versions\":[{\"apiVersionInUri\":\"v1\",\"apiFullVersion\":\"1.0.0\"}],\"scheme\":\"http\",\"nfServiceStatus\":\"REGISTERED\",\"ipEndPoints\":[{\"ipv4Address\":\"$4\",\"port\":7777}]}]"
  echo "{\"nfInstanceId\":\"$2\",\"nfType\":\"$3\",\"nfStatus\":\"REGISTERED\",\"heartBeatTimer\":10,\"plmnList\":[{\"mcc\":\"999\",\"mnc\":\"70\"}],\"ipv4Addresses\":[\"$4\"]$svc}" > "$O/$1.json"
}
profile ipsmgw $IPSMGW_ID IP_SM_GW 127.0.0.40 nipsmgw-smservice
profile smsf   $SMSF_ID SMSF 127.0.0.30 nsmsf-sms
profile iwmsc  5a7b0000-0000-4000-8000-0000000000c1 SMS_IWMSC 127.0.0.41 niwmsc-smservice
profile gmsc   5a7b0000-0000-4000-8000-0000000000d1 SMS_GMSC 127.0.0.42

udm_pid=
start_udm() { # build-dir config
  [ -n "$udm_pid" ] && { kill "$udm_pid"; wait "$udm_pid" 2>/dev/null; }
  "$1/src/udm/open5gs-udmd" -c "$O/$2.yaml" > "$O/$2.out" 2>&1 &
  udm_pid=$!
  waitport 127.0.0.12:7777
  sleep 1.5               # NRF registration
}

"$B/nrf/open5gs-nrfd" -c "$O/nrf.yaml" > "$O/nrf.out" 2>&1 & waitport 127.0.0.10:7777
"$B/scp/open5gs-scpd" -c "$O/scp.yaml" > "$O/scp.out" 2>&1 & waitport 127.0.0.200:7777
"$B/udr/open5gs-udrd" -c "$O/udr.yaml" > "$O/udr.out" 2>&1 & waitport 127.0.0.20:7777
for nf in ipsmgw:127.0.0.40 smsf:127.0.0.30 iwmsc:127.0.0.41 gmsc:127.0.0.42; do
  "$F" serve -addr "${nf#*:}:7777" -log "$O/${nf%%:*}.req" \
    -nrf $NRF -profile "$O/${nf%%:*}.json" > "$O/${nf%%:*}.out" 2>&1 &
done
"$F" serve -addr 127.0.0.50:7777 -log "$O/cb.req" > "$O/cb.out" 2>&1 &
# an IP-SM-GW known by its address only (apiRoot http://127.0.0.43, port 80)
"$F" serve -addr 127.0.0.43:80 -log "$O/ipsmgw2.req" > "$O/ipsmgw2.out" 2>&1 &
waitport 127.0.0.50:7777
start_udm /build udm-on

echo "== NRF and SCP"
call GET $NRF/nnrf-nfm/v1/nf-instances/$IPSMGW_ID
expect "N1 NRF stores the IP-SM-GW profile with nipsmgw-smservice" 200 '"nfType":"IP_SM_GW"' '"serviceName":"nipsmgw-smservice"'
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=IP_SM_GW&requester-nf-type=UDM&service-names=nipsmgw-smservice"
expect "N2 discovery IP_SM_GW + nipsmgw-smservice" 200 "$IPSMGW_ID" '"serviceName":"nipsmgw-smservice"'
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=SMSF&requester-nf-type=AMF&service-names=nsmsf-sms"
expect "N3 discovery SMSF + nsmsf-sms" 200 "$SMSF_ID"
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=SMS_IWMSC&requester-nf-type=SMSF&service-names=niwmsc-smservice"
expect "N4 discovery SMS_IWMSC + niwmsc-smservice" 200 '0000000000c1'
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=SMS_GMSC&requester-nf-type=UDM"
expect "N5 discovery SMS_GMSC" 200 '0000000000d1'
for s in IP_SM_GW:nipsmgw-smservice:ipsmgw:mt-sm-infos/msisdn-1 SMSF:nsmsf-sms:smsf:ue-contexts/$SUPI1 \
         SMS_IWMSC:niwmsc-smservice:iwmsc:x; do
  IFS=: read -r t svc f path <<<"$s"
  n=$(lines "$O/$f.req")
  call -H "User-Agent: UDM" -H "3gpp-Sbi-Discovery-target-nf-type: $t" \
    -H "3gpp-Sbi-Discovery-service-names: $svc" PUT "$SCP/$svc/v1/$path" '{}'
  if [ "$ST" = 201 ] && [ "$(lines "$O/$f.req")" -gt "$n" ]; then
    pass "N6 SCP delegated discovery $t $svc"
  else
    fail "N6 SCP delegated discovery $t $svc: HTTP $ST $BODY"
  fi
done
for q in "SMS_GMSC&service-names=nudm-uecm" "SMS_GMSC&service-names=nudm-ee" \
         "SMS_GMSC&service-names=nudm-rsds" "SMSF&service-names=nudm-sdm" \
         "IP_SM_GW&service-names=nudm-uecm" "SMS_IWMSC&service-names=nudm-ee"; do
  call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=UDM&requester-nf-type=$q"
  expect "N7 UDM found by requester $q" 200 '"nfType":"UDM"'
done

echo "== UDR identity-data"
call GET $UDR/nudr-dr/v1/subscription-data/$SUPI1/identity-data
expect "U1 identity-data by SUPI" 200 "\"supiList\":\\[\"$SUPI1\"\\]" "\"gpsiList\":\\[\"$GPSI1\"\\]"
call GET $UDR/nudr-dr/v1/subscription-data/$GPSI2/identity-data
expect "U2 identity-data by GPSI" 200 "\"supiList\":\\[\"$SUPI2\"\\]"
call GET $UDR/nudr-dr/v1/subscription-data/$GPSI9/identity-data
expect "U3 identity-data of an unknown GPSI" 404 USER_NOT_FOUND

echo "== SMSF registration"
REG='{"smsfInstanceId":"'$SMSF_ID'","smsfSetId":"set-1","plmnId":{"mcc":"999","mnc":"70"},"smsfSbiSupInd":true,"smsfMAPAddress":"999700001"}'
R=$UDM/nudm-uecm/v1
call PUT $R/$SUPI9/registrations/smsf-3gpp-access "$REG"
expect "S1 PUT for an unknown SUPI" 404 USER_NOT_FOUND
call GET $R/$SUPI1/registrations/smsf-3gpp-access
expect "S2 GET before registration" 404 CONTEXT_NOT_FOUND
call PUT $R/$SUPI1/registrations/smsf-3gpp-access '{"smsfInstanceId":"'$SMSF_ID'"}'
expect "S3 PUT without plmnId" 400
call PUT $R/$GPSI1/registrations/smsf-3gpp-access "$REG"
expect "S4 PUT with a GPSI" 400
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG"
expect "S5 PUT creates" 201 '"registrationTime":' '"smsfSbiSupInd":true' "\"smsfInstanceId\":\"$SMSF_ID\""
grep -q "/nudm-uecm/v1/$SUPI1/registrations/smsf-3gpp-access$" <<<"$LOC" &&
  pass "S6 Location $LOC" || fail "S6 Location '$LOC'"
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG"
expect "S7 PUT again replaces" 200 '"registrationTime":'
call GET $R/$SUPI1/registrations/smsf-3gpp-access
expect "S8 GET by SUPI" 200 "\"smsfInstanceId\":\"$SMSF_ID\""
call GET $R/$GPSI1/registrations/smsf-3gpp-access
expect "S9 GET by GPSI" 200 "\"smsfInstanceId\":\"$SMSF_ID\""
call -H "Content-Type: application/merge-patch+json" PATCH $R/$SUPI1/registrations/smsf-3gpp-access \
  '{"smsfInstanceId":"5a7b0000-0000-4000-8000-0000000000ff","ueMemoryAvailableInd":true}'
expect "S10 PATCH from another SMSF" 422 UNPROCESSABLE_REQUEST
call -H "Content-Type: application/merge-patch+json" PATCH $R/$SUPI1/registrations/smsf-3gpp-access \
  '{"smsfInstanceId":"'$SMSF_ID'"}'
expect "S11 PATCH from the registered SMSF" 204
call -H "Content-Type: application/merge-patch+json" PATCH $R/$SUPI2/registrations/smsf-3gpp-access \
  '{"smsfInstanceId":"'$SMSF_ID'"}'
expect "S12 PATCH without registration" 404 CONTEXT_NOT_FOUND
call DELETE "$R/$SUPI1/registrations/smsf-3gpp-access?smsf-set-id=set-2"
expect "S13 DELETE by another SMSF set" 422
call DELETE "$R/$SUPI1/registrations/smsf-3gpp-access?smsf-set-id=set-1"
expect "S13a DELETE by the registered SMSF set" 204
# an SMSF outside any set, and a late DELETE from the set that served the UE before
REG_NOSET='{"smsfInstanceId":"'$SMSF_ID'","plmnId":{"mcc":"999","mnc":"70"},"smsfSbiSupInd":true}'
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG_NOSET"
expect "S13b PUT without smsfSetId" 201 '!smsfSetId'
call DELETE "$R/$SUPI1/registrations/smsf-3gpp-access?smsf-set-id=set-1"
expect "S13c DELETE by an SMSF set, registered without one" 422 UNPROCESSABLE_REQUEST
call GET $R/$SUPI1/registrations/smsf-3gpp-access
expect "S13d the registration is still there" 200 "\"smsfInstanceId\":\"$SMSF_ID\""
call DELETE $R/$SUPI1/registrations/smsf-3gpp-access
expect "S14 DELETE" 204
call DELETE $R/$SUPI1/registrations/smsf-3gpp-access
expect "S15 DELETE again" 404 CONTEXT_NOT_FOUND

echo "== send-routing-info-sm, IP-SM-GW registration"
call POST $R/$GPSI9/registrations/send-routing-info-sm '{}'
expect "R1 unknown GPSI" 404 USER_NOT_FOUND
call POST $R/$GPSI1/registrations/send-routing-info-sm '{}'
expect "R2 known UE, nothing registered" 404 ABSENT_SUBSCRIBER_SM
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG"
call POST $R/$GPSI1/registrations/send-routing-info-sm '{}'
expect "R3 SMSF only, by GPSI" 200 "\"supi\":\"$SUPI1\"" '"smsf3Gpp":\{.*"smsfSbiSupInd":true' '!"ipSmGw"'
call POST $R/$SUPI1/registrations/send-routing-info-sm
expect "R4 SMSF only, by SUPI, no body" 200 "\"supi\":\"$SUPI1\"" '"smsf3Gpp"'
IPREG='{"nfInstanceId":"'$IPSMGW_ID'","ipsmgwIpv4":"127.0.0.40","ipSmGwSbiSupInd":true,"ipSmGwMapAddress":"999700002"}'
call PUT $R/$SUPI1/registrations/ip-sm-gw '{"nfInstanceId":"'$IPSMGW_ID'"}'
expect "I1 IP-SM-GW PUT without an address" 400 MANDATORY_IE_MISSING
call PUT $R/$SUPI9/registrations/ip-sm-gw "$IPREG"
expect "I2 IP-SM-GW PUT for an unknown SUPI" 404 USER_NOT_FOUND
call PUT $R/$SUPI1/registrations/ip-sm-gw "$IPREG"
expect "I3 IP-SM-GW PUT creates" 201 "\"nfInstanceId\":\"$IPSMGW_ID\"" '"ipSmGwSbiSupInd":true'
grep -q "/nudm-uecm/v1/$SUPI1/registrations/ip-sm-gw$" <<<"$LOC" &&
  pass "I4 Location $LOC" || fail "I4 Location '$LOC'"
call PUT $R/$SUPI1/registrations/ip-sm-gw "$IPREG"
expect "I5 IP-SM-GW PUT again" 200
call GET $R/$SUPI1/registrations/ip-sm-gw
expect "I6 IP-SM-GW GET" 200 '"ipsmgwIpv4":"127.0.0.40"'

n=$(lines "$O/ipsmgw.req")
call POST $R/$GPSI1/registrations/send-routing-info-sm '{"ipSmGwInd":true}'
expect "R5 SMSF + IP-SM-GW, by GPSI, guidance asked" 200 "\"supi\":\"$SUPI1\"" '"smsf3Gpp"' \
  "\"ipSmGwRegistration\":\\{[^}]*\"nfInstanceId\":\"$IPSMGW_ID\"" \
  '"ipSmGwGuidance":\{"minDeliveryTime":30,"recommDeliveryTime":60\}'
if wait_lines "$O/ipsmgw.req" $((n + 1)) &&
   tail -1 "$O/ipsmgw.req" | grep -q "\"method\":\"PUT\",\"path\":\"/nipsmgw-smservice/v1/mt-sm-infos/$GPSI1\"" &&
   tail -1 "$O/ipsmgw.req" | grep -q "smsfId.*$SMSF_ID" &&
   tail -1 "$O/ipsmgw.req" | grep -q "ipSmGwGuidanceInd.*:true" &&
   tail -1 "$O/ipsmgw.req" | grep -q "supi.*$SUPI1"; then
  pass "R6 Nipsmgw_SMService_RoutingInfo (CreateRoutingData) at the IP-SM-GW"
else
  fail "R6 RoutingInfo at the IP-SM-GW: $(tail -1 "$O/ipsmgw.req")"
fi
n=$(lines "$O/ipsmgw.req")
call POST $R/$SUPI1/registrations/send-routing-info-sm '{}'
expect "R7 SMSF + IP-SM-GW, by SUPI, no guidance asked" 200 '"ipSmGw"' '!ipSmGwGuidance'
wait_lines "$O/ipsmgw.req" $((n + 1)) &&
  tail -1 "$O/ipsmgw.req" | grep -q "mt-sm-infos/$GPSI1\"" &&
  pass "R8 RoutingInfo with the GPSI from the UDR" || fail "R8 $(tail -1 "$O/ipsmgw.req")"
call PUT http://127.0.0.40:7777/_ctl '{"status":201,"body":"{\"ipsmgwFqdn\":\"ipsmgw.example.net\",\"ipSmGwGuidance\":{\"minDeliveryTime\":40,\"recommDeliveryTime\":90}}"}'
call POST $R/$GPSI1/registrations/send-routing-info-sm '{"ipSmGwInd":true}'
expect "R9 guidance and address from the IP-SM-GW (CreatedRoutingData)" 200 \
  '"ipSmGwGuidance":\{"minDeliveryTime":40,"recommDeliveryTime":90\}' '"ipsmgwFqdn":"ipsmgw.example.net"'
call PUT http://127.0.0.40:7777/_ctl '{"status":404,"body":"{\"status\":404,\"cause\":\"USER_NOT_FOUND\"}"}'
call POST $R/$GPSI1/registrations/send-routing-info-sm '{}'
expect "R10 IP-SM-GW answers 404" 404 USER_NOT_FOUND '!"supi"'
call PUT http://127.0.0.40:7777/_ctl '{"status":500,"body":"{\"status\":500,\"cause\":\"SYSTEM_FAILURE\"}"}'
call POST $R/$GPSI1/registrations/send-routing-info-sm '{}'
expect "R11 IP-SM-GW answers 500" 500 SYSTEM_FAILURE
call PUT http://127.0.0.40:7777/_ctl '{"status":0}'
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
n=$(lines "$O/ipsmgw.req")
call POST $R/$GPSI2/registrations/send-routing-info-sm '{"ipSmGwInd":true}'
expect "R12 IP-SM-GW only" 200 "\"supi\":\"$SUPI2\"" '"ipSmGw"' '!smsf3Gpp' '"ipSmGwGuidance"'
sleep 0.5
[ "$(lines "$O/ipsmgw.req")" = "$n" ] && pass "R13 no RoutingInfo without an SMSF" ||
  fail "R13 RoutingInfo sent without an SMSF"
call DELETE $R/$SUPI2/registrations/ip-sm-gw
expect "I7 IP-SM-GW DELETE" 204
call DELETE $R/$SUPI2/registrations/ip-sm-gw
expect "I8 IP-SM-GW DELETE again" 404 CONTEXT_NOT_FOUND
call POST $R/$GPSI1/registrations/send-routing-info-sm 'nonsense'
expect "R14 invalid body" 400
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"ipsmgwIpv4":"127.0.0.43","ipSmGwSbiSupInd":true}'
call POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
expect "R15 IP-SM-GW by address (no nfInstanceId)" 200 '"ipsmgwIpv4":"127.0.0.43"'
wait_lines "$O/ipsmgw2.req" 1 && grep -q "mt-sm-infos/$GPSI2\"" "$O/ipsmgw2.req" &&
  pass "R16 RoutingInfo to http://127.0.0.43" || fail "R16 no RoutingInfo at 127.0.0.43"
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"nfInstanceId":"5a7b0000-0000-4000-8000-0000000000ee","ipsmgwIpv4":"127.0.0.44"}'
call POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
expect "R17 IP-SM-GW not registered at the NRF" "$ST" '"title":"IP-SM-GW error"' '!"supi"'
[ "${ST:0:1}" = 4 ] || [ "${ST:0:1}" = 5 ] && pass "R18 error status $ST" || fail "R18 status $ST"
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"ipsmgwIpv4":"127.0.0.44","ipSmGwSbiSupInd":true}'
call POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
expect "R19 IP-SM-GW address not reachable" "$ST" '!"supi"'
[ "${ST:0:1}" = 5 ] && pass "R20 error status $ST" || fail "R20 status $ST"
call DELETE $R/$SUPI2/registrations/ip-sm-gw
call DELETE $R/$SUPI2/registrations/smsf-3gpp-access

# registrations that change while the IP-SM-GW holds its answer
SMSF_B=5a7b0000-0000-4000-8000-0000000000b2
REG_B='{"smsfInstanceId":"'$SMSF_B'","plmnId":{"mcc":"999","mnc":"70"},"smsfSbiSupInd":true}'
ctl() { call PUT http://127.0.0.40:7777/_ctl "$1"; }
ask() { # hold a send-routing-info-sm until its RoutingInfo is at the IP-SM-GW
  n=$(lines "$O/ipsmgw.req")
  hold POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
  wait_lines "$O/ipsmgw.req" $((n + 1)) || fail "$1: no RoutingInfo"
}
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
ctl '{"status":201,"body":"{\"ipsmgwFqdn\":\"ipsmgw.example.net\"}","delayMs":1000}'
ask R21
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG_B"
held
expect "R21 SMSF changed during RoutingInfo: the new one" 200 "\"smsfInstanceId\":\"$SMSF_B\"" '"ipsmgwFqdn":"ipsmgw.example.net"'
[ "$(lines "$O/ipsmgw.req")" = $((n + 2)) ] && tail -1 "$O/ipsmgw.req" | grep -q "smsfId.*$SMSF_B" &&
  pass "R22 and the IP-SM-GW was told about it" || fail "R22 $(tail -1 "$O/ipsmgw.req")"
ask R23
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"ipsmgwIpv4":"127.0.0.43","ipSmGwSbiSupInd":true}'
held
expect "R23 IP-SM-GW changed during RoutingInfo: nothing of the old one" 200 '"ipsmgwIpv4":"127.0.0.43"' \
  '!ipsmgw.example.net' "!$IPSMGW_ID"
grep "mt-sm-infos/$GPSI2\"" "$O/ipsmgw2.req" | tail -1 | grep -q "smsfId.*$SMSF_B" &&
  pass "R24 and the new IP-SM-GW got the RoutingInfo" || fail "R24 $(tail -1 "$O/ipsmgw2.req")"
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
ask R25
call DELETE $R/$SUPI2/registrations/ip-sm-gw
call DELETE $R/$SUPI2/registrations/smsf-3gpp-access
held
expect "R25 both deregistered during RoutingInfo" 404 ABSENT_SUBSCRIBER_SM
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
ctl '{"status":0,"delayMs":600}'
ask R26
while kill -0 "$held_pid" 2>/dev/null; do
  call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
  sleep 0.1
done
held
expect "R26 registrations that keep changing" 503 '!"supi"'
[ "$(lines "$O/ipsmgw.req")" = $((n + 4)) ] && pass "R27 after 4 RoutingInfo" ||
  fail "R27 $(($(lines "$O/ipsmgw.req") - n)) RoutingInfo"
ctl '{"status":0}'
call DELETE $R/$SUPI2/registrations/ip-sm-gw
call DELETE $R/$SUPI2/registrations/smsf-3gpp-access

echo "== Nudm_SDM sms-data, sms-mng-data"
S=$UDM/nudm-sdm/v2
call GET $S/$SUPI1/sms-data
expect "D1 sms-data" 200 '"smsSubscribed":true'
call GET $S/$SUPI2/sms-mng-data
expect "D2 sms-mng-data" 200 '"mtSmsSubscribed":true' '"moSmsSubscribed":true' '"mtSmsBarringAll":false'
call GET $S/$SUPI9/sms-mng-data
expect "D3 sms-mng-data of an unknown SUPI" 404 USER_NOT_FOUND

echo "== Nudm_EE"
E=$UDM/nudm-ee/v1
CB=http://127.0.0.50:7777/cb
sub() { # ueIdentity configs
  call POST $E/$1/ee-subscriptions "{\"callbackReference\":\"$CB/$1\",\"monitoringConfigurations\":$2}"
}
sub $GPSI1 '{"1":{"eventType":"LOCATION_REPORTING"}}'
expect "E1 only unsupported event types" 501 UNSUPPORTED_MONITORING_EVENT_TYPE
sub $GPSI9 '{"1":{"eventType":"UE_REACHABILITY_FOR_SMS"}}'
expect "E2 unknown GPSI" 404 USER_NOT_FOUND
sub anyUE '{"1":{"eventType":"UE_REACHABILITY_FOR_SMS"}}'
expect "E3 any UE" 403
sub $GPSI1 '{"1":{"eventType":"UE_REACHABILITY_FOR_SMS"},"2":{"eventType":"LOCATION_REPORTING"}}'
expect "E4 subscribe UE_REACHABILITY_FOR_SMS by GPSI" 201 '"eeSubscription":\{' \
  '"failedMonitoringConfigs":\{"2":\{"eventType":"LOCATION_REPORTING","failedCause":"UNSUPPORTED_MONITORING_EVENT_TYPE"\}'
SUB1=$LOC
grep -q "/nudm-ee/v1/$GPSI1/ee-subscriptions/" <<<"$SUB1" && pass "E5 Location $SUB1" || fail "E5 Location '$SUB1'"
sub $SUPI1 '{"7":{"eventType":"UE_REACHABILITY_FOR_SMS","reachabilityForSmsCfg":"REACHABILITY_FOR_SMS_OVER_IP"}}'
expect "E6 subscribe reachability over IP by SUPI" 201
SUB_IP=$LOC
n=$(lines "$O/cb.req")
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG"
expect "E7 SMSF registration update" 200
if wait_lines "$O/cb.req" $((n + 1)) &&
   tail -1 "$O/cb.req" | grep -q "\"path\":\"/cb/$GPSI1\"" &&
   tail -1 "$O/cb.req" | grep -q '\[{\\"referenceId\\":1,\\"eventType\\":\\"UE_REACHABILITY_FOR_SMS\\",\\"reachabilityForSmsReport\\":{\\"smsfAccessType\\":\\"3GPP_ACCESS\\"},\\"timeStamp\\"'; then
  pass "E8 UE_REACHABILITY_FOR_SMS notified on SMSF registration"
else
  fail "E8 notification: $(tail -1 "$O/cb.req" 2>/dev/null)"
fi
sleep 0.3
[ "$(lines "$O/cb.req")" = $((n + 1)) ] && pass "E9 over-IP subscription not notified for an SMSF" ||
  fail "E9 $(cat "$O/cb.req")"
call DELETE "$SUB1"
expect "E10 subscription removed after the notification" 404 SUBSCRIPTION_NOT_FOUND
n=$(lines "$O/cb.req")
call PUT $R/$SUPI1/registrations/ip-sm-gw "$IPREG"
if wait_lines "$O/cb.req" $((n + 1)) &&
   tail -1 "$O/cb.req" | grep -q "\"path\":\"/cb/$SUPI1\"" &&
   tail -1 "$O/cb.req" | grep -q 'referenceId\\":7,\\"eventType\\":\\"UE_REACHABILITY_FOR_SMS\\",\\"reachabilityReport\\":{\\"reachability\\":\\"REACHABLE\\"}'; then
  pass "E11 UE_REACHABILITY_FOR_SMS (over IP) notified on IP-SM-GW registration"
else
  fail "E11 notification: $(tail -1 "$O/cb.req" 2>/dev/null)"
fi
call DELETE "$SUB_IP"
expect "E12 over-IP subscription removed" 404
sub $GPSI2 '{"3":{"eventType":"UE_REACHABILITY_FOR_SMS"}}'
SUB3=$LOC
n=$(lines "$O/cb.req")
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
sleep 0.3
[ "$(lines "$O/cb.req")" = "$n" ] && pass "E13 over-NAS subscription not notified for an IP-SM-GW without SMSF" ||
  fail "E13 $(tail -1 "$O/cb.req")"
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
wait_lines "$O/cb.req" $((n + 1)) && tail -1 "$O/cb.req" | grep -q "\"path\":\"/cb/$GPSI2\"" &&
  tail -1 "$O/cb.req" | grep -q 'referenceId\\":3,' &&
  pass "E13a then notified on the SMSF registration" || fail "E13a $(tail -1 "$O/cb.req" 2>/dev/null)"
sub $GPSI2 '{"6":{"eventType":"UE_REACHABILITY_FOR_SMS"}}'
n=$(lines "$O/cb.req")
call PUT $R/$SUPI2/registrations/ip-sm-gw "$IPREG"
wait_lines "$O/cb.req" $((n + 1)) && tail -1 "$O/cb.req" | grep -q 'referenceId\\":6,' &&
  pass "E13b over-NAS notified on an IP-SM-GW registration with an SMSF registered" ||
  fail "E13b $(tail -1 "$O/cb.req" 2>/dev/null)"
sub $SUPI2 '{"8":{"eventType":"UE_REACHABILITY_FOR_SMS"},"9":{"eventType":"UE_MEMORY_AVAILABLE_FOR_SMS"}}'
SUB89=$LOC
n=$(lines "$O/cb.req")
call -H "Content-Type: application/merge-patch+json" PATCH $R/$SUPI2/registrations/smsf-3gpp-access \
  '{"smsfInstanceId":"'$SMSF_ID'","ueMemoryAvailableInd":true}'
wait_lines "$O/cb.req" $((n + 1)) && tail -1 "$O/cb.req" | grep -q 'referenceId\\":9,' &&
  ! tail -1 "$O/cb.req" | grep -q 'referenceId\\":8,' &&
  pass "E13c two events: memory reported alone" || fail "E13c $(tail -1 "$O/cb.req" 2>/dev/null)"
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
wait_lines "$O/cb.req" $((n + 2)) && tail -1 "$O/cb.req" | grep -q 'referenceId\\":8,' &&
  pass "E13d the other event of the subscription still reported" || fail "E13d $(tail -1 "$O/cb.req" 2>/dev/null)"
call DELETE "$SUB89"
expect "E13e subscription removed after its last event" 404
call DELETE $R/$SUPI2/registrations/ip-sm-gw
call DELETE $R/$SUPI2/registrations/smsf-3gpp-access
sub $SUPI1 '{"x":{"eventType":"UE_REACHABILITY_FOR_SMS"}}'
expect "E13f referenceId not an integer" 400 '"detail":"x"'
sub $SUPI1 '{"4":{"eventType":"UE_MEMORY_AVAILABLE_FOR_SMS"}}'
expect "E14 subscribe UE_MEMORY_AVAILABLE_FOR_SMS" 201
SUB_MEM=$LOC
n=$(lines "$O/cb.req")
call -H "Content-Type: application/merge-patch+json" PATCH $R/$SUPI1/registrations/smsf-3gpp-access \
  '{"smsfInstanceId":"'$SMSF_ID'","ueMemoryAvailableInd":true}'
expect "E15 PATCH ueMemoryAvailableInd" 204
wait_lines "$O/cb.req" $((n + 1)) &&
  tail -1 "$O/cb.req" | grep -q 'referenceId\\":4,\\"eventType\\":\\"UE_MEMORY_AVAILABLE_FOR_SMS\\",\\"timeStamp' &&
  pass "E16 UE_MEMORY_AVAILABLE_FOR_SMS notified" || fail "E16 $(tail -1 "$O/cb.req" 2>/dev/null)"
call GET $R/$SUPI1/registrations/smsf-3gpp-access
expect "E17 ueMemoryAvailableInd not stored" 200 '!ueMemoryAvailableInd'
call DELETE "$SUB_MEM"
expect "E18 memory subscription removed" 404
sub $SUPI1 '{"5":{"eventType":"UE_MEMORY_AVAILABLE_FOR_SMS"}}'
SUB5=$LOC
call DELETE "$SUB5"
expect "E19 unsubscribe" 204
call DELETE "$SUB5"
expect "E20 unsubscribe again" 404 SUBSCRIPTION_NOT_FOUND

echo "== Nudm_RSDS"
call POST $UDM/nudm-rsds/v1/$GPSI1/sm-delivery-status '{"gpsi":"'$GPSI1'","smStatusReport":"absent-subscriber"}'
expect "X1 sm-delivery-status" 204
call POST $UDM/nudm-rsds/v1/$GPSI9/sm-delivery-status '{"gpsi":"'$GPSI9'","smStatusReport":"x"}'
expect "X2 sm-delivery-status, unknown GPSI" 404 USER_NOT_FOUND
call POST $UDM/nudm-rsds/v1/$GPSI1/sm-delivery-status '{"gpsi":"'$GPSI1'"}'
expect "X3 sm-delivery-status without smStatusReport" 400

echo "== UDM profile with sms_sbi"
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=UDM&requester-nf-type=AMF"
expect "P1 UDM profile has nudm-ee and nudm-rsds" 200 '"serviceName":"nudm-ee"' '"serviceName":"nudm-rsds"'

echo "== UDM with direct NRF discovery (no SCP)"
start_udm /build udm-nrf
call PUT $R/$SUPI1/registrations/smsf-3gpp-access "$REG"
expect "Q1 SMSF PUT (UDR found through the NRF)" 201
call PUT $R/$SUPI1/registrations/ip-sm-gw "$IPREG"
n=$(lines "$O/ipsmgw.req")
call POST $R/$GPSI1/registrations/send-routing-info-sm '{}'
expect "Q2 send-routing-info-sm, IP-SM-GW found through the NRF" 200 '"ipSmGw"'
wait_lines "$O/ipsmgw.req" $((n + 1)) && pass "Q3 RoutingInfo sent" || fail "Q3 no RoutingInfo"
call PUT $R/$SUPI2/registrations/smsf-3gpp-access "$REG"
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"ipsmgwIpv4":"127.0.0.44","ipSmGwSbiSupInd":true}'
t0=$(date +%s)
call POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
expect "Q4 IP-SM-GW address not reachable, no SCP: $(( $(date +%s) - t0 )) s" 504
call PUT $R/$SUPI2/registrations/ip-sm-gw '{"nfInstanceId":"5a7b0000-0000-4000-8000-0000000000ee","ipsmgwIpv4":"127.0.0.44"}'
t0=$(date +%s)
call POST $R/$GPSI2/registrations/send-routing-info-sm '{}'
expect "Q5 IP-SM-GW not at the NRF, no SCP: $(( $(date +%s) - t0 )) s" 504

echo "== sms_sbi off"
start_udm /build udm-off
call GET "$NRF/nnrf-disc/v1/nf-instances?target-nf-type=UDM&requester-nf-type=AMF"
expect "O1 UDM profile without nudm-ee and nudm-rsds" 200 '"nfType":"UDM"' '!nudm-ee' '!nudm-rsds'
# the same requests against the patched UDM (off) and the unpatched UDM
offreqs() {
  local r
  while IFS='|' read -r m u b; do
    [ -z "$m" ] && continue
    call "$m" "$UDM$u" ${b:+"$b"}
    printf '%s %s -> %s %s\n' "$m" "$u" "$ST" "$BODY"
  done <<EOF
PUT|/nudm-uecm/v1/$SUPI1/registrations/smsf-3gpp-access|$REG
GET|/nudm-uecm/v1/$SUPI1/registrations/smsf-3gpp-access|
DELETE|/nudm-uecm/v1/$SUPI1/registrations/smsf-3gpp-access|
PUT|/nudm-uecm/v1/$SUPI1/registrations/ip-sm-gw|$IPREG
POST|/nudm-uecm/v1/$GPSI1/registrations/send-routing-info-sm|{}
GET|/nudm-sdm/v2/$SUPI1/sms-data|
GET|/nudm-sdm/v2/$SUPI1/sms-mng-data|
POST|/nudm-ee/v1/$GPSI1/ee-subscriptions|{"callbackReference":"$CB","monitoringConfigurations":{"1":{"eventType":"UE_REACHABILITY_FOR_SMS"}}}
DELETE|/nudm-ee/v1/$GPSI1/ee-subscriptions/1|
POST|/nudm-rsds/v1/$GPSI1/sm-delivery-status|{"gpsi":"$GPSI1","smStatusReport":"x"}
EOF
}
offreqs > "$O/off-patched.txt"
grep -q -- '-> 20' "$O/off-patched.txt" && fail "O2 a 2xx with sms_sbi off: $(grep -- '-> 20' "$O/off-patched.txt")" ||
  pass "O2 no SMS resource answers 2xx with sms_sbi off"
if [ -n "${BASE:-}" ]; then
  start_udm /base udm-off
  offreqs > "$O/off-unpatched.txt"
  if diff "$O/off-unpatched.txt" "$O/off-patched.txt" > "$O/off.diff"; then
    pass "O3 sms_sbi off answers as the unpatched UDM ($(wc -l < "$O/off-patched.txt") requests)"
  else
    fail "O3 sms_sbi off differs from the unpatched UDM: $(cat "$O/off.diff")"
  fi
fi

echo "== logs (expected: the invalid bodies, Q4 and Q5)"
grep -hE '(FATAL|ERROR)' "$O/udm-on.log" "$O/udm-nrf.log" |
  grep -vE 'parseFromJSON\(\) failed|SMS: no answer from the IP-SM-GW|NF discover\) No \[nipsmgw' |
  head -20 > "$O/log-errors.txt"
[ -s "$O/log-errors.txt" ] && fail "L1 UDM errors in the logs: $(cat "$O/log-errors.txt")" || pass "L1 no unexpected UDM errors"

echo "passed $npass, failed $nfail" | tee -a "$RES"
[ "$nfail" = 0 ]
