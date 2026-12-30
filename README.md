# Open5GS extensions

Patches that add three features to [Open5GS](https://github.com/open5gs/open5gs):

1. **SMS over NAS with an external SMSF** (AMF).
2. **UE parameters update via the UDM control plane** (UPU; AUSF, UDM and AMF).
3. **An optional `sip:+<MSISDN>@<home domain>` IMS public identity** (HSS, off by default).

SMS over NAS and the HSS identity are behind options that are off by default. With them off, the patched NFs behave like unpatched Open5GS.

**These are unofficial extensions.** The Open5GS project and its maintainers do not endorse or support them. Please do not report problems with these patches on the Open5GS tracker; open an issue here instead.

**The patches were developed with AI assistance** (Anthropic's Claude, reviewed with OpenAI's Codex) and tested in IDNTEQ's telecom lab. Read the code and test it before you rely on it.

Maintained by [IDNTEQ](https://idnteq.net).

## Contents

| Patch | NFs | What it adds | Main specs |
|---|---|---|---|
| `0001-amf-SMS-over-NAS-with-an-external-SMSF.patch` | AMF | Nsmsf_SMService client, SMS in UL/DL NAS TRANSPORT, N1N2MessageTransfer for SMS, Namf_MT | TS 23.502 4.13.3, TS 24.501 5.4.5, TS 29.518, TS 29.540 |
| `0002-ausf-Nausf_UPUProtection-for-UE-parameters-update.patch` | AUSF | Nausf_UPUProtection (UPU-MAC-IAUSF, CounterUPU, UPU-XMAC-IUE) | TS 33.501 6.15, A.19, A.20; TS 29.509 5.4 |
| `0003-udm-UE-parameters-update-via-the-UDM-control-plane.patch` | UDM | The UPU procedure: SP-AF, AUSF, SDM notification, upu-ack check; an OAM trigger | TS 23.502 4.20.2; TS 29.503; TS 29.544 |
| `0004-amf-UE-parameters-update-upuInfo-to-DL-NAS-TRANSPORT.patch` | AMF | upuInfo to DL NAS TRANSPORT, the UE's ack to Nudm_SDM_Info upu-ack | TS 24.501 5.4.5, 9.11.3.53A; TS 29.503 |
| `0005-hss-optionally-add-sip-msisdn-home-domain-as-an-impl.patch` (main only) | HSS | Option `hss.e164_sip_impu`: `sip:+<MSISDN>@<home domain>` added to the implicit IMPU set | RFC 3261 19.1.6; TS 23.003 13.4; TS 29.228/29.229 |

Two series, one per Open5GS version:

| Directory | Applies to | Notes |
|---|---|---|
| `patches/main/` | Open5GS `main` at [`e89524fd2`](https://github.com/open5gs/open5gs/commit/e89524fd20239847db834310494188647a8dcb6b) (2026-12-30) | All five patches. |
| `patches/v2.8.0/` | Open5GS [`v2.8.0`](https://github.com/open5gs/open5gs/releases/tag/v2.8.0) (`157f611a5`) plus the upstream commit [`67ea2a25ae`](https://github.com/open5gs/open5gs/commit/67ea2a25ae) | Patches 0001 to 0004. The HSS option is for main only: v2.8.0's Cx code has other problems that were fixed on main after the release (IMPI realm parsing, `tel:` URIs without `+`). |

The UPU patches need `67ea2a25ae` ("sbi: size service-name arrays from OpenAPI_service_name_e"). It is on main, but not in v2.8.0. Without it the UDM's Nspaf request writes past the end of an array in lib/sbi.

### Dependencies between the patches

- 0001 (SMS) stands alone.
- 0002, 0003 and 0004 (UPU) belong together. 0004 applies on top of 0001, because both change the same AMF files. The UPU part of the AMF does not need `sms_over_nas`.
- 0005 (HSS) stands alone.

To get SMS only, apply 0001. To get UPU, apply 0001 to 0004. To get the HSS option only, apply 0005.

## Apply and build

On main:

```sh
git clone https://github.com/open5gs/open5gs.git
cd open5gs
git checkout e89524fd20239847db834310494188647a8dcb6b
git am /path/to/open5gs-extensions/patches/main/*.patch
meson setup build
ninja -C build
```

On v2.8.0:

```sh
git checkout v2.8.0
git cherry-pick 67ea2a25ae      # upstream fix the UPU patches need
git am /path/to/open5gs-extensions/patches/v2.8.0/*.patch
meson setup build
ninja -C build
```

`scripts/apply.sh <open5gs-checkout> main|v2.8.0` does the same steps (checkout, cherry-pick for v2.8.0, `git am`) on a clean checkout.

Build dependencies are the same as for Open5GS itself ([Building Open5GS from Sources](https://open5gs.org/open5gs/docs/guide/02-building-open5gs-from-sources/)). The patches touch `src/amf`, `src/ausf`, `src/udm`, `src/hss` and two sample configs (`configs/open5gs/amf.yaml.in`, `hss.yaml.in`). `lib/` is unchanged.

Other commits on main may need small fixes when you apply the series. The series is rebased from time to time; the commit it applies to is in the table above.

## 1. SMS over NAS with an external SMSF

Open5GS has no SMSF ([open5gs#4362](https://github.com/open5gs/open5gs/issues/4362)) and its AMF answers every registration with "SMS over NAS: not allowed". This patch makes the AMF work with an external SMSF.

What the AMF does with the patch:

- **Registration.** When the UE asks for SMS over NAS, the AMF sends Nsmsf_SMService_Activate (TS 29.540) to an SMSF. It finds the SMSF through the NRF, directly or by delegated discovery through the SCP, as configured for the other NFs. The Registration Accept says "SMS over NAS transport allowed" only after the SMSF answered 201 or 204. If no SMSF answers, the UE is still registered, without SMS (TS 23.502 4.13.3.1).
- **Deregistration.** Nsmsf_SMService_Deactivate.
- **MO SMS.** UL NAS TRANSPORT with payload container type SMS goes to the SMSF as Nsmsf_SMService_UplinkSMS (TS 24.501 5.4.5.2.3, 5.4.5.2.5).
- **MT SMS.** Namf_Communication N1N2MessageTransfer with n1MessageClass SMS becomes a DL NAS TRANSPORT with payload container type SMS. For a UE in CM-IDLE the AMF stores the message, pages the UE and answers 202 ATTEMPTING_TO_REACH_UE (TS 29.518 5.2.2.3.1).
- **Namf_MT.** EnableUEReachability, `PUT .../ue-reachind` (TS 29.518 5.5.2.2). `namf-mt` is added to the AMF's NF profile, and SMSF to its allowed NF types.

lib/sbi has no models for Nsmsf_SMService and Namf_MT, so `src/amf/amf-sms.c` builds and reads those JSON bodies with cJSON.

**Configuration.** Turn it on in `amf.yaml`:

```yaml
amf:
  sms_over_nas: true    # default false
```

With the option off, the AMF behaves as without the patch: no SMSF traffic, "SMS over NAS transport allowed" is never set, and no `namf-mt` service is added. With it on, you need an SMSF that registers at the NRF with NF type SMSF and the service `nsmsf-sms` (API version v2). If the AMF finds no SMSF, the UE is registered without SMS; it is never rejected for it. The UE must request SMS over NAS in its Registration Request.

## 2. UE parameters update (UPU)

The UE parameters update via the UDM control plane (TS 23.502 4.20, TS 33.501 6.15) lets the home network change parameters on the USIM or in the ME over NAS, with no SMS. The AUSF protects the update with KAUSF, and the UE acknowledges it with a MAC that the UDM checks. These patches implement the routing indicator update, which reaches the USIM as a secured packet (TS 31.115) from an SP-AF.

```
 OAM ──POST /upu-oam/v1/{supi}──► UDM
                                   │ 1. Nspaf_SecuredPacket Provide ──► SP-AF (secured packet for the USIM)
                                   │ 2. Nausf_UPUProtection ──────────► AUSF (UPU-MAC-IAUSF, CounterUPU, UPU-XMAC-IUE)
                                   │ 3. Nudm_SDM_Notification am-data "/upuInfo" ──► AMF
                                   │                                                 │ 4. DL NAS TRANSPORT, payload container type 0110 ──► UE
                                   │                                                 │ 5. UL NAS TRANSPORT, type 0110 (UPU-MAC-IUE) ◄─── UE
                                   │ 6. PUT .../nudm-sdm/v2/{supi}/am-data/upu-ack ◄──┘
                                   └ UPU-MAC-IUE compared with UPU-XMAC-IUE
```

- **AUSF (0002).** `POST /nausf-upuprotection/v1/{supi}/ue-upu` (UpuInfo) answers 200 UpuSecurityInfo (TS 29.509 5.4). UPU-MAC-IAUSF (TS 33.501 A.19, FC 0x7B) is computed over the UE parameters update list (TS 24.501 9.11.3.53A), which the AUSF encodes from upuDataList. CounterUPU follows TS 33.501 6.15.2.2: 0x0001 after a new KAUSF, +1 per MAC, 503 COUNTER_WRAP before it would wrap. UPU-XMAC-IUE (A.20, FC 0x7C) is returned when an ack is requested. The AUSF only uses a KAUSF from a completed, successful authentication: during a (re)authentication it answers 409. The counter is stored against SHA-256(KAUSF), so no copy of the key outlives the AUSF's UE context, and it is removed with that context. `nausf-upuprotection` is added to the AUSF's NF profile.
- **UDM (0003).** It runs the procedure: it gets the secured packet from the SP-AF (TS 29.544), asks the AUSF that holds the latest KAUSF for the MACs, sends the SDM notification with upuInfo (upuDataList, upuRegInd, upuAckInd, upuMacIausf, counterUpu, provisioningTime) to the callback of the serving AMF's am-data subscription, and checks the ack. There is one update per SUPI at a time.
- **AMF (0004).** It puts the upuInfo in a DL NAS TRANSPORT and returns the UE's acknowledgement to the UDM as `PUT .../am-data/upu-ack` (AcknowledgeInfo). A UE in CM-IDLE is not paged for an update: the AMF reports `ueNotReachable`.

**Trigger.** TS 23.502 4.20.2 leaves the trigger to the operator. The UDM patch adds an OAM endpoint on the UDM's SBI address. It is not a 3GPP API:

```sh
# start an update: new routing indicator 1234, ask the UE for an ack
curl --http2-prior-knowledge -X POST http://<udm-sbi>:7777/upu-oam/v1/imsi-999700000000001 \
     -H 'content-type: application/json' -d '{"routingId":"1234","ack":true,"reg":false}'
# status of the last update of this SUPI (stage, counterUpu, ackResult ...)
curl --http2-prior-knowledge http://<udm-sbi>:7777/upu-oam/v1/imsi-999700000000001
```

`"tamperMac": true` is a test option: the UDM alters one bit of UPU-MAC-IAUSF, and the UE must then discard the update. The endpoint has no authorization of its own; keep the UDM's SBI address on a trusted network.

**Configuration.** No new options. You need an SP-AF that registers at the NRF with NF type SPAF and the service `nspaf-secured-packet`, and that can build secured packets for your USIMs (their OTA keys and TAR). The UE (or the USIM) must support the UE parameters update.

## 3. Optional `sip:+<MSISDN>@<home domain>` IMPU (HSS, main only)

On main, the HSS adds two public identities per MSISDN to the IMPI's implicit set: `sip:<MSISDN>@<home domain>` and `tel:+<MSISDN>`. With this patch and the option on, it also adds `sip:+<MSISDN>@<home domain>`. The `+` form is the global-number form of a SIP URI for an E.164 number (RFC 3261 19.1.6), and many UEs and CSCFs use it.

The existing identities stay as they are. With the option off, which is the default, nothing changes.

```yaml
hss:
  e164_sip_impu: true    # default false
```

The identity is added at SAR time, like the other two. It is listed in the SAA User-Data, and an LIR for it finds the S-CSCF.

## How the patches were tested

**In the lab, on v2.8.0.** An earlier version of the v2.8.0 series has run in IDNTEQ's lab since December 2026, with:

- [UERANSIM](https://github.com/aligungr/UERANSIM) with our own changes for SMS and the UE parameters update;
- a USIM emulated by [onomondo-uicc](https://github.com/onomondo/onomondo-uicc);
- our own SMSF and SP-AF.

Tests run end to end there:

- registration with SMS over NAS allowed;
- MO and MT SMS between 5G UEs and a 2G network, also with the UE in CM-IDLE (paging);
- OTA through SMS;
- a routing indicator update written to the USIM's EF Routing Indicator by the secured packet, with the UE's acknowledgement verified at the UDM;
- other cases: an altered MAC (the UE discards the update), no ack requested, a SUPI unknown to the SP-AF, a UE in CM-IDLE (not reachable), and a second update while one is running.

The series in this repository differs from the lab version: the fixes from the review below, the `sms_over_nas` option, the OAM endpoint renamed to `/upu-oam/v1/`, and no lab-specific comments.

**This repository's series, 2026-12-30:**

| Check | main + series | v2.8.0 + series |
|---|---|---|
| Build | arm64 and x86-64, no warnings in the changed files | x86-64 |
| Open5GS test suites (`meson test`, MongoDB, each suite on its own) | 27 of 27 pass on arm64 and on x86-64 (unpatched main: 27 of 27) | 15 of 15 pass (unpatched v2.8.0: 15 of 15) |
| Functional check, isolated containers (arm64) | 9 of 9 pass, see below | not run |
| HSS option | Open5GS's VoLTE Cx test with its LIR changed to `sip:+<MSISDN>@<realm>`: passes with `e164_sip_impu: true`, fails without it (no such identity) | n/a |

The functional check ran the patched NRF, SCP, UDR, UDM, AUSF, PCF and AMF with our SMSF and SP-AF, a UERANSIM gNB and UE with our changes, and a soft UICC, in containers with their own network namespace. A small mock stood in for the HLR/SMSC behind the SMSF. It checked:

1. registration with SMS over NAS allowed after the SMSF's Activate 201;
2. MO SMS through UplinkSMS, answered with RP-ACK;
3. MT SMS to a UE in CM-CONNECTED, to a UE in CM-IDLE (paging), and an N1N2MessageTransfer to a UE in CM-IDLE (202, paging, delivery after the Service Request);
4. a UE parameters update without ack (the UE verified UPU-MAC-IAUSF);
5. an update with `tamperMac` (the UE discarded it);
6. an update with ack (UPU-MAC-IUE verified at the UDM);
7. an update to a UE in CM-IDLE (`ue-not-reachable`).

**Reviews.** OpenAI Codex reviewed the patches: three rounds for the AMF SMS patch and three for the UPU patches during the lab work, then one round per patch for this repository. That round found 11 issues:

- SMS: a failed SMSF discovery could reject the registration, and an MT SMS that could not be delivered after a 202 was not reported to the SMSF;
- UDM and AMF: SBI transactions were cleaned up wrongly when the UE context was already gone;
- UDM: an AUSF cached from an earlier update could be used instead of the one with the latest KAUSF, and the notification could go to a subscription other than the serving AMF's;
- AUSF: a KAUSF from an unfinished re-authentication could be used, and counters were kept after the UE context was removed;
- AMF: the notification's resourceId was parsed in a different form than the AMF subscribed with, and other changes in the same notification were dropped;
- HSS: an invalid value for the option turned it on. All were fixed, and a further Codex round checked the fixes. The Open5GS test suite also found that the SMS patch changed the registration of UEs that ask for SMS when no SMSF is deployed; that is why `sms_over_nas` exists and is off by default.

## Limitations

SMS over NAS (0001):

- For a UE in CM-CONNECTED the AMF answers the N1N2MessageTransfer with 200 once the DL NAS TRANSPORT is sent. It does not report a RAN non-delivery (Open5GS has no handler for the NGAP NAS Non Delivery Indication).

UE parameters update (0002 to 0004):

- Only the routing indicator update is implemented: secured packet data (data set type 0001) and the ME routing indicator (0100). Default configured NSSAI update data is refused with 501.
- The UDM does not store an update for a UE that is not registered or not reachable (TS 23.502 4.20.2 steps 1 and 3 say it stays pending). "Not reachable" is final.
- The UDM does not send the step 6a notification of the new routing indicator, and does not change the routing indicator in the UDR.
- The UDM sends the individual upuInfo IEs, not the upuTransparentContainer form.
- The AMF does not page for an update. It keeps one provisioningTime per SUPI, so the UDM allows one update at a time, waits 20 s for the ack, and does not end the wait on an ack that does not verify.
- The UDM checks the 20 s ack window when the next request for that SUPI arrives (a status GET, a new trigger or an ack), not with a timer. Until then the status stays `wait-ack`.
- The OAM trigger is not a 3GPP API and has no authorization.

HSS option (0005):

- It adds the identity for every subscriber. There is no per-subscriber setting.

## Licence

Open5GS is licensed under the GNU Affero General Public License v3.0. These patches modify it and are distributed under the same licence, AGPL-3.0-or-later. See [LICENSE](LICENSE).

## Questions and issues

Open an issue in this repository. Please do not report problems with these patches on the Open5GS tracker.
