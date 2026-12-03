# Pmod DisplayPort (2 枚構成)

Tang Primer 25K 用の DisplayPort 出力 Pmod の作り直し。メインレーン (ML0〜3) の基板と AUX_CH の基板を分け、
FFC (またはジャンパ線) でつなぐ。メインレーン基板は任意の Pmod に挿せる。

| 基板 | 内容 | 層 | 大きさ |
|---|---|---|---|
| [Pmod_DP_Main](Pmod_DP_Main) | メインレーン → DP レセプタクル (HPD、DP_PWR、CONFIG1/2) | 4 層 | 22.0 x 39.6 mm |
| [Pmod_DP_TypeC](Pmod_DP_TypeC) | メインレーン → HD3SS460 → USB-C、FUSB302B、VBUS ロードスイッチ、5 V 入力 USB-C | 4 層 | 22.0 x 49.95 mm |
| [Pmod_DP_AUX](Pmod_DP_AUX) | AUX の受動部品 (バイアス、AC 結合) と Type-C 用の制御線 | 2 層 | 20.32 x 26 mm |

状態: **未発注・実機未確認** (2026-12-03 メインレーンを circuitpnr で引き直し)。3 枚とも ERC / DRC (回路図との一致、ベタ再充填込み) はエラー 0。
設計の経緯と検討は [DESIGN.md](DESIGN.md)。

- 幅: Dock の Pmod 間隔は 22.86 mm。メイン基板は 22.0 mm (DP レセプタクルは金具込み 20.8 mm) で、ヘッダは基板の中央
- 4 層は JLC04161H-7628 (F.Cu / In1 GND / In2 電源 / B.Cu)。両メイン基板ともメインレーンは W0.25/S0.25 (約 100Ω)。Type-C 版の SS (USB-C → HD3SS460) は W0.27、ペア間隔 0.55 mm (約 99Ω)
- リファレンス文字は高さ 0.8 mm で circuitpnr (`cpnr labels`、ビアにかけない) が置く。手で置いたもの (DP 版の U1、Type-C 版の U2) は `build.sh` の KEEP で固定
- 生成: `tools/gen_sch.py` (回路図 3 枚)、`tools/gen_pcb_*.py` (配置と高速線の手配線)、`tools/route.py` (残りを circuitpnr)。
  `tools/build.sh --regen` で全部作り直して検査し、`fab/` に製造データ (ガーバー、ドリル、BOM、CPL、JLC 用 BOM/CPL、回路図 PDF、画像) を出す。
  KiCad で手を入れたあとは `--regen` なしで使う (KiCad のファイルが正になる)
- JLC 用 CPL (`fab/jlc/*_jlc_cpl.csv`) は EasyEDA のフットプリントとパッド番号で照合して補正済み (2026-11-24、`tools/jlc_files.py` の ROT_FIX / ORIGIN_FIX)。
  回転 +270°: DP 版 U1 (TPD4E05U06)、Type-C 版 U1 (HD3SS460) / U2 (FUSB302B) / U4 (TPS25221)。
  原点: DP 版 J2 (DP レセプタクル、4.32 mm)、Type-C 版 J2 (0.33 mm) / J3 (1.57 mm)。補正後のパッド位置の差は最大 0.16 mm (受動部品のランド寸法の差のみ)

## ピン割り当て

### メインレーン Pmod (Main / TypeC の J1、旧版と同じ)

| Pmod | 1 | 2 | 3 | 4 | 5 | 6 |
|---|---|---|---|---|---|---|
| 上段 | ML0_P | ML1_P | ML2_P | ML3_P | GND | 3.3V |
| 下段 (7–12) | ML0_N | ML1_N | ML2_N | ML3_N | GND | 3.3V |

### AUX Pmod (Pmod_DP_AUX の J1)

| 1 | 2 | 3 | 4 | 7 | 8 | 9 | 10 |
|---|---|---|---|---|---|---|---|
| AUX_P | HPD (DP) / INT_N (Type-C) | VBUS_EN | SDA | AUX_N | POL | EN | SCL |

- 旧 DP 版の J2 (1 AUX_P、7 AUX_N、2 HPD) と同じなので、DP 版は既存のビットストリームがそのまま使える
- Type-C 版は旧 Type-C Rev.B と比べて 3 番だけ変わる (AMSEL → VBUS_EN)。**VBUS_EN は 100k でプルダウンしてあり、
  FW が 3 番を H に駆動しないと VBUS が出ない** (旧 FW は 3 番 = AMSEL を開放 = H にしていた)
- EN / POL は従来どおりオープンドレイン駆動 (H = 開放で基板の 10k プルアップ)。HD3SS460 の制御ピンは 3 値なので、プッシュプルの H は使わない

### FFC (3 枚共通、XUNPU FPC-0.5AL-12PB、12 ピン 0.5 mm、垂直 = 上挿し)

| 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 |
|---|---|---|---|---|---|---|---|---|---|---|---|
| GND | AUX_P | AUX_N | GND | EN | GND | HPD_INT_N | SCL | SDA | POL | VBUS_EN | GND |

- **垂直のコネクタにした理由**: 最初は横向き (Hirose FH12、開口を右の長辺) だったが、隣のスロットの基板との隙間は
  1.3 mm (20.32 mm 幅の基板が隣) / 0.46 mm (22 mm 幅) しかなく、ケーブルの補強板が隣の基板に当たる (2026-11-22 ユーザー指摘で確認)。
  垂直にするとケーブルは基板から上に出て、隣の基板の上を弧を描いて越える
- 3 枚とも同じ部品・同じ向き (長辺を基板の長手方向、ピン 1 が Pmod 側) で置いてある。ケーブルを上に出して隣の基板へ弧を描いてつなぐと、
  **逆面ケーブル (Type B、両端で接点の面が逆) でピン n ↔ ピン n** になる (弧で導体の面が裏返るため。AUX 基板が左右どちらにあっても同じ)。
  同面ケーブルでは接点が合わない。FFC に電源は通していないので、間違えても壊れはしない
- 5〜11 番の並び (EN、INT_N、SCL、SDA、POL、VBUS_EN) は Type-C 版で行き先の順 (U1 の下 → FUSB302B → U1 の上 → ロードスイッチ) にそろえ、配線が交差しないようにした。
  DP 版の HPD は 7 番
- 長さは隣どうしのスロットなら 5 cm 程度で足りる見込み (実物で要確認)
- ジャンパ線用ヘッダ (未実装): AUX 基板 J3 は 2x6 (1 GND 2 GND 3 AUX_P 4 AUX_N 5 GND 6 HPD_INT_N 7 SDA 8 SCL 9 EN 10 POL
  11 VBUS_EN 12 GND)。DP 版 J4 は 1x3 (1 AUX_P 2 AUX_N 3 HPD) で FFC の右、基板の縁 (付けるとヘッダの胴が縁から約 0.2 mm 出る)。
  Type-C 版にはジャンパ線用ヘッダを置く場所がない (FFC のみ)

## 回路

- メインレーン (両メイン基板): 各線の FPGA 側に 49.9Ω → 3.3 V (実装、旧 DP 版と同じ送信端終端)、10k → VCM (未実装)、
  VCM = 10k/10k + 100 nF (未実装)、100 nF の AC 結合。レーンに ESD はない (旧版と同じ)
- 直角 Pmod ヘッダは上段 (1〜6) の足が下段より約 2 x 2.54 mm 長いので、基板上で N を P より 4.13 mm 長くして揃えた
  (Pmod_DVI と同じ。旧 DP 版は未補償)。各レーンの長さは生成スクリプトが表示する
- DP 版: HPD は 100k プルダウン + 10k 直列 (旧版はプルアップで誤り)、DP_PWR は 500 mA ポリスイッチ経由、CONFIG1/2 は 1MΩ プルダウン
  (DP 1.2 Table 4-4 注 1)、AUX_P / AUX_N / HPD に TPD4E05U06
- Type-C 版:
  - HD3SS460 の結線は Rev.B と同じ (LnA–D = ML0–3、TI Table 2)。AMSEL はストラップ (R21 10k プルアップ = H = 4 レーン DP、実装。
    R22 プルダウンは未実装。両方付けると M)。CSBU1/2 に 1MΩ プルダウン (データシート Figure 14)
  - FUSB302B: CC 直結 + 470 pF、I2C / INT_N は 4.7k プルアップ。VCONN は VBUS (スイッチ後) から
  - VBUS: J3 (USB-C 16 ピン、5 V 入力、Rd 5.1k x2) → TPS25221 (R_ILIM 20k = 2.56〜2.88 A、EN = VBUS_EN) → VBUS。
    VBUS に 10 µF と 10k のブリーダー。TPS25221 の定格は 2 A
  - 5 V はピンヘッダ J5 (1x2、2.54 mm、未実装、1 = 5 V、2 = GND) からも入れられる (Rev.B の J5 1 番と同じ使い方)。
    J3 と同じ VIN (ロードスイッチの手前) につながっているので、**J3 と J5 に同時に電源をつながない**
    (逆流を防ぐ部品はない)。J5 への 5 V は In2 の 0.5 mm 幅の線 (内層 0.5 oz) なので 1 A 程度まで
  - Rev.B から外したもの: DP レセプタクル (スタブの原因)、USB2 ブレークアウト、HPD/INT_N ジャンパ。CC / SBU の ESD は場所がなく見送った (Rev.B にもない)
- AUX 基板: FPGA 側 100k / 100k の中点バイアス (Type-C Rev.B と同じ。旧 DP 版の 49.9Ω プルアップは未実装の選択肢)、100 nF、
  線路側 AUX+ 100k プルダウン / AUX− 100k プルアップ。ほかの 6 本は素通し (プルはメイン基板側)

## 配線の要点

- DP 版: レーンは全区間 F.Cu、ビアなし。DP の GND ピンはレセプタクルの下 (パッド列の上) にビア
- Type-C 版:
  - USB-C レセプタクル (Molex 105450) は B 列の前を銅箔禁止にしているので、**B 列のピンは 2 列のパッドの間 (幅 0.6 mm) に置いた
    0.45 / 0.2 mm ビアで B.Cu に落とした**。ビアは自分の B パッドに接する位置 (A 列側の端、y 86.81) に置き、ペア (B2/B3、B10/B11) は
    外向きに 0.55 mm 間隔へ広げた。J2 の近くだけクリアランス 0.1 mm (`.kicad_dru`、JLC 4 層の最小は 0.09 mm)。
    B5 (CC2) は列間を通って A6/A7 (D+/D-、未使用) の隙間から A 列の後ろへ出してビア。B9 (VBUS) はビアなしで A4 と F.Cu でつなぐ (B4 と A9 も同様。
    プラグ側で VBUS 接点はつながっているので、A 列の VBUS だけで両向きに給電できる)
  - 当初は 0.3 / 0.15 mm の小径ビアだったが、JLC から 0.2 / 0.4 mm 相当のビアは 4 端子ケルビン試験 (追加 $53.31) が必要と連絡があり
    (2026-11-25、注文 W2026112502407637)、全ビアを 0.45 / 0.2 以上にした (`tools/fix_typec_vias.py`、配線済みの基板に 1 回適用。
    `gen_pcb_typec.py` は旧版のままなので `--regen` 後はこれを再適用する)
  - HD3SS460 の向きの都合で CRX2 と CTX2 は P/N の順が逆になるので、ペアのまま X 字 (両方の線が 45° で直交) に交差させて入れ替えた。
    CRX2 は J2 の手前で X 字に交差する。P がビア 2 個で B.Cu をくぐり、N も X の後ろで同じ長さだけ B.Cu を通る (各線ビア 2 個、P と N の遅延が同じ、Scd21 対策)。
    2026-12-03 から circuitpnr が引く (下記)。CTX2 は B.Cu から来るので、N が X の直前、
    P が直後に F.Cu へ上がる (2 個のビアの間隔 0.85 mm)
  - SS ペアはペア内で長さを揃えた (差 0.06 mm 以下)。HD3SS460 → Pmod の 4 レーンは N − P = +4.13 mm
  - FUSB302B とFFC の間が混むので、EN / POL / INT_N / SCL / SDA / AUX は生成スクリプトで手配線した (残りは circuitpnr)。
    EN のプルアップ R19 は左端の列
  - VBUS は In2 の VBUS 島 (レセプタクルと電源部の下) で配る。In2 のほかは 3.3 V。
    J5 (H1 と J1 の間) への VIN は J3 の下のビアから In2 の線で右端 → FFC の左 → H1 の左を通す (VBUS 島は右端をあけた)
  - HD3SS460 → Pmod のレーンの N 側の長さ合わせは、同じ高さの 45° の山 (ML0 は 2 つ、ほかは 1 つ)
  - レセプタクルの VBUS ピンは細い線 (B4 はビア 1 個、B9 は A4 経由) でつないでいるので、大電流向きではない (Air 2 程度を想定)

## メインレーンの引き直しと電磁界解析 (2026-12-02 / 12-03)

- メインレーンは、J1 (Pmod) → AC 結合の C → DP J2 / HD3SS460 U1 の全区間を、circuitpnr の差動配線で 1 回で引く (`tools/cpnr_lanes.py`、circuitpnr 9bc81ad 以降が必要)。
  - DP のパッド (P / GND / N が 0.5 mm 間隔) からも、cpnr が結合したまま引き出す。
  - J1 → C → J2 / U1 を 1 本のレーンとして、レーン全体で N − P = +4.13 mm にそろえる (`diff_pair_lanes`、`diff_pair_skew_target`)。ヘッダの 1 列目 (P) が長い分を補う。
    - 縮められない J1 側の差を先に数えるため、J1 側のペアを先に引く (`diff_pair_order`)。
  - ビア 0、スタブ 0 (シャント R1〜R16 は線の上に載せた)。ペアの間には何も通らない。
  - 2026-12-02 の版 (f13ac2c) は、C → J1 とパッドからの引き出しを手で描いていた。それとの比較は [em/RESULTS.md](em/RESULTS.md) にある。
  - Type-C 版の USB-C J2 → U1 (SS) のうち、A 列の CTX1 と CRX2 も circuitpnr で引く (`tools/cpnr_ss.py`、circuitpnr 8f94f06 以降、2026-12-03)。
    - CRX2 は両端で P/N が逆なので、cpnr が X 字に交差させる (各線ビア 2 個)。ビアの横の GND ビアも cpnr が置く。ただし 2 か所は SBU1 / SBU2 と CTX2P の線がじゃまで入らない。
    - U1 の手前で 0.2 mm に絞る (`diff_pair_neck_width`)。U1.5 のすぐ隣を CTX2P が下りているため。
    - B 列の CTX2 と CRX1 は、まだ手配線。B 列ピンを列間のビアで落とす処理に、circuitpnr がまだ対応していないため。cpnr_ss.py では障害物として残す。
- 作り方: 992b1c8 の基板に `tools/relay_lanes.py` (シャント、C、J1 周りの抜き、Type-C の SS 修正を置き直す) を適用し、`tools/cpnr_lanes.py` を実行する。Type-C 版はさらに `tools/cpnr_ss.py` を実行する。そのあと `tools/build.sh Pmod_DP_Main Pmod_DP_TypeC` を通す。
  - `gen_pcb_*.py` と `--regen` にはこの手順が入っていない。`--regen` のあとは、これらを再適用すること。
- 全長 P / N (mm) は次のとおり。

  | ペア | DP 版 | Type-C 版 |
  |---|---|---|
  | ML0 | 20.63 / 24.76 | 27.73 / 31.86 |
  | ML1 | 19.92 / 24.05 | 25.10 / 29.23 |
  | ML2 | 19.80 / 23.93 | 25.93 / 30.05 |
  | ML3 | 20.32 / 24.44 | 26.64 / 30.78 |

  Type-C 版の ML0 は、P が J1 のパッドの下を回り込むので約 3 mm 長い。

- J1 (Pmod ヘッダ) のフットプリントは `pmod_dp:Conn_Pmod_Spec_B_Thin_HS` にした (レーンのピンの内層パッドを削除)。
  - In1 / In2 / B.Cu に r 1.05 mm の抜きを入れた。
  - In2 / B.Cu は、ピン列全体を矩形で抜いた (パッド中心から 1.25 mm)。
  - 引き直し前の最大の不連続は J1 で、TDR は 56 Ω だった。これが 73〜76 Ω に改善した。
- Type-C 版の SS 区間の修正
  - 線幅を 0.27 mm にした (CTX2 / CRX1。cpnr の CTX1 / CRX2 は 0.25 / 0.25 で、U1 の手前だけ 0.2)。
  - ペアのビアの横に GND ビアを置いた。
  - B.Cu を通る区間の真上の In2 は GND の島にした。
  - B 列ビアの周りの抜きを広げた。
  - CRX2N のビアは上記のとおり。
- openEMS の結果は [em/RESULTS.md](em/RESULTS.md) にまとめた (図は `em/fig/`)。2.5 GHz で全ペアが目安を満たす。
  - 目安は Sdd21 > −7.5、Sdd11 < −12、Scd21 < −20、クロストーク < −30 dB。
  - 引き直し前は、main / ln の Sdd11 が −9.2〜−10.7 dB、ss CRX2 の Scd21 が −14.7 dB で、目安を外れていた。
  - 計算は `em/run.sh` で行う。openEMS のランプドポートは P と N の振幅がずれるので、2 回目で補正している (`--nscale`)。

## 固定

- メイン基板は M2 穴 2 個 (DP 版はレセプタクルの手前の左右、Type-C 版はレセプタクルの横と FFC の下)。スペーサーで机などに当てて支える
- AUX 基板は穴なし (軽いので Pmod だけで支える)

## 部品

主要部品は JLC 在庫で実装する。手持ち (parts-ledger) で使えるのは USB-C 16 ピン (C165948、空き 5)、PTC 500 mA (C20978、空き 5)、
抵抗類。Pmod 直角ヘッダ (オス、C41417354) は空き 0。

| 部品 | 品番 | LCSC |
|---|---|---|
| DP レセプタクル | HDGC DP-GD-120PWB | C7425333 |
| USB-C (alt mode) | Molex 105450-0101 | C134092 |
| USB-C (5 V 入力) | HRO TYPE-C-31-M-12 | C165948 |
| SS mux | TI HD3SS460RHRT | C2150882 |
| PD PHY | onsemi FUSB302BMPX | C132291 |
| ロードスイッチ | TI TPS25221DBVR | C470965 |
| ESD (DP 版) | TI TPD4E05U06DQAR | C138714 |
| FFC コネクタ (垂直) | XUNPU FPC-0.5AL-12PB | C3446047 |

## 未確定事項・実機で確認すること

- AMSEL のレベル (データシート上は H = 4 レーン、Rev.B も H)
- FFC ケーブルの向き (逆面ケーブルで n ↔ n になること)、垂直コネクタのフットプリント (XUNPU の図面から作成、JLC の実装プレビューで確認)
- (済) Type-C 版の小径ビア → 0.45 / 0.2 に変更 (2026-11-25)
- DP 版のアイ開口 (旧版より配線が長い: 約 20〜25 mm、旧版はほぼ最短。電磁界解析では 2.5 GHz で Sdd21 −0.6〜−0.7 dB)
