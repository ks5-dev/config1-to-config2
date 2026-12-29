# config1-to-config2 — Porting Playbook

Quick reference for the most common porting scenarios.
See `README.md` for full setup and skill descriptions.

---

## Skills overview

| Skill | Purpose |
|-------|---------|
| `/config1-to-config2` | Full porting: config1 patches → config2 changes across all layers |
| `/acdb-compare` | Debug: diff two ACDBs, explain what broke, give QACT fix |
| `/acdb-port` | ACDB porting: GKV discovery from PAL configs + QACT checklist + binary patch |

---

## Scenario 1 — "Port a new board from config1 to config2"

Provide the config1 patches and let the skill work through each layer:

```
/config1-to-config2  Here are the config1 patches for draco-monaco:
                     [paste DT patch]
                     [paste machine driver patch]
                     m4 backends: TERTIARY_MI2S_RX (LPAIF, TERTIARY, SD0),
                                  TERTIARY_MI2S_TX (LPAIF, TERTIARY, SD1),
                                  VA_CODEC_DMA_TX_0 (LPAIF_VA)
                     UCM: max98091, devices: Headphones/Speaker/Receiver/Amic1/Headset/Amic2/Dmic0-5
```

The skill walks through:
1. meta-audioreach blacklist check (usually no change)
2. audioreach-kernel: compatible string, dapm routes, priv_data, link_name verification, dummy DAI formats
3. audioreach-conf: ACDB — produces QACT checklist + binary patch
4. audioreach-pal: resourcemanager.xml + mixer_paths.xml

---

## Scenario 2 — "Only the ACDB — I need the QACT checklist"

```
/acdb-port  New platform: draco-monaco (SoC: qcs8300, codec: max98091)
            Target ACDB: config2/audioreach-conf/qcom/qli/qcs8300/acdbdata/acdb_cal.acdb
            New platform PAL configs: config2/audioreach-pal/configs/qcom/IoT/monaco_draco/
            m4 backends: MI2S-LPAIF-RX-TERTIARY (playback SD0),
                         MI2S-LPAIF-TX-TERTIARY (capture SD1),
                         CODEC_DMA-LPAIF_VA-TX-0 (VA DMIC)
```

The skill produces:
1. Per-GKV comparison (target vs codec-matching reference)
2. QACT checklist per GKV: which ACDB to open, which params to change
3. Binary ACDB with I2S params already patched (CodecDMA GKVs flagged for QACT)

---

## Scenario 3 — "Playback works in config1 but not config2 — ACDB diff"

```
/acdb-compare  ACDB A is broken/acdb_cal.acdb, ACDB B is reference/acdb_cal.acdb.
               PCM LL playback on headphones fails. Help me find what differs.
```

---

## ACDB decision tree

```
New platform porting
        │
        ├─ I2S backends (MI2S-LPAIF-*)?
        │       → Start from same-SoC + same-codec reference ACDB
        │       → Run --patch-i2s with values from m4 DEVICE_SG_ADD
        │       → Verify: only PARAM_ID_I2S_INTF_CFG fields differ
        │
        ├─ CodecDMA backend (CODEC_DMA-LPAIF_VA-*, CODEC_DMA-LPAIF_WSA-*)?
        │       → Check if graph structures match between target and reference
        │         (run --usecase --device comparison, look for "Subgraphs/Modules only in A/B")
        │       → Structures match: use --sync-gkv-from REF.acdb
        │       → Structures differ: QACT required (copy GKV from reference platform)
        │
        └─ GKV missing entirely?
                → QACT required (add GKV from reference platform)
```

---

## Key rules

**GKV selection is a design choice** — the RM XML determines which GKV loads.
If the target has a stub GKV, change the RM XML to use a PAL device that maps
to a GKV that already has a full graph in an available reference ACDB.

**I2S params come from m4, not from another ACDB** — `PARAM_ID_I2S_INTF_CFG`
values (`intf_idx`, `sd_line_idx`, `lpaif_type`) are platform-specific hardware
wiring. Read them from m4 `DEVICE_SG_ADD` params and use `--patch-i2s`.

**back_end_name is derived from m4** — construction rule:
```
MI2S-{LPAIF_INTF_TYPE stripped}-{RX|TX}-{I2S_INTF_TYPE stripped}
Example: LPAIF_INTF_TYPE_LPAIF + I2S_INTF_TYPE_TERTIARY + TERTIARY_MI2S_RX
      →  MI2S-LPAIF-RX-TERTIARY
```

**link_name rewriting** — `audioreach_get_link_name()` in `audioreach_common.c`
rewrites DT `link-name` to PAL `back_end_name` based on DAI ID + link-name
substrings ("HS" → SDR path, "WSA" → WSA path) + `qaif_interface` flag.
Always verify the DT link-name produces the expected back_end_name.

---

## ACDB binary commands quick reference

All commands run from `tools/graph-comp/`:

```bash
# Discover what GKVs exist in an ACDB
python3 -m acdb_compare  ACDB.acdb  --dump-gkvs

# Compare for a specific use case
python3 -m acdb_compare  A.acdb  B.acdb  --usecase PCM_LL_PLAYBACK  --device HEADPHONES

# Patch I2S interface params (values from m4)
python3 -m acdb_compare  BASE.acdb  OUT.acdb  --patch-i2s \
    --lpaif-type 0  --intf-idx 2  --sd-line-rx 1  --sd-line-tx 2  --dry-run
python3 -m acdb_compare  BASE.acdb  OUT.acdb  --patch-i2s \
    --lpaif-type 0  --intf-idx 2  --sd-line-rx 1  --sd-line-tx 2

# Sync codec calibration from reference (same-structure GKVs only)
python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --sync-params-from  REF.acdb  --dry-run
python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --sync-params-from  REF.acdb

# Copy one GKV's calibration from reference (when structures match)
python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --sync-gkv-from  REF.acdb \
    --usecase PCM_RECORD  --device HANDSETMIC
```

---

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `/config1-to-config2` not found | Skill not installed | Run `bash setup.sh` |
| `python3 -m acdb_compare` not found | Not in graph-comp dir | `cd tools/graph-comp` first |
| Many size-mismatch skips in `--sync-params-from` | Different graph structures | Check `--dump-gkvs` for stub GKVs; use QACT |
| `intf_idx` still PRIMARY after `--patch-i2s` | Wrong DAI ID or QAIF platform | Verify link_name in `audioreach_get_link_name()` |
| back_end_name mismatch | DT link-name contains "HS"/"WSA" accidentally | Rename DT link-name to avoid substring match |
| `Subgraphs only in A/B` in comparison | Different graph structures | Cannot binary sync; QACT required |
