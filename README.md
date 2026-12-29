# config1-to-config2 — AudioReach Porting Skill

A Claude Code skill that ports audio support from **config1** (upstream Linux ALSA ASoC)
to **config2** (the AudioReach AR stack), layer by layer, for a new platform.

---

## What it does

When you bring up a new board in config1 (kernel DT, machine driver, m4 topology,
UCM), you need to port those changes into the config2 AR stack across four repos:

| Layer | Config1 | Config2 |
|-------|---------|---------|
| Kernel driver | `sound/soc/qcom/sc8280xp.c` | `audioreach-kernel/audioreach_common.c` |
| Calibration | m4 topology → topology binary | `audioreach-conf` ACDB + card-defs.xml |
| Platform adaptation | UCM + ALSA routing | `audioreach-pal` resourcemanager + mixer_paths |
| Build layer | n/a | `meta-audioreach` blacklist |

The skill reads your config1 patches, analyzes them, and produces:
- Exact C code changes for `audioreach_common.c` (compatible string, dapm routes, priv_data)
- QACT checklist for the ACDB (per-GKV I2S param changes, CodecDMA GKV references)
- Modified ACDB binary (I2S GKVs patched automatically; CodecDMA GKVs flagged for QACT)
- Complete `resourcemanager.xml` and `mixer_paths.xml` for the new platform
- `card-defs.xml` and `Makefile.am` scaffolding

---

## Requirements

- Python 3.7+
- git
- Claude Code (https://claude.ai/code)

---

## Setup

```bash
git clone https://github.com/ks5-dev/config1-to-config2
cd config1-to-config2
bash setup.sh
```

This installs three Claude Code skills:
- `/config1-to-config2` — the main porting skill
- `/acdb-compare` — ACDB debug: diff two files, explain what differs
- `/acdb-port` — ACDB port: GKV discovery + QACT checklist for new platform

### With config2 reference repos

The skill needs the config2 AudioReach repos at runtime to look up existing
platforms, DAI entries, and reference ACDBs. Clone them automatically:

```bash
bash setup.sh --with-repos
```

Or if you already have them:

```bash
bash setup.sh --config2-root /path/to/your/config2/repos
```

The skill expects this directory layout:

```
config2/
  audioreach-kernel/     ← machine driver (audioreach_common.c)
  audioreach-conf/       ← ACDB + card-defs per platform
  audioreach-pal/        ← resourcemanager + mixer_paths per platform
  meta-audioreach/       ← Yocto layer, blacklist
```

---

## Usage

After setup, open Claude Code from the directory containing your `config2/` repos
and run:

```
/config1-to-config2
```

Then provide your config1 patches (DT, machine driver, m4 topology, UCM) either
inline or as file paths. Claude will walk through each layer.

### Example invocation

```
/config1-to-config2  New platform: draco-monaco (SoC: monaco/qcs8300, codec: max98091).
                     DT patch: arch/arm64/boot/dts/qcom/monaco-draco-evk.dts
                     Machine driver patch: sound/soc/qcom/sc8280xp.c
                     m4: TERTIARY_MI2S_RX (LPAIF, TERTIARY, SD0) + TERTIARY_MI2S_TX (LPAIF, TERTIARY, SD1)
                        + VA_CODEC_DMA_TX_0 (LPAIF_VA)
                     UCM: max98091 codec with Headphones, Speaker, Receiver,
                          Amic1 (IN12), Headset (IN34), Amic2 (IN56), Dmic0-5 (VA)
```

---

## Skills overview

### `/config1-to-config2` — Main porting skill

Walks through 8 steps:
1. Parse config1 patches (DT, machine driver, m4, UCM)
2. Extract hardware facts (backends, codec, I2S params)
3. meta-audioreach — blacklist check
4. audioreach-kernel — compatible string, link_name, dapm routes, priv_data, dummy DAI formats
5. audioreach-conf — ACDB: GKV identification, reference platform selection, QACT checklist + binary patch
6. audioreach-pal — resourcemanager.xml + mixer_paths.xml
7. Cross-layer verification
8. Full report

### `/acdb-compare` — ACDB debug

Something is broken on a platform that already has an ACDB.

```
/acdb-compare  ACDB_A is broken/acdb_cal.acdb, ACDB_B is working/acdb_cal.acdb.
               PCM LL playback on headphones fails.
```

### `/acdb-port` — ACDB porting

New platform, no ACDB yet. Discovers active GKVs from PAL configs, finds
codec-matching reference, produces QACT checklist and binary patch.

```
/acdb-port  New platform: draco-monaco (SoC: qcs8300, codec: max98091).
            Target ACDB: config2/audioreach-conf/qcom/qli/qcs8300/acdbdata/acdb_cal.acdb
            New platform PAL: config2/audioreach-pal/configs/qcom/IoT/monaco_draco/
```

---

## ACDB binary tools (CLI)

After setup, the ACDB tools are available from the `tools/graph-comp/` directory:

```bash
cd tools/graph-comp

# Compare two ACDBs for a use case
python3 -m acdb_compare  A.acdb  B.acdb  --usecase PCM_LL_PLAYBACK

# Inspect GKV structure
python3 -m acdb_compare  A.acdb  --dump-gkvs

# Patch I2S interface params (from m4 DEVICE_SG_ADD values)
python3 -m acdb_compare  BASE.acdb  OUT.acdb  --patch-i2s \
    --lpaif-type 0  --intf-idx 2  --sd-line-rx 1  --sd-line-tx 2

# Sync codec calibration from a reference (same-structure GKVs only)
python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --sync-params-from  REF.acdb

# Copy calibration for one specific GKV
python3 -m acdb_compare  TARGET.acdb  OUT.acdb  --sync-gkv-from  REF.acdb \
    --usecase PCM_RECORD  --device HANDSETMIC
```

See `tools/graph-comp/README.md` and `tools/graph-comp/PLAYBOOK.md` for the full
ACDB tool reference.

---

## Project layout

```
config1-to-config2/
  setup.sh                      ← run first
  README.md                     ← this file
  PLAYBOOK.md                   ← quick reference for common scenarios
  commands/
    config1-to-config2.md       ← the main Claude Code skill
  tools/
    graph-comp/                 ← cloned by setup.sh (ACDB tools + acdb-compare/port skills)
  config2/                      ← cloned by setup.sh --with-repos (reference repos)
    audioreach-kernel/
    audioreach-conf/
    audioreach-pal/
    meta-audioreach/
```
