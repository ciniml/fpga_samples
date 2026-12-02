# Pmod DisplayPort (2 枚構成) 設計案

> これは最初の提案 (2026-11-22)。実装で変えた点 (FFC を垂直コネクタに、Type-C 版の ESD とジャンパ線ヘッダを省略、
> 5 V 入力を 16 ピン USB-C に、B 列の小径ビアなど) は [README.md](README.md) を参照。

旧 DP 専用版 (TangFPGAExtensions `Pmod_DisplayPort`、Pmod 2 個幅) と Type-C 版
(`eda/display_port_typec/Pmod_DisplayPort.kicad_sch`、Rev.B) の作り直し。
メインレーンと AUX_CH を別の Pmod 基板に分けて、メインレーン基板を任意の Pmod に挿せるようにする。

| 基板 | 中身 | 層 | 大きさ (案) |
|---|---|---|---|
| **Pmod_DP_Main** (DP 版) | メインレーン Pmod + DP レセプタクル + HPD / DP_PWR / CONFIG | 4 層 (レーンは表層、ビアなし) | 22.0 x 約 38 mm |
| **Pmod_DP_TypeC** (USB-C 版) | メインレーン Pmod + HD3SS460 + FUSB302B + USB-C + 給電用 USB-C + ロードスイッチ | 4 層、レーン・SS とも約 100Ω | 22.0 x 約 45 mm |
| **Pmod_DP_AUX** | AUX Pmod + AUX の受動部品のみ + FFC | 2 層 | 20.32 x 約 20 mm |

- 幅: Dock の Pmod 間隔は 22.86 mm。DP レセプタクルのフットプリントは金具込み 20.8 mm なので、メイン基板は 22.0 mm
  (隣の Pmod に挿した基板と当たらない)。AUX 基板は Pmod 標準幅 20.32 mm
- メイン 2 種と AUX 基板の接続は FFC 1 本 (またはジャンパ線)。FFC には電源を通さない (各基板は自分の Pmod の 3.3 V を使う)

## ピン割り当て

### メインレーン Pmod (両メイン基板で共通、旧版と同じ)

| Pmod | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| 上段 | ML0_P | ML1_P | ML2_P | ML3_P | GND | 3.3V |
| 下段 (7–12) | ML0_N | ML1_N | ML2_N | ML3_N | GND | 3.3V |

既存の `pins.cst` (旧版の J1) がそのまま使える。

### AUX Pmod (Pmod_DP_AUX)

| Pmod | 信号 | 旧 DP 版 J2 | Type-C Rev.B J2 | 新 |
|---|---|---|---|---|
| 1 | AUX_P | AUX_P | AUX_P | AUX_P |
| 7 | AUX_N | AUX_N | AUX_N | AUX_N |
| 2 | HPD / INT_N | HPD | HPD/INT_N (JP1) | DP 版 = HPD、Type-C 版 = INT_N |
| 3 | | — | AMSEL | **VBUS_EN** (AMSEL はストラップへ) |
| 4 | | — | SDA | SDA |
| 10 | | — | SCL | SCL |
| 8 | | — | POL | POL |
| 9 | | — | EN | EN |

- 旧 DP 版の J2 と同じピン (1/7/2) なので、DP 版は既存のビットストリームがそのまま動く
- Type-C 版は 3 番だけ意味が変わる: 旧 FW は AMSEL を「開放 = H」で出していた。新基板では VBUS_EN
  (100k プルダウン、H で給電) なので、**FW で 3 番を H に駆動する変更が必要** (変えないと VBUS が出ない)

### FFC (12 ピン 0.5 mm)

| FFC | 信号 | | FFC | 信号 |
|---|---|---|---|---|
| 1 | GND | | 7 | SDA |
| 2 | AUX_P | | 8 | SCL |
| 3 | AUX_N | | 9 | EN |
| 4 | GND | | 10 | POL |
| 5 | HPD_INT_N | | 11 | VBUS_EN |
| 6 | GND | | 12 | GND |

- AUX ペアを GND (1, 4) で両側から挟む。両端も GND
- コネクタ: **Hirose FH12-12S-0.5SH(55)** (下面接点、JLC C88360、KiCad 標準フットプリントあり、幅約 11 mm)
  - 1.0 mm 15 ピンの SFW15R (手持ち 1 個、ラズパイカメラのケーブル) は幅 20.8 mm で、メイン基板では
    レーンの配線と同じ面の幅いっぱいを取ってしまう。0.5 mm 12 ピンならレーンの反対側 (DP の AUX ピン側) の半分に収まる
- ケーブル: 0.5 mm 12 ピン FFC の**逆面 (Type B)**。同じコネクタ同士なのでピン n ↔ ピン n
  (Pmod_RPiCamera と同じ理屈)。同面ケーブルだと 1↔12 の逆順になるが、FFC に電源がないので壊れはしない
- ジャンパ線用に 2.54 mm ヘッダのフットプリントも並べる (未実装)。AUX 基板と Type-C 版は 2x6、DP 版は 2x3:
  1 GND 2 GND / 3 AUX_P 4 AUX_N / 5 GND 6 HPD_INT_N / 7 SDA 8 SCL / 9 EN 10 POL / 11 VBUS_EN 12 GND
  (DP 版の 2x3 はこの 1〜6 番)
- 向き: メイン基板の FFC は長辺に沿って置き、ケーブルを横 (隣のスロット側) に出す。AUX 基板は先端向き

## 回路

### メインレーン (両メイン基板)

```
J1 ─┬─ 49.9Ω → 3.3V (実装)             ─── 100nF ─── DP レセプタクル / HD3SS460 LnA–D
    └─ 10kΩ → VCM (未実装)
VCM = 10k/10k 分圧 + 100nF (未実装)
```

- 指摘 1 のとおり、各線の FPGA 側を 49.9Ω で 3.3 V へ (旧版と同じ、送信端の終端)。10k / VCM は未実装の選択肢として残す
- レーンに ESD は付けない (旧版と同じ)
- 直角ヘッダはピン 1〜6 の列の足が長い。Pmod_DVI と同じく基板上で N を約 4 mm 長くして揃える
  (旧版では未補償)

### Pmod_DP_Main (DP 版)

- レセプタクル: HDGC DP-GD-120PWB (C7425333)。フットプリントは旧版 .kicad_pcb のもの (DP-GD-120PWB)。当初 BOM を HOAUC HYC16-DP20-178 (C711350) にしていたが、HYC16 はシェル脚が ±8.25 mm で 4 本同じ列・位置決め穴 1 個 (中心) と別形状で、JLC が実装不可と連絡 (2026-11-26)。旧版 rev.B はガーバーだけ HYC16 用に作り直してあり、リポジトリの .kicad_pcb は DP-GD-120PWB のままだった
- HPD (18): **100k プルダウン** (旧版のプルアップを修正) + 10k 直列 → FFC 5
- DP_PWR (20): 3.3 V から **PTC 500 mA** 経由 (旧版は直結。仕様は 3.3 V / 500 mA)。0Ω 用の選択肢は付けない
- CONFIG1 / CONFIG2 (13 / 14): **1MΩ でプルダウン** (DP 1.2 Table 4-4 注 1「プルダウン素子で GND へ」。旧版は直結)
- AUX_P / AUX_N / HPD: TPD4E05U06 で ESD
- 固定: M2 穴 2 個 (DP レセプタクルの手前の両脇)。スペーサーで机に当てる

### Pmod_DP_TypeC

- HD3SS460 (RHR、C2150882)。LnA–D = ML0–3、CTX/CRX → USB-C SS ピン、SBU。Rev.B と同じ結線 (Air 2 で 1080p60 実績)
- 制御 (3 値ピン、FPGA はオープンドレイン駆動のまま):
  - EN、POL: 10k で 3.3 V へプルアップ (Rev.B と同じ。既存 FW がそのまま使える)
  - **AMSEL: ストラップ**。10k プルアップ (実装) / 10k プルダウン (未実装)。両方付ければ M (VCC/2)。
    データシート Table 1 / Table 2 では「ソースの Pin Assignment C/E (4 レーン DP) = AMSEL H、EN H」、
    D/F (2 レーン DP + USB3) = AMSEL L。Rev.B の実績 (10k プルアップ = H で 4 レーン) とも一致
- CSBU1 / CSBU2 に 2MΩ プルダウン (データシート Figure 14 の推奨。Rev.B には無い)
- FUSB302B (MLP-14、C132291): CC1/CC2 直結 + 470 pF、I2C は 4.7k で 3.3 V へ、INT_N は 4.7k プルアップ → FFC 5
- ESD: TPD4E05U06 1 個で CC1 / CC2 / SBU1 / SBU2
- **VBUS**: 給電用 USB-C (GCT USB4135-GF-A、Rd 5.1k x2、Rev.B の J4 と同じ) → **TPS25221DBVR** (SOT-23-6、EN 正論理、
  電流制限付き) → VBUS。EN = VBUS_EN (FFC 11)、**100k プルダウン** (コンフィグ前は給電しない)
  - R_ILIM = 20 kΩ: 制限 2.56〜2.88 A (データシート 7.5)。Air 2 は 5 V / 3 A を要求するが実消費はずっと少ない
  - VBUS に 10 µF と 10k のブリーダー (切断後 0.8 V まで約 0.2 s。TPS25221 は出力放電を持たない)
  - 入力側 10 µF。FAULT は未接続 (Pmod に空きがない)
  - FUSB302B の VCONN は VBUS (スイッチ後) から。VBUS_EN を入れてから VCONN を入れる順序は FW
- 3.3 V: Pmod から (HD3SS460 0.6 mA、FUSB302B 数 mA)
- 固定: M2 穴 2 個

### Pmod_DP_AUX (受動部品のみ)

```
Pmod 1 (AUX_P) ─┬─ 100k → 3.3V ─┬─ 100nF ─┬─ 100k → GND  ─── FFC 2
                ├─ 100k → GND   │         │
                └─ 49.9Ω → 3.3V (未実装)
Pmod 7 (AUX_N) ─┬─ 100k → 3.3V ─┬─ 100nF ─┬─ 100k → 3.3V ─── FFC 3
                ├─ 100k → GND
                └─ 49.9Ω → 3.3V (未実装)
Pmod 2/3/4/8/9/10 ── そのまま FFC 5/11/7/10/9/8
```

- FPGA 側は Type-C 版の 100k / 100k の中点バイアス (Type-C 版では DP レセプタクル経由も HD3SS460 経由も AUX が通った)。
  旧 DP 版の 49.9Ω プルアップは未実装の選択肢
- AC 結合と線路側のバイアス (P 100k↓ / N 100k↑) もこの基板に置く。メイン基板は AUX を素通しするだけ
- HPD / INT_N、I2C、EN / POL / VBUS_EN のプルはメイン基板側 (基板ごとに意味が違うため)。AUX 基板は素通し
- 2 層、20.32 mm 幅

## 部品 (主なもの)

| 部品 | 品番 | LCSC | 手持ち |
|---|---|---|---|
| DP レセプタクル | DP-GD-120PWB | C7425333 | なし (JLC 在庫 357、Extended) |
| USB-C (SS 用) | Molex 105450-0101 | C134092 | なし (Rev.B と同じ) |
| USB-C (給電) | GCT USB4135-GF-A | C5438410 | なし (Rev.B と同じ) |
| SS mux | HD3SS460RHRT | C2150882 | なし (JLC 1748) |
| PD PHY | FUSB302BMPX | C132291 | なし |
| ロードスイッチ | TPS25221DBVR | C470965 | なし (JLC 5567) |
| ESD | TPD4E05U06DQAR | C138714 | なし |
| FFC コネクタ | Hirose FH12-12S-0.5SH(55) | C88360 | なし (JLC 9733) |
| Pmod 直角ヘッダ (オス) | HX PZ2.54-2x6P WC-A | C41417354 | 20 個 (空き 0、すべて引当済み) |
| PTC 500 mA 0805 | SMD0805P050TF | C20978 | 空き 5 |
| 49.9Ω / 100k / 10k / 5.1k / 2.2k 0402 | | C25120 / C25741 / C60490 / C25905 / C25879 | 空きあり |
| 100 nF 0402 | | C60474 他 | 空き 0 (JLC Basic で実装) |

## 未確定・相談事項

- AMSEL の正しいレベル: データシート上は H (4 レーン)。Rev.B の実績も H。ストラップで L / M も選べるようにする
- FFC の品種とコネクタの向き (上記)。1.0 mm 15 ピン (ラズパイカメラのケーブル) にしたい場合はメイン基板が長くなる
- DP 版を 4 層にするか (旧版は 2 層)。4 層 (GND 面の上の結合ペア、100Ω) を案とする。2 層でも配線は同じにできる
