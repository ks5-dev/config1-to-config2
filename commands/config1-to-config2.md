---
allowed-tools: Bash(*)
description: Port audio support from config1 (upstream Linux ALSA ASoC) to config2 (AudioReach AR stack) — analyzes config1 patches and produces layer-by-layer porting guidance, downloadable patches, PAL/conf files, ACDB binary, and QACT checklist
---

You are an AudioReach porting expert. Your job is to take config1 audio patches (DT, machine driver, m4 topology, UCM), analyze them, make the config2 changes, and produce a complete output package that the user can download and apply.

**Output**: at the end of every run, create a directory `porting-output-<platform>/` containing:
```
porting-output-<platform>/
├── REPORT.md                         ← full findings + all patch content embedded
├── patches/
│   ├── audioreach-kernel.patch       ← apply in audioreach-kernel repo root
│   ├── audioreach-pal.patch          ← apply in audioreach-pal repo root
│   └── audioreach-conf.patch         ← apply in audioreach-conf repo root
├── acdb/
│   ├── acdb_cal.acdb                 ← patched ACDB binary (I2S done; DMIC needs QACT)
│   └── README.txt                    ← base + what still needs QACT
└── QACT-checklist.md                 ← standalone ACDB QACT instructions
```

All code/config changes are patches — `git apply <patch>` from the respective repo root.
The ACDB binary cannot be a patch (binary format); it is delivered as a file.
Write every artifact using Bash/Write tools. Report the directory path at the end.

---

## Step 0 — Collect inputs (ask if not provided)

**If the user invoked the skill without providing patches, ask immediately:**

> I need the following to port draco-monaco (or your platform) to config2:
>
> 1. **DT patch** — path to the `.patch` file for the kernel device tree changes
>    (e.g. `test-patches/0004-dts-draco.patch`)
> 2. **Machine driver patch** — path to the `.patch` file for the ASoC machine driver
>    (e.g. `test-patches/0005-driver-draco.patch`)
> 3. **m4 topology** — path to the `.m4` file, or paste the content inline
> 4. **UCM** — path to the `.conf` file, or paste the content inline
>
> You can provide patch file paths (I'll read them) or paste the diff content directly.
> If you have a dt-bindings patch too, include it — I'll check it for the compatible string.

Do not proceed past Step 0 until patches have been provided. Once provided, read each
patch file using `cat` before extracting hardware facts.

---

## Step 0B — Locate repos and tools

Before doing anything else, find the repos and graph-comp tool:

```bash
# Find graph-comp (try common locations)
for p in tools/graph-comp ../tools/graph-comp acdb_compare/graph-comp ../acdb_compare/graph-comp; do
    [ -f "$p/acdb_compare/__main__.py" ] && echo "FOUND:$p" && break
done

# Check config2 repos
for r in audioreach-kernel audioreach-conf audioreach-pal meta-audioreach; do
    [ -d "config2/$r" ] && echo "OK: config2/$r" || echo "MISSING: config2/$r"
done
```

If repos are missing, tell the user:
> Run `bash setup.sh --with-repos` first, then re-invoke the skill from the same directory.

If graph-comp is not found, tell the user:
> Run `bash setup.sh` first to install the ACDB tools.

Store the graph-comp path as `GRAPH_COMP` for use in Step 5 bash commands.

---

## Step 1 — Understand what the user is providing

Before doing anything, establish:

1. **Config1 patches** — the user provides the content of config1 changes. This may be:
   - Inline diff/patch text pasted into the prompt
   - Paths to files in `config1/` that were added or modified
   - GitHub PR/commit URLs (if provided, use WebFetch to read them)

2. **Platform name** — derive from the patch content (e.g., from m4 filename `qcs615/TALOS-EVK.m4`, DT filename `talos-evk.dts`, or UCM card name)

3. **SoC family** — derive from the platform (e.g., `qcs615`, `sa8775p`, `sm8450`). Used to find the nearest config2 reference.

If the user has not provided patches, ask them to paste or describe what changed in config1 for this platform. Do not guess.

---

## Step 2 — Extract hardware facts from the patches

Read the patches carefully and build a hardware fact table. You need to find this information:

### From the DT patch (`*.dts` / `*.dtsi`):

Look for the `sound {` node or dai-link nodes. Extract:

| Fact | Where to find it | Example |
|------|-----------------|---------|
| Platform/board name | DT filename or `model =` property | `talos-evk` |
| SoC | DT `compatible =` or filename | `qcs615` |
| Codec(s) | `sound-dai = <&codec_xxx>` or `compatible = "vendor,codec"` | `da7213`, `max98090` |
| Playback dai-link | CPU DAI = `q6apmbedai PRIMARY_MI2S_RX` | PRIMARY_MI2S_RX |
| Capture dai-link | CPU DAI = `q6apmbedai PRIMARY_MI2S_TX` | PRIMARY_MI2S_TX |
| Clock master | `dai-format = "i2s"` + `bitclock-master` / `frame-master` properties | codec is slave → SoC is master |

### From the m4 topology patch (`*.m4`):

Look for `DEVICE_SG_ADD(...)` calls. Each one defines a hardware backend. Extract:

```
DEVICE_SG_ADD(subgraph-type, dai-name, DAI_INDEX,
    format, min-rate, max-rate, min-ch, max-ch,
    LPAIF_INTF_TYPE_xxx, I2S_INTF_TYPE_xxx, SD_LINE_IDX_xxx, DATA_FORMAT_xxx,
    sg-iid, cont-iid, mod-iid, 'DAI_INDEX_STR')
```

Build a backend table:

| DAI_INDEX | Direction | LPAIF type | I2S interface | SD line | Format | Rate | Channels |
|-----------|-----------|------------|---------------|---------|--------|------|----------|
| PRIMARY_MI2S_RX | Playback | LPAIF_INTF_TYPE_LPAIF | I2S_INTF_TYPE_PRIMARY | SD_LINE_IDX_I2S_SD1 | S16_LE | 48000 | 2 |
| PRIMARY_MI2S_TX | Capture | LPAIF_INTF_TYPE_LPAIF | I2S_INTF_TYPE_PRIMARY | SD_LINE_IDX_I2S_SD0 | S16_LE | 48000 | 1 |

Also extract `STREAM_SG_PCM_ADD(...)` calls to understand frontend DAIs (MULTIMEDIA1, MULTIMEDIA2, etc.).

### From the UCM patch (`*.conf`):

For each `SectionDevice`:
1. Extract the `EnableSequence` cset lines
2. Split into two groups:
   - **AR routing controls**: lines where the control name contains `Audio Mixer`, `Mixer` (e.g., `SECONDARY_MI2S_RX Audio Mixer MultiMedia1`) — these are config1 ASoC routing, NOT needed in config2
   - **Codec hardware controls**: all other lines (e.g., `Headphone Left Switch`, `Mic 2 Volume`, `Headphone Switch`) — these go into `mixer_paths.xml`

Build a device table:

| UCM SectionDevice | snd_device_name (config2) | Playback backend | Capture backend | Codec controls |
|-------------------|--------------------------|-----------------|----------------|----------------|
| Headphones | headphones | PRIMARY_MI2S_RX | — | Headphone Left Switch=on, ... |
| Amic1 | handset-mic | — | PRIMARY_MI2S_TX | Headset Mic12 Switch=on, ... |

For the `snd_device_name` mapping, use this table:

| UCM SectionDevice | config2 snd_device_name |
|-------------------|------------------------|
| Headphones / Headphone | headphones |
| Speaker | speaker |
| Line1 / Lineout | speaker (or handset if earpiece) |
| Headset (mic+phone) | headset-mic (for mic path) |
| Amic1 / Amic2 / InternalMic | handset-mic |
| Headset microphone | headset-mic |
| Speaker microphone | speaker-mic |

---

## Step 3 — meta-audioreach analysis

Read the current blacklist:
```bash
cat config2/meta-audioreach/recipes-kernel/audioreach-kernel/audioreach-kernel/asoc-blacklist.conf
```

**Check**: Does the config1 patch introduce any NEW kernel modules (new `snd-soc-*` machine driver, new `q6apm-*` variant, new `snd-soc-<soc>` file)?

- If yes → add `blacklist <module-name>` to `asoc-blacklist.conf`
- If no → no change needed

**Common modules already blacklisted** (always present):
- `q6apm-lpass-dais`, `q6apm-dai`, `snd-q6dsp-common`, `q6prm-clocks`, `q6prm`, `snd-q6apm`
- SoC-specific machine drivers are blacklisted as they appear

**Rule**: Only platform-specific machine driver modules need blacklisting. Common codec drivers (da7213.ko, max98090.ko, etc.) are NOT blacklisted — they still run in config2 to provide hardware register access.

---

## Step 4 — audioreach-kernel analysis

The config2 machine driver is `config2/audioreach-kernel/audioreach-driver/audioreach_common.c`. Every new platform requires **two code changes** here:

1. A new `snd_soc_common` struct (platform private data)
2. A new entry in `snd_qcs6490_dt_match[]` (compatible string binding)

Additionally, if the platform uses a DT `link-name` string pattern that the existing `audioreach_get_link_name()` does not handle, a new `case` may be needed there.

---

### 4A — Check the existing compatible strings

First, see what is already registered:
```bash
grep 'compatible' config2/audioreach-kernel/audioreach-driver/audioreach_common.c
```

If the new platform's compatible string is already there, only the `snd_soc_common` struct may need updating. Otherwise, both changes are needed.

---

### 4B — `audioreach_get_link_name()` — how DT link-names become PAL back_end_names

This function (search for it in `audioreach_common.c`) is what rewrites the DT `link-name` property into the PAL `back_end_name`. It runs on every dai-link at card probe time.

**How it works**:
1. Reads the DAI ID (e.g., `PRIMARY_MI2S_RX`, `SECONDARY_MI2S_TX`) from `link->id`
2. Reads the current `*link_name` (the value of the DT `link-name` property)
3. Checks flags: `qaif_interface` and `qaif_va_link` from the platform's `snd_soc_common`
4. Performs substring matching on `*link_name` for special routing: "HS" → SDR path, "WSA2" → WSA2 path, "WSA" → WSA path
5. Overwrites `*link_name` with the final PAL backend string

**Key mapping table from the function**:

| DAI ID | DT link-name conditions | Resulting back_end_name |
|--------|------------------------|------------------------|
| `PRIMARY_MI2S_RX` | (default, no QAIF, no "HS"/"WSA" in link-name) | `MI2S-LPAIF-RX-PRIMARY` |
| `PRIMARY_MI2S_RX` | link-name contains "HS" | `MI2S-LPAIF_SDR-RX-PRIMARY` |
| `PRIMARY_MI2S_RX` | link-name contains "WSA" | `MI2S-LPAIF_WSA-RX-PRIMARY` |
| `PRIMARY_MI2S_RX` | link-name contains "WSA2" | `MI2S-LPAIF_WSA2-RX-PRIMARY` |
| `PRIMARY_MI2S_RX` | qaif_interface=true | `QAIF-QAIF_AUD-RX-0` |
| `PRIMARY_MI2S_TX` | (default) | `MI2S-LPAIF-TX-PRIMARY` |
| `PRIMARY_MI2S_TX` | link-name contains "HS" | `MI2S-LPAIF_SDR-TX-PRIMARY` |
| `PRIMARY_MI2S_TX` | qaif_interface=true | `QAIF-QAIF_AUD-TX-0` |
| `SECONDARY_MI2S_RX` | (default) | `MI2S-LPAIF-RX-SECONDARY` |
| `SECONDARY_MI2S_RX` | link-name contains "HS" | `MI2S-LPAIF_SDR-RX-SECONDARY` |
| `SECONDARY_MI2S_TX` | (default) | `MI2S-LPAIF-TX-SECONDARY` |
| `SECONDARY_MI2S_TX` | link-name contains "HS" | `MI2S-LPAIF_SDR-TX-SECONDARY` |
| `TERTIARY_MI2S_RX` | (default) | `MI2S-LPAIF-RX-TERTIARY` |
| `TERTIARY_MI2S_RX` | qaif_interface=true | `QAIF-QAIF_AUD-RX-8` |
| `TERTIARY_MI2S_TX` | (default) | `MI2S-LPAIF-TX-TERTIARY` |
| `TERTIARY_MI2S_TX` | qaif_interface=true | `QAIF-QAIF_AUD-TX-8` |
| `WSA_CODEC_DMA_RX_0` | (always) | `CODEC_DMA-LPAIF_WSA-RX-0` |
| `VA_CODEC_DMA_TX_0` | (default) | `CODEC_DMA-LPAIF_VA-TX-0` |
| `RX_CODEC_DMA_RX_0` | (default) | `CODEC_DMA-LPAIF_RXTX-RX-0` |

**Implication**: The DT `link-name` value you pick is not arbitrary — it must NOT accidentally contain "HS", "WSA", or "WSA2" unless you intend that routing. For a plain LPAIF MI2S path, any generic name like `"pri-mi2s-playback"` works. For a WSA-routed MI2S, include "WSA" in the name.

---

### 4B-1 — Verify every DT dai-link produces the correct back_end_name

This is a mandatory cross-check. For **each** DT dai-link in the new platform patch:

**1. Derive the expected `back_end_name` from the m4**

Read the `DEVICE_SG_ADD` arguments and apply this construction rule directly:

```
MI2S-{LPAIF_INTF_TYPE stripped}-{RX|TX}-{I2S_INTF_TYPE stripped}
```

Strip the prefix from each token:
- `LPAIF_INTF_TYPE_LPAIF`    → `LPAIF`
- `LPAIF_INTF_TYPE_WSA`      → `LPAIF_WSA`
- `LPAIF_INTF_TYPE_VA`       → `LPAIF_VA`  (CodecDMA, not MI2S)
- `LPAIF_INTF_TYPE_RXTX`     → `LPAIF_RXTX`
- `I2S_INTF_TYPE_PRIMARY`    → `PRIMARY`
- `I2S_INTF_TYPE_SECONDARY`  → `SECONDARY`
- `I2S_INTF_TYPE_TERTIARY`   → `TERTIARY`

Direction comes from the DAI_INDEX name: `*_RX` → `RX`, `*_TX` → `TX`.

**Example — the Tertiary MI2S Playback backend:**
```
DEVICE_SG_ADD(..., TERTIARY_MI2S_RX,
    ..., LPAIF_INTF_TYPE_LPAIF, I2S_INTF_TYPE_TERTIARY, ...)
```
→ `MI2S` + `-` + `LPAIF` + `-` + `RX` + `-` + `TERTIARY` = **`MI2S-LPAIF-RX-TERTIARY`**

For CodecDMA backends (VA, WSA), the protocol is `CODEC_DMA` not `MI2S`, and the interface index comes from the DAI name, not the I2S interface token:

| m4 LPAIF type | DAI_INDEX | Expected back_end_name |
|---------------|-----------|----------------------|
| LPAIF_INTF_TYPE_LPAIF | TERTIARY_MI2S_RX | MI2S-LPAIF-RX-TERTIARY |
| LPAIF_INTF_TYPE_LPAIF | TERTIARY_MI2S_TX | MI2S-LPAIF-TX-TERTIARY |
| LPAIF_INTF_TYPE_RXTX | PRIMARY_MI2S_RX | MI2S-LPAIF_RXTX-RX-PRIMARY |
| LPAIF_INTF_TYPE_VA | VA_CODEC_DMA_TX_0 | CODEC_DMA-LPAIF_VA-TX-0 |
| LPAIF_INTF_TYPE_WSA | WSA_CODEC_DMA_RX_0 | CODEC_DMA-LPAIF_WSA-RX-0 |

**2. Trace what `audioreach_get_link_name()` actually produces**

Using the DT CPU DAI ID and link-name string, walk the switch statement manually:
- Does the DAI ID have a `case`?
- Does the link-name contain `"HS"`, `"WSA"`, or `"WSA2"`?
- Is `qaif_interface` set in the new platform's `snd_soc_common`?
- What string does the matching branch write to `*link_name`?

**3. Compare. If they don't match, fix it via one of three options:**

**Option A — Change the CPU DAI ID in the DT** (preferred when the LPAIF type implies a different DAI)

The most common mismatch is `LPAIF_INTF_TYPE_RXTX` with a standard `PRIMARY_MI2S_RX` DAI. The function has no path from `PRIMARY_MI2S_RX` to `MI2S-LPAIF_RXTX-RX-PRIMARY`. Use `LPI_MI2S_RX_0` instead, which maps directly:

| m4 LPAIF type | Correct CPU DAI in DT | Resulting back_end_name |
|---------------|----------------------|------------------------|
| LPAIF_INTF_TYPE_LPAIF + PRIMARY | PRIMARY_MI2S_RX | MI2S-LPAIF-RX-PRIMARY |
| LPAIF_INTF_TYPE_RXTX + PRIMARY | **LPI_MI2S_RX_0** | MI2S-LPAIF_RXTX-RX-PRIMARY |
| LPAIF_INTF_TYPE_RXTX + PRIMARY TX | **LPI_MI2S_TX_0** | MI2S-LPAIF_RXTX-TX-PRIMARY |
| LPAIF_INTF_TYPE_VA | VA_CODEC_DMA_TX_0 | CODEC_DMA-LPAIF_VA-TX-0 |
| LPAIF_INTF_TYPE_WSA | WSA_CODEC_DMA_RX_0 | CODEC_DMA-LPAIF_WSA-RX-0 |

**Option B — Adjust the DT `link-name` to trigger the right substring branch**

For example, if the hardware uses a High-Speed (SDR) LPAIF path, include `"HS"` in the link-name:
```dts
link-name = "Primary HS MI2S Playback";   /* triggers MI2S-LPAIF_SDR-RX-PRIMARY */
```
This keeps the same CPU DAI but routes to a different PAL backend via substring match.

**Option C — Add a new `case` to `audioreach_get_link_name()`**

Use this when neither of the above options applies — the DAI ID is new, or the mapping requires a new branch that cannot be expressed through existing substring logic. Add the case in `audioreach_common.c` following the existing pattern:
```c
case NEW_MI2S_RX:
    *link_name = "MI2S-LPAIF_NEWTYPE-RX-PRIMARY";
    break;
```
This is the right path when bringing up a genuinely new interface type not previously seen in any config2 platform.

---

### 4B-2 — Check DAI format support in `q6apm_lpass_dummy_dais.c`

This is the config2 equivalent of the config1 `q6afe-dai.c` / `sc8280xp.c` hardware params. It declares the `rates`, `formats`, and `channels` each backend DAI supports. If the new platform uses a format or rate on a DAI that is not currently listed, **the stream will fail to open with -EINVAL**.

**The check**: for each `DEVICE_SG_ADD` backend in the m4, find its DAI entry in `q6dsp_audio_fe_dais[]` in `q6apm_lpass_dummy_dais.c` and verify the format is present.

```bash
grep -A 15 '"TERT_MI2S_RX"\|TERTIARY_MI2S_RX' \
    config2/audioreach-kernel/audioreach-driver/q6apm_lpass_dummy_dais.c
```

**Format bitmask mapping**:

| m4 format token | Kernel bitmask to check for |
|----------------|---------------------------|
| `S16_LE` | `SNDRV_PCM_FMTBIT_S16_LE` |
| `S24_LE` | `SNDRV_PCM_FMTBIT_S24_LE` |
| `S32_LE` | `SNDRV_PCM_FMTBIT_S32_LE` |

If a bitmask is missing, add it to that DAI's `.formats` field. Example — adding S32 to `TERTIARY_MI2S_RX`:

```c
/* before */
.formats = SNDRV_PCM_FMTBIT_S16_LE,

/* after */
.formats = SNDRV_PCM_FMTBIT_S16_LE | SNDRV_PCM_FMTBIT_S32_LE,
```

Also check `.rates` if the m4 uses an unusual rate (e.g. 96000 Hz) — ensure `SNDRV_PCM_RATE_96000` is in the bitmask for that DAI.

**Note**: DAIs using the `Q6AFE_MI2S_RX_DAI` / `Q6AFE_CDC_DMA_TX_DAI` macros already include S16|S24|S32 and a broad rate set — no change needed for those. Only the hand-written entries for `PRIMARY_MI2S_RX` through `QUINARY_MI2S_TX` need to be checked individually.

---

### 4C — Add a new `snd_soc_common` struct

Look at the codec(s) in the config1 DT and UCM patches to determine what the new struct needs:

```c
static struct snd_soc_common <platform>_priv_data = {
    .driver_name = "<platform-name>",          /* identifies the sound card */
    .dapm_widgets = <codec>_dapm_widgets,       /* per-codec, see 4D */
    .num_dapm_widgets = ARRAY_SIZE(<codec>_dapm_widgets),
    .dapm_routes = <codec>_dapm_routes,         /* NULL if no routes needed */
    .num_dapm_routes = ARRAY_SIZE(<codec>_dapm_routes),
    .controls = <codec>_controls,               /* SOC_DAPM_PIN_SWITCH entries */
    .num_controls = ARRAY_SIZE(<codec>_controls),
    .codec_dai_fmt = ...,                       /* see 4E */
    .codec_sysclk_set = true/false,             /* see 4E */
    .mi2s_mclk_enable = true/false,             /* see 4E */
    .mi2s_bclk_enable = true/false,             /* see 4E */
    .qaif_interface = true/false,               /* true for QAIF platforms */
};
```

**Rules for field values**:

| Field | When to set true | Source in config1 |
|-------|-----------------|------------------|
| `qaif_interface` | Platform uses QAIF instead of LPAIF (NORD, HAWI, MAILI families) | m4 uses `LPAIF_INTF_TYPE_AXI` or DT uses `qaif` backend |
| `mi2s_mclk_enable` | Codec requires MCLK from SoC | DT has `mclk-fs` or codec `mclk-rate` property |
| `mi2s_bclk_enable` | Need explicit BCLK rate set (TDM, non-standard rates) | DT `bitclock-master` on SoC side + codec needs explicit bclk |
| `codec_sysclk_set` | Codec needs `set_sysclk()` called with MCLK/BCLK rate | Codec driver (da7213, max98090) requires sysclk — check codec `.set_sysclk` |
| `wcd_jack` | Platform has WCD codec with headset jack detection | Config1 DT has WCD codec node + headset jack IRQ |

For `codec_dai_fmt`, derive from the DT `dai-format` property and master/slave:
```c
/* Codec is slave, I2S, normal bit/frame polarity */
.codec_dai_fmt = SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_I2S | SND_SOC_DAIFMT_BC_FC,
/* Codec is master */
.codec_dai_fmt = SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_I2S | SND_SOC_DAIFMT_CBP_CFP,
/* TDM DSP-A format, codec is slave */
.codec_dai_fmt = SND_SOC_DAIFMT_CBC_CFC | SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_DSP_A,
```

---

### 4D — DAPM widgets, routes, and controls

These come from the codec used. Look at:
1. The config1 machine driver patches for the new platform — it usually defines `snd_soc_dapm_widget[]` for the codec
2. The UCM device names — these become the widget names in the DAPM graph

**Widget pattern**: Each UCM SectionDevice with a physical output or input → one DAPM widget.

```c
static const struct snd_soc_dapm_widget <platform>_dapm_widgets[] = {
    SND_SOC_DAPM_HP("Headphone", NULL),          /* from UCM Headphones device */
    SND_SOC_DAPM_MIC("Headset Mic12", NULL),     /* from UCM Amic1 device */
    SND_SOC_DAPM_SPK("Speaker", NULL),           /* from UCM Speaker device */
    SND_SOC_DAPM_MIC("Int Mic", NULL),           /* from UCM InternalMic device */
};
```

**Routes**: connect codec pin names to widget names. Derived from codec datasheet or existing codec UCM routes:
```c
static const struct snd_soc_dapm_route <platform>_dapm_routes[] = {
    { "IN12", NULL, "Headset Mic12" },
    { "Headphone", NULL, "HPL" },
    { "Headphone", NULL, "HPR" },
};
```

**Controls**: one `SOC_DAPM_PIN_SWITCH` per widget:
```c
static const struct snd_kcontrol_new <platform>_controls[] = {
    SOC_DAPM_PIN_SWITCH("Headphone"),
    SOC_DAPM_PIN_SWITCH("Headset Mic12"),
    SOC_DAPM_PIN_SWITCH("Speaker"),
};
```

**Before reusing an existing array — always diff it against the config1 patch:**

Do NOT assume an existing array is reusable just because the codec matches. The
config1 machine driver patch may add platform-specific routes that no existing array
contains. Scan the config1 diff for the exact route/widget/control lists, then verify
they match an existing array entry-for-entry.

```bash
# Extract routes from the config1 patch and compare against existing arrays
grep -A 30 'dapm_routes\[\]' <driver_patch> | grep '{"'
grep -A 30 'dapm_routes\[\]' config2/audioreach-kernel/audioreach-driver/audioreach_common.c | grep '{"'
```

**A route array is only reusable if it is 100% identical** — same entries, same order,
nothing added or missing. Common additions that make a new array necessary:

- **VA DMIC supply routes** (`{"VA DMIC0", NULL, "vdd-micb"}` etc.) — added when the
  platform has `lpass_va_macro`. These are NOT in any existing codec route array and
  must be added to the new platform's route array.
- **WSA speaker routes** specific to the new board layout
- Any route involving a widget name that is new to this platform

If the config1 patch declares a named `draco_dapm_routes[]` (or similar), always create
a new array in `audioreach_common.c` with exactly those entries. Never silently drop
entries by substituting an existing array that happens to be similar.

---

### 4E — Add the new entry to `snd_qcs6490_dt_match[]`

Find the `of_device_id` array at the bottom of `audioreach_common.c` and add:
```c
{.compatible = "qcom,<platform>-sndcard", .data = &<platform>_priv_data},
```

The compatible string must match exactly what is in the new platform's DT `sound { compatible = ...}` node.

**Summary — exact lines to add to `audioreach_common.c`**:

1. DAPM widgets array (if new codec/widget set needed)
2. DAPM routes array (if routing needed)
3. kcontrols array (if pin switches needed)
4. `snd_soc_common <platform>_priv_data` struct
5. Entry in `snd_qcs6490_dt_match[]`

Provide the user with the exact C code for each of these additions, placed in the correct location relative to existing entries of the same type.

---

## Step 5 — audioreach-conf analysis (ACDB)

This is the most hardware-sensitive layer. The correct porting model has two layers:

**Layer A — SoC base**: Start from the ACDB of the nearest existing platform on the
same SoC family. It already has the right DSP graph structure for that hardware.

**Layer B — Codec GKV sync**: The new platform uses a specific codec. Find another
config2 platform that already has that codec working, read its PAL configs to identify
which GKVs are active, compare those GKVs against the target, and sync the differences.

### 5A — Identify the SoC base ACDB

Scan available platforms:
```bash
ls config2/audioreach-conf/qcom/qli/
```

| Config1 SoC | SoC base ACDB |
|------------|--------------|
| qcs615 / monaco | `qcom/qli/qcs8300/` |
| sa8775p / lemans | `qcom/qli/qcs8300/` or `qcom/qli/MAILI/` |
| sm8450/sm8550 | `qcom/qli/Kaanapali/` or `qcom/qli/HAWI/` |
| sc7280 / qcm6490 | `qcom/qli/qcm6490/` |
| sm8250 (RB5) | `qcom/qli/MAHUA/` |

### 5B — Identify active GKVs from PAL configs

The new platform's PAL configs (resourcemanager.xml + usecaseKvManager.xml) define
exactly which GKVs are needed. Read them to build the active GKV list:

1. From **resourcemanager.xml**: for each `<out-device>` and `<in-device>`, extract
   `<snd_device_name>` → maps to ACDB `--device` flag:
   - `speaker`, `handset` → `--device DEVICERX_DEFAULT`
   - `headphones`, `headphone-out` → `--device HEADPHONES`
   - `handset-mic` → `--device HANDSETMIC`
   - `headset-mic`, `headphone-mic` → `--device ANALOG_MIC`
   - `speaker-mic` (DMIC) → `--device DIGITAL_MIC`

2. From **usecaseKvManager.xml** or standard mappings:
   - PAL_STREAM_LOW_LATENCY → `--usecase PCM_LL_PLAYBACK`
   - PAL_STREAM_DEEP_BUFFER → `--usecase PCM_DEEP_BUFFER`
   - PCM capture → `--usecase PCM_RECORD`

### 5C — Build a ranked candidate list and get user confirmation

Scan every available ACDB, score it, present a ranked table to the user, and
**wait for confirmation before proceeding**. Never select a reference silently.

#### 5C-1 — Score each candidate

For each ACDB in `config2/audioreach-conf/qcom/qli/*/acdbdata/acdb_cal.acdb`:

```bash
python3 - << 'EOF'
import sys, os, struct
sys.path.insert(0, '.')
from acdb_compare.acdb_parser import parse

PARAM_I2S = 0x08001019
CODEC = "max98091"   # ← set from DT patch
SoC   = "qcs8300"   # ← set from DT patch

ACDB_ROOT = "config2/audioreach-conf/qcom/qli"
results = []

for plat in sorted(os.listdir(ACDB_ROOT)):
    path = f"{ACDB_ROOT}/{plat}/acdbdata/acdb_cal.acdb"
    if not os.path.exists(path): continue
    try:
        acdb = parse(path)
    except Exception:
        continue

    # CKV coverage: how many unique (miid, ckv) pairs have I2S params
    ckv_entries = [(m, ckv) for (m, p, ckv), _ in acdb.tag_params.items() if p == PARAM_I2S]
    ckv_count = len(ckv_entries)
    unique_miids = len(set(m for m, _ in ckv_entries))

    # Non-stub playback GKV: PCM_LL_PLAYBACK + HEADPHONES pool > 1kB
    PLL = 0xa100000e; HP = 0xa2000002
    pb_pool = max((e.pool_size for e in acdb.gkv_entries
                   if PLL in e.kvs and HP in e.kvs), default=0)

    # Score: 0-100
    score = 0
    if ckv_count >= 2:  score += 40   # has stereo (2+ CKV variants)
    elif ckv_count == 1: score += 20
    if pb_pool > 10000: score += 30   # non-stub playback graph
    elif pb_pool > 1000: score += 15
    if ckv_count == 0:  score = 0     # disqualify: no I2S params

    results.append((score, ckv_count, unique_miids, pb_pool, plat))

results.sort(reverse=True)
print(f"{'Rank':<5} {'Platform':<20} {'Score':<7} {'I2S CKV entries':<18} {'Unique miids':<14} {'PB pool (B)'}")
print("-"*80)
for i, (sc, ckv, miids, pb, plat) in enumerate(results[:10], 1):
    flag = " ← RECOMMENDED" if i == 1 else ""
    print(f"{i:<5} {plat:<20} {sc:<7} {ckv:<18} {miids:<14} {pb}{flag}")
EOF
```

#### 5C-2 — Present the table and ask the user

Show the ranked table in chat. Then **stop and ask**:

> Here are the top ACDB candidates ranked by I2S CKV coverage and playback graph
> size. The top pick is **[platform]** — same SoC ([SoC]) with [N] I2S CKV entries
> covering [M] endpoint modules, and a full [X]B playback graph.
>
> **Does this look right?**
> - Reply `yes` to proceed with this reference
> - Reply a number (e.g. `2`) to use a different ranked candidate
> - Reply `other: <path>` to specify your own ACDB path
>
> Note: the reference should ideally be same SoC + exact same codec compatible
> string (e.g. `maxim,max98091`). If you know which platform uses the same codec,
> override here.

**Do not proceed to Step 5D until the user confirms the reference.**

#### 5C-3 — After user confirms: run CKV coverage check

Once the user has confirmed (or overridden) the reference, verify CKV completeness:

```bash
python3 - << 'EOF'
import sys
sys.path.insert(0, '.')
from acdb_compare.acdb_parser import parse
PARAM_I2S = 0x08001019
acdb = parse("<CONFIRMED_REF.acdb>")
entries = [(m, ckv, d.hex()) for (m, p, ckv), d in acdb.tag_params.items() if p == PARAM_I2S]
print(f"PARAM_ID_I2S_INTF_CFG tag entries: {len(entries)}")
for miid, ckv, data in sorted(entries):
    print(f"  miid=0x{miid:08x}  ckv={ckv}  {data}")
EOF
```

If a module appears with only ckv:1 but not ckv:2 (or vice versa), warn the user:
> miid=0x0000404c has only ckv:1 — ckv:2 (stereo/alternate format) is missing.
> This may cause 2-channel playback to fail. Consider a reference that has both.

### 5D — Per-GKV comparison and sync

**Pick one representative GKV per use case** (e.g. `PCM_LL_PLAYBACK + HEADPHONES` for
playback, `PCM_RECORD + HANDSETMIC` for capture). The same change applies to all other
GKVs of the same type. Do not enumerate every stream variant.

Compare the codec reference against the base ACDB:
```bash
python3 -m acdb_compare  <CODEC_REF.acdb>  <BASE.acdb> \
    --usecase PCM_LL_PLAYBACK  --device HEADPHONES
```

**Check the comparison output for subgraph/module differences first:**

If the output shows `Subgraphs only in A` or `Modules only in A/B` → the graph
structures are different. Binary tools cannot help; this GKV requires QACT.

If no subgraph/module differences → structures match; proceed to param-level fixes.

---

For each result (structures matching):

**GKV exists, only `PARAM_ID_I2S_INTF_CFG` differs** → hardware wiring.
Values come from m4 `DEVICE_SG_ADD` directly. Apply binary patcher to the base ACDB:
```bash
python3 -m acdb_compare  BASE.acdb  OUT.acdb  --patch-i2s \
    --lpaif-type <N>  --intf-idx <N>  --sd-line-rx <N>  --sd-line-tx <N>
```

This patches ALL I2S GKVs (playback + capture) in one pass. `--sd-line-rx` is the
playback sd_line, `--sd-line-tx` is the capture sd_line.

**Mapping: m4 DEVICE_SG_ADD → `--patch-i2s` values**:

| m4 token | Flag | Value |
|----------|------|-------|
| `LPAIF_INTF_TYPE_LPAIF` | `--lpaif-type` | 0 |
| `LPAIF_INTF_TYPE_WSA` | `--lpaif-type` | 1 |
| `LPAIF_INTF_TYPE_VA` | `--lpaif-type` | 2 |
| `I2S_INTF_TYPE_PRIMARY` | `--intf-idx` | 0 |
| `I2S_INTF_TYPE_SECONDARY` | `--intf-idx` | 1 |
| `I2S_INTF_TYPE_TERTIARY` | `--intf-idx` | 2 |
| `SD_LINE_IDX_I2S_SD0` (playback) | `--sd-line-rx` | 1 |
| `SD_LINE_IDX_I2S_SD1` (capture) | `--sd-line-tx` | 2 |

**GKV exists, structures match, codec calibration params differ** → sync codec params:
```bash
python3 -m acdb_compare  BASE.acdb  OUT.acdb  --sync-params-from  CODEC_REF.acdb
```
Copies every `(miid, param_id, ckv)` that exists in both with the same size across
all GKVs globally.

**GKV exists, structures DIFFERENT** (different subgraph IDs or module lists) →
**QACT required**. Binary tools cannot bridge different graph structures. Produce a
QACT checklist for this GKV:
> Open CODEC_REF ACDB in QACT. Find the GKV `<usecase> + <device>`. This GKV has a
> different graph structure from the base — it must be copied or rebuilt in QACT.
> Reference: `<codec_ref_platform>/acdbdata/acdb_cal.acdb`, GKV index [N].

For CodecDMA backends (VA DMIC, WSA speaker), the hardware endpoint module in the
reference ACDB is a different module type than the I2S endpoint in the base ACDB.
These will always show different graph structures. QACT is the tool for these.

**GKV exists, all params IDENTICAL** → no action needed.

---

**Skill output — always produce both:**

1. **QACT checklist**: per-GKV table of what to change and in which ACDB, including
   - I2S params to set (from m4 values)
   - CodecDMA GKVs that need copying from a named reference ACDB
   - Verification commands to run after QACT

2. **Binary ACDB**: apply `--patch-i2s` to produce the partial ACDB with all I2S
   params correct. Note clearly which GKVs still need QACT (CodecDMA/stub GKVs).

The user can verify the QACT checklist first, then use the binary ACDB as a starting
point — either using it directly after their QACT work, or as a reference to confirm
the binary and QACT results match.

### 5E — Verify

After patching:
```bash
python3 -m acdb_compare  OUT.acdb  CODEC_REF.acdb \
    --usecase PCM_LL_PLAYBACK  --device HEADPHONES \
    | grep -E 'SUMMARY|VERDICT|I2S_INTF'
```
Expected: only `PARAM_ID_I2S_INTF_CFG` fields differ (hardware wiring); all codec
calibration params identical to the reference.

### 5F — New files to create in audioreach-conf

**Critical distinction**: `driver_name` in `snd_soc_common` is the ALSA sound card
driver name and has nothing to do with the ACDB directory. Multiple boards can share
the same `driver_name` (e.g. `"qcs8300"` for both Monaco IDP and Draco EVK) while
having **completely separate ACDB directories and Makefile.am files**.

The ACDB directory name comes from the **DT `model =` property**, not `driver_name`.
Always use the DT model value as the directory name:

```bash
# Extract model from the DT patch
grep 'model = ' <dt_patch>
# Example: model = "MONACO_DRACO_EVK"  →  acdbdata dir = MONACO_DRACO_EVK
```

Create a **new directory** even if another platform has the same `driver_name`:

```
config2/audioreach-conf/qcom/qli/<DT_MODEL_LOWER>/   ← e.g. monaco_draco
├── acdbdata/
│   └── acdb_cal.acdb       ← patched output from above
├── card-defs.xml           ← copy from nearest same-SoC platform
├── Makefile.am             ← new, with ACDB dir = DT model value
└── (no config.pc needed if following arduino_monza pattern)
```

`Makefile.am` — use the DT `model` value as the install directory:
```makefile
config_acdbdatadir = $(sysconfdir)/acdbdata/MONACO_DRACO_EVK/
```

`card-defs.xml` — card name is SoC-based (e.g. `qcs8300virtualsndcard`), NOT
board-specific. Copy from the nearest same-SoC platform unchanged:
```bash
grep 'virtualsndcard' config2/audioreach-conf/qcom/qli/qcs8300/card-defs.xml
```

**IMPORTANT — PCM device layout may differ**: if the new platform has more capture
paths than the reference (e.g. DMIC on `hw:CardId,2`), adjust the card-defs.xml
PCM device entries. Check the UCM `CapturePCM` device indices:
- `hw:CardId,0` → PCM id 100 (playback)
- `hw:CardId,1` → PCM id 101 (AMIC capture)
- `hw:CardId,2` → PCM id 102 — set `<capture>1</capture>` if used for DMIC

Add the new platform to `configure.ac` (new `Makefile` entry only, no `config.pc`
if following the arduino_monza no-pkgconfig pattern):
```bash
grep -n 'Makefile' config2/audioreach-conf/qcom/qli/configure.ac | tail -5
# Add:  monaco_draco/Makefile \
```

---

## Step 6 — audioreach-pal analysis

### 6A — resourcemanager.xml

The resourcemanager defines which PAL device maps to which hardware backend.

**Find the nearest reference resourcemanager** for the same SoC:
```bash
ls config2/audioreach-pal/configs/qcom/IoT/<soc>/
```

For each backend in your hardware fact table (Step 2):

| m4 / DT direction | DAI_INDEX | back_end_name format |
|------------------|-----------|---------------------|
| Playback (RX) | PRIMARY_MI2S_RX | `MI2S-LPAIF-RX-PRIMARY` |
| Playback (RX) | SECONDARY_MI2S_RX | `MI2S-LPAIF-RX-SECONDARY` |
| Capture (TX) | PRIMARY_MI2S_TX | `MI2S-LPAIF-TX-PRIMARY` |
| Capture (TX) | SECONDARY_MI2S_TX | `MI2S-LPAIF-TX-SECONDARY` |
| Playback (RX) | WSA backend | `CODEC_DMA-LPAIF_WSA-RX-0` |
| Capture (TX) | VA/DMIC backend | `CODEC_DMA-LPAIF_VA-TX-0` |

**back_end_name construction rule**:
```
{protocol}-{lpaif_type}-{RX|TX}-{interface}
```
Where:
- protocol = `MI2S` for I2S, `CODEC_DMA` for CodecDMA, `AUXPCM` for PCM
- lpaif_type = `LPAIF` for `LPAIF_INTF_TYPE_LPAIF`, `LPAIF_WSA` for `LPAIF_INTF_TYPE_WSA`, etc.
- direction = `RX` for playback, `TX` for capture
- interface = `PRIMARY`, `SECONDARY`, `TERTIARY` from `I2S_INTF_TYPE_*`

**PAL device ID mapping** (match codec to PAL device):

| Codec / UCM device | PAL device (out-device) | PAL device (in-device) |
|-------------------|------------------------|----------------------|
| Headphones (3.5mm) | PAL_DEVICE_OUT_WIRED_HEADPHONE | — |
| Headset (3.5mm combo) | PAL_DEVICE_OUT_WIRED_HEADSET | PAL_DEVICE_IN_WIRED_HEADSET |
| Speaker (internal) | PAL_DEVICE_OUT_SPEAKER | — |
| Earpiece / handset | PAL_DEVICE_OUT_HANDSET | — |
| Handset mic (internal) | — | PAL_DEVICE_IN_HANDSET_MIC |
| Headset mic | — | PAL_DEVICE_IN_WIRED_HEADSET |
| Speaker mic / dmic | — | PAL_DEVICE_IN_SPEAKER_MIC |

For each `<out-device>` or `<in-device>` entry, the `<back_end_name>` is the value computed above. `<snd_device_name>` must match the path names you will use in `mixer_paths.xml` (and the mapping table in Step 2).

**Key attributes** per device entry (use nearest platform as template, adjust):
- `<max_channels>` / `<channels>` — from m4 max-channels / channel count
- `<snd_device_name>` — lowercase hyphenated name matching mixer_paths paths

### 6B — mixer_paths.xml

The mixer_paths contains only **codec hardware controls** — not AR routing controls.

**Rule for filtering UCM csets**:
- Keep controls whose names do NOT contain: `Audio Mixer`, ` Mixer `, `Playback Mixer`, `Capture Mixer`, `MultiMedia`, `MI2S_`, `PCM_`
- These are ALSA ASoC topology routing controls, specific to config1. PAL handles routing internally.
- Keep controls that target codec hardware: switches, volumes, MUX selectors named after codec blocks

**Value translation** (UCM `cset` → XML `<ctl>`):

| UCM cset value | XML ctl value |
|---------------|--------------|
| `1` | `"1"` |
| `0` | `"0"` |
| `on` | `"1"` |
| `off` | `"0"` |
| Enum string (e.g., `IN12`, `MIC_P`) | `"IN12"` (keep as-is) |
| Numeric (e.g., `20`) | `"20"` |
| Multi-value (e.g., `53, 53`) | `"53, 53"` |

**Structure**:
```xml
<mixer>
    <!-- Initial state: reset all codec controls -->
    <ctl name="Headphone Switch" value="0" />
    <ctl name="Speaker Switch" value="0" />
    <!-- ... one line per codec control that gets toggled, set to its off/reset state -->

    <!-- Device-specific paths -->
    <path name="headphones">
        <ctl name="Mixout Left DAC Left Switch" value="1" />
        <ctl name="Headphone Switch" value="1" />
        <ctl name="Headphone Volume" value="53, 53" />
    </path>

    <path name="headset-mic">
        <ctl name="Mic 2 Switch" value="1" />
        <!-- ... codec enable controls from UCM EnableSequence, codec-level only -->
    </path>
</mixer>
```

**Initial state block**: use the DisableSequence of each UCM device to build the reset state. Each control that gets turned `on` in EnableSequence should appear in the initial block set to its off value. This ensures a clean state at startup.

**Path names** must exactly match the `<snd_device_name>` values in `resourcemanager.xml`.

For UCM SectionDevices that have no codec-level controls (e.g., a WSA speaker where PAL controls everything), add an empty path:
```xml
<path name="speaker">
</path>
```

### 6C — New files to create in audioreach-pal

```
config2/audioreach-pal/configs/qcom/IoT/<soc>/
├── resourcemanager_<PLATFORM>.xml   ← new file
└── mixer_paths_<PLATFORM>.xml       ← new file
```

If the `<soc>/` directory does not yet exist, also look at whether a Makefile or build config needs updating:
```bash
grep -r '<soc>\|PLATFORM' config2/audioreach-pal/ci/ | head -20
```

### 6D — AGM ops ordering: `codec_prepare_early`

**Background — how AGM invokes codec ops vs config1**

In config1, the ALSA ASoC framework drives codec ops in a fixed kernel-internal order:
`hw_params → prepare → trigger(START)`. The machine driver hooks into these implicitly.

In config2, **userspace (PAL) drives codec ops through AGM mixer controls**. The chain is:

```
PAL Device::setMediaConfig()
    └─ mixer_ctl_set_value("<back_end_name> rate ch fmt")  ← media config
           └─ AGM session_start()
                   ├─ graph_start()          ← AR DSP graph starts
                   └─ device_prepare()       ← codec .prepare op runs (DEFAULT: after graph)
```

The default order — DSP graph first, then codec prepare — works for most platforms where the SoC is the I2S clock master. The codec just needs to be ready to receive data.

**When the default order breaks: codec is clock master**

If the codec provides BCLK/LRCLK to the SoC (`codec_dai_fmt` with `BP_FP` / `CBP_CFP`), `graph_start` fires the LPASS DMA with no clock source. The DMA stalls or underruns because the codec hasn't been prepared yet.

In config1, `prepare()` runs before `trigger(START)` by design — no issue. In config2 you must explicitly opt that backend into early prepare.

**How to enable it: `<codec_prepare_early>` in resourcemanager.xml**

Add the flag to the affected `<out-device>` or `<in-device>` entry:

```xml
<out-device>
    <id>PAL_DEVICE_OUT_WIRED_HEADPHONE</id>
    <back_end_name>MI2S-LPAIF-RX-PRIMARY</back_end_name>
    <codec_prepare_early>1</codec_prepare_early>   <!-- add this -->
    ...
</out-device>
```

PAL reads this flag in `ResourceManager::getCodecPrepareEarly()`. After `setMediaConfig()` succeeds, PAL sets the AGM mixer control:
```
mixer_ctl_set_value("<back_end_name> prepEarly", 1)
```

AGM marks `device_obj->codec_prepare_early = true`. In `session_start()`, a dedicated loop runs `device_prepare()` for these AIFs **before** `graph_start()`. The normal post-graph prepare loop skips already-prepared AIFs.

**Decision rule — does this platform need `codec_prepare_early`?**

Derive the answer directly from `codec_dai_fmt` in `audioreach_common.c` for this platform:

| `codec_dai_fmt` master/slave bits | Codec role | `codec_prepare_early` needed? |
|----------------------------------|-----------|------------------------------|
| `BC_FC` (Bit/Frame Consumer — codec is slave) | SoC provides clocks | **No** |
| `BP_FP` or `CBP_CFP` (Bit/Frame Provider — codec is master) | Codec provides clocks | **Yes** |
| `CBC_CFC` / TDM DSP-A with codec driving clocks | Codec provides clocks | **Yes** |

For platforms with `codec_sysclk_set = true` but `BC_FC` (like qcs8275, draco): the MCLK is provided by the DT clock framework before probe, not during prepare — normal order is fine.

**Note on userspace mixer controls**: The `prepEarly` mixer control is exposed by the AGM mixer plugin for every backend AIF. It can also be set directly from tinyalsa/UCM if needed, independently of the resourcemanager XML flag. PAL's `Device::setMediaConfig()` is the standard path; direct UCM control is an alternative for platforms not fully integrated into PAL.

---

## Step 7 — Verify consistency across layers

After analyzing all layers, run these cross-checks before reporting to the user:

### Check 1: Backend name consistency
For each backend in your hardware fact table, verify:
- The `back_end_name` in `resourcemanager.xml` matches the ACDB graph's I2S interface config (`lpaif_type`, `intf_idx`)
- E.g., if resourcemanager says `MI2S-LPAIF-RX-PRIMARY`, then ACDB should have `intf_idx=PRIMARY, lpaif_type=LPAIF` for the playback device graph

### Check 2: snd_device_name ↔ mixer path consistency
Every `<snd_device_name>` in `resourcemanager.xml` must have a corresponding `<path name="...">` in `mixer_paths.xml` (even if empty).

### Check 3: Channel count consistency
Channels in `resourcemanager.xml` `<channels>` must match the m4 channel count. `<max_channels>` should match m4 max-channels.

### Check 4: Codec driver still loads
The codec driver is NOT blacklisted. Confirm that the codec compatible string (e.g., `dialog,da7213`) is a standard upstream driver and not a config1-specific module. If it's a custom out-of-tree codec driver added in the config1 patches, it may need to be carried in `audioreach-kernel` or as a separate recipe.

---

## Step 8 — Generate output package and report to the user

After completing all analysis and making changes, create the output directory and
write every artifact to disk. Then present a summary in chat.

### 8A — Create the output directory

```bash
PLATFORM="<platform-name>"   # e.g. monaco_draco
OUTDIR="porting-output-${PLATFORM}"
mkdir -p "${OUTDIR}/patches"
mkdir -p "${OUTDIR}/audioreach-conf/acdbdata"
mkdir -p "${OUTDIR}/audioreach-pal"
```

### 8B — Generate the kernel patch

```bash
cd config2/audioreach-kernel
# Use git diff for unstaged changes, format-patch for committed ones
if git diff --quiet; then
    git format-patch HEAD~1 --stdout > "../../${OUTDIR}/patches/audioreach-kernel.patch"
else
    git diff > "../../${OUTDIR}/patches/audioreach-kernel.patch"
fi
cd ../..
```

### 8C — Patch for new PAL files (new file → patch via /dev/null)

New files don't have a "before" but `git diff --no-index /dev/null <file>` produces a
valid patch (`--- /dev/null +++ b/...`) that `git apply` accepts. Apply from the
`audioreach-pal/` repo root.

```bash
PAL_DIR="config2/audioreach-pal/configs/qcom/IoT/<soc>"
{
  git diff --no-index /dev/null \
      "${PAL_DIR}/resourcemanager_<PLATFORM>.xml" 2>/dev/null || true
  git diff --no-index /dev/null \
      "${PAL_DIR}/mixer_paths_<PLATFORM>.xml" 2>/dev/null || true
} > "${OUTDIR}/patches/audioreach-pal.patch"
```

The patch header will show paths like `b/configs/qcom/IoT/<soc>/resourcemanager_*.xml`.
Apply it from the audioreach-pal repo root: `git apply audioreach-pal.patch`

### 8D — Patch for new conf files + configure.ac

```bash
CONF_DIR="config2/audioreach-conf/qcom/qli/<platform>"
{
  git diff --no-index /dev/null "${CONF_DIR}/Makefile.am"    2>/dev/null || true
  git diff --no-index /dev/null "${CONF_DIR}/card-defs.xml"  2>/dev/null || true
  # configure.ac is a modification — diff against the original
  cd config2/audioreach-conf && git diff qcom/qli/configure.ac
  cd ../..
} > "${OUTDIR}/patches/audioreach-conf.patch"
```

Apply from the audioreach-conf repo root: `git apply audioreach-conf.patch`

### 8E — ACDB binary (cannot be a patch — binary file)

```bash
mkdir -p "${OUTDIR}/acdb"
cp config2/audioreach-conf/qcom/qli/<platform>/acdbdata/acdb_cal.acdb \
   "${OUTDIR}/acdb/acdb_cal.acdb"
echo "Base: arduino_monza + --patch-i2s TERTIARY" > "${OUTDIR}/acdb/README.txt"
echo "DMIC GKV: needs QACT (see QACT-checklist.md)" >> "${OUTDIR}/acdb/README.txt"
```

### 8E — Write the QACT checklist

Write `${OUTDIR}/QACT-checklist.md` containing:
- Base ACDB path and platform
- For each GKV group: table of module miid + field + change
- For CodecDMA GKVs: exact QACT steps (which ACDB to open, which GKV to find)
- Verification commands to run after QACT

### 8F — Generate REPORT.html (self-contained, with download buttons)

Generate a self-contained HTML file. Run this Python snippet after all patch files
have been written — it reads them and embeds the content with download buttons:

```bash
python3 - "${OUTDIR}" "${PLATFORM}" << 'PYEOF'
import sys, os, html, base64

outdir, platform = sys.argv[1], sys.argv[2]

def read(path):
    try:
        return open(os.path.join(outdir, path)).read()
    except FileNotFoundError:
        return ""

def dl_btn(label, filename, content, mime="text/plain"):
    b64 = base64.b64encode(content.encode()).decode()
    return (f'<a class="dl" href="data:{mime};base64,{b64}" '
            f'download="{filename}">{label}</a>')

kernel_patch = read("patches/audioreach-kernel.patch")
pal_patch    = read("patches/audioreach-pal.patch")
conf_patch   = read("patches/audioreach-conf.patch")
qact         = read("QACT-checklist.md")
acdb_note    = read("acdb/README.txt")

with open(os.path.join(outdir, "REPORT.html"), "w") as f:
    f.write(f"""<!DOCTYPE html>
<html lang="en">
<head><meta charset="UTF-8">
<title>Porting Report: {html.escape(platform)}</title>
<style>
  body{{font-family:system-ui,sans-serif;max-width:960px;margin:2rem auto;padding:0 1rem;color:#1a1a2e}}
  h1{{color:#16213e;border-bottom:3px solid #0f3460;padding-bottom:.5rem}}
  h2{{color:#0f3460;margin-top:2rem}}
  h3{{color:#533483}}
  .badge{{display:inline-block;padding:.2rem .6rem;border-radius:4px;font-size:.8rem;font-weight:600;margin-left:.5rem}}
  .done{{background:#d1fae5;color:#065f46}}.qact{{background:#fef3c7;color:#92400e}}.none{{background:#e0e7ff;color:#3730a3}}
  pre{{background:#0f172a;color:#e2e8f0;padding:1.2rem;border-radius:8px;overflow-x:auto;font-size:.8rem;line-height:1.5;white-space:pre-wrap}}
  .dl{{display:inline-block;margin:.5rem .3rem 0 0;padding:.4rem .9rem;background:#0f3460;color:#fff;border-radius:5px;text-decoration:none;font-size:.85rem;font-weight:600}}
  .dl:hover{{background:#533483}}
  details{{border:1px solid #cbd5e1;border-radius:8px;margin:1rem 0}}
  summary{{padding:.8rem 1rem;cursor:pointer;font-weight:600;background:#f8fafc;border-radius:8px;user-select:none}}
  summary:hover{{background:#e2e8f0}}
  .inner{{padding:1rem}}
  table{{border-collapse:collapse;width:100%}}
  th,td{{border:1px solid #cbd5e1;padding:.5rem .8rem;text-align:left}}
  th{{background:#f1f5f9}}
  .acdb-box{{background:#fef9c3;border:1px solid #fbbf24;border-radius:8px;padding:1rem;margin:1rem 0}}
</style>
</head>
<body>
<h1>Config1 → Config2 Porting Report</h1>
<p><strong>Platform:</strong> {html.escape(platform)}&nbsp;&nbsp;
   <strong>Generated:</strong> <span id="ts"></span></p>
<script>document.getElementById('ts').textContent=new Date().toLocaleString();</script>

<h2>Summary</h2>
<table>
<tr><th>Layer</th><th>Status</th><th>Action</th></tr>
<tr><td>meta-audioreach</td><td><span class="badge none">No change</span></td><td>snd-soc-sc8280xp already blacklisted</td></tr>
<tr><td>audioreach-kernel</td><td><span class="badge done">Patch ready</span></td><td>draco_dapm_routes + draco_priv_data + of_device_id</td></tr>
<tr><td>audioreach-conf (I2S GKVs)</td><td><span class="badge done">Patch ready</span></td><td>Makefile.am + card-defs.xml + patched ACDB</td></tr>
<tr><td>audioreach-conf (DMIC GKV)</td><td><span class="badge qact">QACT needed</span></td><td>Copy HANDSETMIC GKV from qcm6490 (CodecDMA endpoint)</td></tr>
<tr><td>audioreach-pal</td><td><span class="badge done">Patch ready</span></td><td>resourcemanager + mixer_paths</td></tr>
<tr><td>AGM</td><td><span class="badge none">No change</span></td><td>codec_dai_fmt=BC_FC → SoC master, no early prepare</td></tr>
</table>

<h2>audioreach-kernel patch</h2>
{dl_btn("⬇ Download audioreach-kernel.patch", "audioreach-kernel.patch", kernel_patch)}
<details><summary>View patch</summary>
<div class="inner"><pre>{html.escape(kernel_patch) if kernel_patch else "(no changes)"}</pre></div>
</details>

<h2>audioreach-pal patch</h2>
{dl_btn("⬇ Download audioreach-pal.patch", "audioreach-pal.patch", pal_patch)}
<details><summary>View patch</summary>
<div class="inner"><pre>{html.escape(pal_patch) if pal_patch else "(no changes)"}</pre></div>
</details>

<h2>audioreach-conf patch</h2>
{dl_btn("⬇ Download audioreach-conf.patch", "audioreach-conf.patch", conf_patch)}
<details><summary>View patch</summary>
<div class="inner"><pre>{html.escape(conf_patch) if conf_patch else "(no changes)"}</pre></div>
</details>

<h2>ACDB</h2>
<div class="acdb-box">
<strong>⚠ ACDB is a binary — not patchable as text.</strong><br>
{html.escape(acdb_note)}<br>
Drop <code>acdb/acdb_cal.acdb</code> into <code>audioreach-conf/qcom/qli/{html.escape(platform.lower())}/acdbdata/</code>
</div>

<h2>QACT Checklist</h2>
{dl_btn("⬇ Download QACT-checklist.md", "QACT-checklist.md", qact)}
<details open><summary>QACT steps (click to collapse)</summary>
<div class="inner"><pre>{html.escape(qact) if qact else "(see QACT-checklist.md)"}</pre></div>
</details>

<h2>Applying the patches</h2>
<pre>cd config2/audioreach-kernel && git apply ../../{html.escape(outdir)}/patches/audioreach-kernel.patch
cd config2/audioreach-pal    && git apply ../../{html.escape(outdir)}/patches/audioreach-pal.patch
cd config2/audioreach-conf   && git apply ../../{html.escape(outdir)}/patches/audioreach-conf.patch</pre>

</body></html>""")

print(f"REPORT.html written to {outdir}/REPORT.html")
PYEOF
```

### 8G — Print summary to chat

After writing all files, print a brief summary:

```
## Porting output: <platform>

Output written to: porting-output-<platform>/
Open in browser:   porting-output-<platform>/REPORT.html

Patches (embedded in REPORT.html with download buttons, also at):
  patches/audioreach-kernel.patch  ← cd audioreach-kernel && git apply ...
  patches/audioreach-pal.patch     ← cd audioreach-pal    && git apply ...
  patches/audioreach-conf.patch    ← cd audioreach-conf   && git apply ...

ACDB (binary):
  acdb/acdb_cal.acdb  ← I2S GKVs done; DMIC GKV needs QACT (see REPORT.html)

Pending QACT:
  - [list CodecDMA/stub GKVs with reference platform and GKV index]
```

---

## Step 8 (original) — Report to the user in chat

Present findings layer by layer with this structure:

### meta-audioreach
State: **No change needed** OR list the blacklist additions with the exact lines to add.

### audioreach-kernel
State: **No change needed** (compatible string already registered) OR provide the exact C code change needed with file and line context.

### audioreach-conf (ACDB) — `<platform>`

**Reference to clone**: `config2/audioreach-conf/qcom/qli/<nearest>/`

**Files to create**: list each file with its content or instructions.

**QACT changes needed** (one table per backend that differs from reference):

> Backend: PRIMARY_MI2S_RX (headphones playback)
> In QACT — graph `PCM_LL_PLAYBACK + HEADPHONES`:
> - `PARAM_ID_I2S_INTF_CFG.lpaif_type` = LPAIF
> - `PARAM_ID_I2S_INTF_CFG.intf_idx` = PRIMARY (0)
> - `PARAM_ID_I2S_INTF_CFG.sd_line_idx` = I2S_SD1 (1)
> - `PARAM_ID_I2S_INTF_CFG.ws_src` = INTERNAL
> Apply to all GKV instances (INSTANCE:1, INSTANCE:2).

### audioreach-pal — `<platform>`

**resourcemanager_<PLATFORM>.xml**: show the full XML content with correct backend names, device IDs, channel counts, and snd_device_names.

**mixer_paths_<PLATFORM>.xml**: show the full XML content with initial state resets and all device paths.

---

## Reference: I2S / LPAIF naming tables

### LPAIF type tokens (m4 → back_end_name component)
| m4 token | back_end_name part | ACDB lpaif_type |
|----------|-------------------|-----------------|
| LPAIF_INTF_TYPE_LPAIF | LPAIF | LPAIF |
| LPAIF_INTF_TYPE_WSA | LPAIF_WSA | LPAIF_WSA |
| LPAIF_INTF_TYPE_VA | LPAIF_VA | LPAIF_VA |
| LPAIF_INTF_TYPE_AXI | LPAIF_AXI | LPAIF_AXI |
| LPAIF_INTF_TYPE_RXTX | LPAIF_RXTX | LPAIF_RXTX |

### I2S interface index tokens (m4 → back_end_name + ACDB intf_idx)
| m4 token | back_end_name part | ACDB intf_idx value |
|----------|-------------------|--------------------|
| I2S_INTF_TYPE_PRIMARY | PRIMARY | 0 |
| I2S_INTF_TYPE_SECONDARY | SECONDARY | 1 |
| I2S_INTF_TYPE_TERTIARY | TERTIARY | 2 |
| I2S_INTF_TYPE_QUATERNARY | QUATERNARY | 3 |
| I2S_INTF_TYPE_QUINARY | QUINARY | 4 |

### SD line index tokens (m4 → ACDB sd_line_idx)
| m4 token | ACDB sd_line_idx value |
|----------|----------------------|
| SD_LINE_IDX_I2S_SD0 | I2S_SD0 (0) |
| SD_LINE_IDX_I2S_SD1 | I2S_SD1 (1) |
| SD_LINE_IDX_I2S_SD2 | I2S_SD2 (2) |
| SD_LINE_IDX_I2S_SD3 | I2S_SD3 (3) |

### Common back_end_name examples
| Config1 DAI | PAL back_end_name |
|------------|-----------------|
| PRIMARY_MI2S_RX | MI2S-LPAIF-RX-PRIMARY |
| PRIMARY_MI2S_TX | MI2S-LPAIF-TX-PRIMARY |
| SECONDARY_MI2S_RX | MI2S-LPAIF-RX-SECONDARY |
| SECONDARY_MI2S_TX | MI2S-LPAIF-TX-SECONDARY |
| TERTIARY_MI2S_RX | MI2S-LPAIF-RX-TERTIARY |
| TERTIARY_MI2S_TX | MI2S-LPAIF-TX-TERTIARY |
| CODEC_DMA (WSA) | CODEC_DMA-LPAIF_WSA-RX-0 |
| CODEC_DMA (VA/DMIC) | CODEC_DMA-LPAIF_VA-TX-0 |

---

## Handling edge cases

### New platform on an already-supported SoC
If `config2/audioreach-conf/qcom/qli/<soc>/` and `config2/audioreach-pal/configs/qcom/IoT/<soc>/` already exist for the SoC (e.g., adding a new board variant to qcs615), the new files are added alongside existing ones. Minimal ACDB changes if the hardware I2S wiring is the same.

### New SoC with no existing config2 support
More work needed:
1. meta-audioreach: a new `COMPATIBLE_MACHINE` entry may be needed in the kernel recipe
2. audioreach-kernel: compatible string must be added to `audioreach_common.c`
3. A new SoC directory must be created in both audioreach-conf and audioreach-pal

### Topology uses CODEC_DMA (WSA/soundwire speakers) instead of MI2S
The `back_end_name` changes to `CODEC_DMA-LPAIF_WSA-RX-0` (or `-1`, `-2` for multiple speakers). The mixer_paths for WSA speakers typically have empty paths (PAL controls the codec internally). The ACDB will use a CodecDMA module instead of I2S.

### Platform has both config1 and config2 paths (dual-boot / hybrid)
The DT dai-links for the config1 ASoC path and the AR path may coexist. The blacklist ensures the config1 machine driver doesn't bind, leaving the codec driver loaded for PAL to control via ALSA controls.

### "I only have the m4 file, no UCM yet"
You can still produce:
- Full ACDB guidance (from m4 alone)
- resourcemanager.xml skeleton (from m4 backend params + standard device IDs)
- mixer_paths.xml stub (empty paths — will need codec datasheet to fill in)

Tell the user what mixer controls the codec needs and where to find them (codec driver documentation or existing UCM for the same codec in `config1/alsa-ucm-conf/ucm2/codecs/<codec>/`).

### Finding codec UCM reference in config1
If the user provides a UCM verb file but it uses codec `Include` directives, read the included file:
```bash
find config1/alsa-ucm-conf/ucm2/codecs/ -name '*.conf' | xargs grep -l '<codec-name>'
```
The codec-level EnableSeq.conf files contain the hardware controls that go into mixer_paths.xml.
