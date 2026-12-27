# Pmod DisplayPort 2 枚構成 動作確認手順 (JLC 2026-12 ロット)

対象 (parts-ledger queue の記録、JLC W2026120702464563、2026-12-24 到着):

| 基板 | queue | commit | JLC |
|---|---|---|---|
| Pmod_DP_Main (DP) | pmod_dp_main | e19b9d2 | Y218 / SMT026120662800 |
| Pmod_DP_TypeC (USB-C alt mode) | pmod_dp_typec | a0c77c9 | (同じ注文) |
| Pmod_DP_AUX | pmod_dp_aux | 992b1c8 | (同じ注文) |

リポジトリの基板データ (.kicad_pcb / fab) は 3 枚とも発注した commit から変えていない (a0c77c9 以降の変更はファームとこの手順書だけ)。

## 1. 発注後にわかった問題と、届いた基板での扱い

| # | 基板 | 問題 | 届いた基板での扱い |
|---|---|---|---|
| 1 | Main | **J2 (HDGC DP-GD-120PWB, C7425333) は沈み込み型 (1.6 mm 板用)**。推奨パターンは基板端から 17.30 x 10.95 mm の切り欠きが要るが、フットプリントは切り欠きを F.Fab に描いただけで Edge.Cuts に無い。JLC が 2026-12-16 に指摘 (DNP 推奨で回答待ちだった) | 下の 1.1 のとおり手で切り欠いて後付け。測定がよければ次版で外形に切り欠きを足す (部品は変えない) |
| 2 | 3 枚 | J1 (Pmod 直角 2x6, C41417354) は手配部品 (JLC は実装しない) | 手はんだ。手持ち 40 個あり |
| 3 | TypeC | AUX Pmod 3 番は AMSEL から VBUS_EN (100k プルダウン) に変わった。旧 Rev.B 用ビットストリームは 3 番をオープンドレインで離すだけなので **VBUS が出ない** | ファームは変えず、`BOARD=pmod_dp` のビットストリームで 3 番をプッシュプル (cpu_io_out[26] = FW の VBUS_EN) にした。AMSEL は基板の R21 で H 固定 |
| 4 | TypeC | B 列 CTX2 / CRX1 は手配線のまま (cpnr 置き換えは openEMS で不採用)。設計上の問題ではない | そのまま |
| 5 | 3 枚 | 未確認事項: 垂直 FFC フットプリント (図面から自作)、ケーブルの向き (逆面 Type B で n↔n のはず) | 2.1 で確認 |

### 1.1 Main の J2 (切り欠きと後付け)

1. J2 が付いてきたか確認する (JLC に DNP で回答していれば未実装)。部品は JLC の個人在庫 (Parts Manager) に残っていればそこから、無ければ LCSC で C7425333 を買う (parts-ledger の在庫には無い)。
2. 切り欠き: 基板の DP 側の端から奥行き 10.9 mm、幅 17.3 mm を J2 の中心 (基板の中央) に合わせて切る。左右に 2.35 mm ずつ縁が残る。0.1〜0.2 mm 大きめでよい。
   - 縁には後ろのシェル脚の穴 (外側の端から 1.2 mm) が入る。脚のパッドの縁と切り口は約 0.55 mm しかないので削りすぎない。
   - 切り口に In2 (+3V3) が出る (In1 / B.Cu は GND)。シェルは GND で、切り口との隙間は片側約 0.45 mm。**切り口をマニキュア / UV レジスト / カプトンで絶縁する**。
3. J2 を差し込み、20 ピンとシェル脚 4 本・位置決めペグ 2 本を合わせてはんだ付け。本体は基板の裏に約 1.9 mm 出る (隣のスロットの基板に当たらない向きで挿す)。
4. 2.2 の抵抗チェックで **+3V3–GND がショートしていない**ことを必ず確認してから電源を入れる。

## 2. 電源投入前

### 2.1 目視

- 全基板: ブリッジ・未はんだ・部品の向き (Main U1 TPD4E05U06、TypeC U1 HD3SS460 / U2 FUSB302B / U4 TPS25221 の 1 番ピン)。CPL を補正した部品 (Main U1・J2、TypeC U1/U2/U4、J2 Molex 105450、J3 給電 USB-C) は特に。
- 未実装であるべきもの: Main C9, R9–R18, J4 / TypeC C9, R9–R18, R22, J5 / AUX R5, R6, J3。
- FFC: 3 枚とも垂直コネクタ、ピン 1 が Pmod 側。ケーブルは**逆面 (Type B)** を上に出して隣の基板へ弧を描いてつなぐ。差し込み後、両端で同じ番号どうしがつながっていることを 2.2 の導通で確かめる (例: Main FFC 7 ↔ AUX FFC 7 = HPD)。

### 2.2 抵抗・導通 (電源なし、テスタ。値は回路図からの期待値)

Main (J1 に Pmod を挿す前、J1 のピンで測る):

| 測定 | 期待値 |
|---|---|
| +3V3 (J1-6/12) – GND (J1-5/11) | ショートでないこと (コンデンサ充電で数 kΩ 以上へ上がる) |
| J1-1/2/3/4/7/8/9/10 (レーン) – +3V3 | 各 49.9 Ω |
| レーンの P–N (例 J1-1 – J1-7) | 約 100 Ω |
| J2 のレーンピン – GND | 開放 (AC 結合) |
| J2-18 (HPD) – GND | 100 kΩ |
| J2-13/14 (CONFIG1/2) – GND | 1 MΩ |
| J2-20 (DP_PWR) – +3V3 | 1 Ω 未満 (PTC 500 mA) |
| J2 シェル – GND | 0 Ω、シェル – +3V3 は開放 (切り欠きの絶縁確認) |

AUX (J1 のピン):

| 測定 | 期待値 |
|---|---|
| +3V3 – GND | ショートでないこと |
| J1-1 (AUX_P) – GND / – +3V3 | 各 100 kΩ (+3V3 と GND の間の分圧) |
| J1-7 (AUX_N) – GND / – +3V3 | 各 100 kΩ |
| FFC 2 (AUX_P 線路側) – GND | 100 kΩ、FFC 3 (AUX_N) – +3V3 は 100 kΩ |
| J1-2/3/4/8/9/10 ↔ FFC 7/11/9/10/5/8 | 導通 |

TypeC (J1 のピンと J3 給電 USB-C):

| 測定 | 期待値 |
|---|---|
| +3V3 – GND | ショートでないこと |
| レーン – +3V3 / P–N | 49.9 Ω / 約 100 Ω |
| VIN (J3 VBUS) – GND | ショートでないこと (10 µF が充電される) |
| VBUS (J2 A4) – GND | 10 kΩ (ブリーダー) |
| FFC 11 (VBUS_EN) – GND | 100 kΩ |
| FFC 5 (EN) / FFC 10 (POL) – +3V3 | 10 kΩ |
| FFC 7 (INT_N) / 8 (SCL) / 9 (SDA) – +3V3 | 4.7 kΩ |
| J3 CC1 / CC2 – GND | 5.1 kΩ |

## 3. 電源投入

FPGA の書き込み: `openFPGALoader -b tangprimer25k --write-sram <.fs>` (各 eda ディレクトリでは `make run`)。UART は Dock の USB シリアル (115200)。

1. Dock だけで電源を入れ、何も挿さずに 3.3 V を確認 (ここで Dock の電流を控える)。
2. 電源を切り、Main (または TypeC) を **J5** (メインレーン、FPGA A11/A10 ほか)、AUX を **J6** (AUX_P = F5、HPD/INT_N = G7、USB-A ポート側の端のスロット。部品面を上、Pmod の辺を手前にすると左端。J5 は真ん中、J4 は USB-C 側の端。Dock にシルクは無い。位置は Dock iBOM の座標 (J6 x=103、J5 x=126、J4 x=149、USB-A J13 x=107、USB-C J8 x=161) から) に挿して FFC をつなぐ。ビットストリームの pins.cst (mappmod --direction right-to-left) でこの割り当てを確認済み。シンクはまだつながない。
3. 電源を入れ、Dock の消費電流の増え方を見る (Main / AUX は抵抗分のみで数 mA。49.9 Ω は FPGA が駆動するまで流れない)。各基板の +3V3 を確認。
4. TypeC のみ: J3 に 5 V (PPPS などの USB-C 電源) を**電流制限 0.5 A**でつなぐ。VBUS_EN が L なので J2 の VBUS は 0 V、VIN 側の消費はほぼ 0。
   電流が流れる / VBUS に電圧が出ていたら止める。

## 4. 機能テスト

ビットストリーム (このワークツリーでビルド済み、Gowin 1.9.12、両方とも TNS 0。162 MHz の余裕は数十 ps しかない):

| 用途 | ファイル | ファーム |
|---|---|---|
| Main (DP) | `eda/display_port_tpg/build/tangprimer25k/impl/pnr/dvi_out_tpg.fs` | bootrom-rs-board (4 レーン RBR、800x600@60) |
| TypeC | `eda/display_port_typec/build/tangprimer25k_pmod_dp/impl/pnr/dp_typec.fs` | bootrom-rs-typec (PD + alt mode、4 レーン 1080p60) |

ファームは 2026-08-06 に旧 Type-C 基板 + XREAL Air 2 で映像が出た状態 (f5a1c7d) と同じソース。ファームだけ替えるときは
`rtl/displayport/test/sw-rs/load_fw.py <bin> --port /dev/ttyUSB1 --monitor` (再合成不要)。

### 4.1 Main (DP)

| 順 | テスト | 合格 |
|---|---|---|
| 1 | 書き込み後、UART に起動ログ | ログが出る、HPD 待ち |
| 2 | DP モニタを接続 → HPD | HPD 検出のログ (HPD は Main の 100k プルダウン → 10k → FFC 7 → AUX 2) |
| 3 | AUX: DPCD 読み出し (DPCD rev、MAX_LINK_RATE、MAX_LANE_COUNT) と EDID | 値がそろって読める、AUX のエラー / タイムアウトなし |
| 4 | リンクトレーニング 4 レーン RBR | CR → EQ が全レーンで成功 (LANE0_1/2_3_STATUS = 0x77、INTERLANE_ALIGN) |
| 5 | 映像 | モニタに 800x600 のテストパターンが出て、10 分以上途切れない |
| 6 | 抜き差し | HPD の再検出から再トレーニングして映像が戻る |

### 4.2 TypeC (USB-C alt mode)

シンクは旧基板で実績のある XREAL Air 2 (または DP alt mode 対応の USB-C モニタ)。

| 順 | テスト | 合格 |
|---|---|---|
| 1 | 書き込み後、UART | `[SRC] FUSB302B DEVICE_ID = ..` が 00 / FF 以外で読める (I2C と FFC 8/9 の確認) |
| 2 | シンク接続、PD | `[PD]` トレースで Source_Capabilities → Request → Accept → PS_RDY。**PS_RDY の前後で VBUS_EN が H → J2 VBUS が 5 V** になる (それまで 0 V) |
| 3 | 給電 | VBUS 4.75 V 以上、J3 の電流がシンクの消費 (Air 2 は 1 A 未満) で安定。電流制限を 3 A に上げてよい |
| 4 | alt mode | Discover Identity / SVIDs / Modes → Enter Mode → Configure (ピンアサイン C) が ACK、向き (POL) のログ |
| 5 | HPD (Attention VDM) | HPD の仮想レジスタが立つ (Air 2 は Configure から約 20 秒) |
| 6 | AUX: DPCD / EDID | HD3SS460 経由で読める |
| 7 | リンクトレーニング 4 レーン | CR → EQ 成功 |
| 8 | 映像 | 1080p60 が出て 10 分以上途切れない (Air 2 は AUX が 1 秒止まると切れる。FW は 100 ms ごとにポーリング) |
| 9 | ケーブルを裏返す | POL が反転しても 1〜8 が通る |
| 10 | 発熱 | U1 (HD3SS460)、U2 (FUSB302B、VCONN)、U4 (TPS25221) を指で触れて熱くない |

### 4.3 不合格のときに見るところ

- AUX が通らない: AUX 基板のバイアス (FFC 2 / 3) と FFC の向き。旧 DP 版と同じ 49.9 Ω プルアップを試すなら AUX の R5 / R6 (手持ちあり) を付ける。
- HPD が来ない (Main): FFC 7 と AUX J1-2 の導通、Main の R19 / R20。
- VBUS が出ない (TypeC): `BOARD=pmod_dp` のビットストリームか (Rev.B 用は出ない)、FFC 11 が H か、U4 の EN。
- トレーニングが特定レーンで落ちる: J1 のはんだ (直角ヘッダ)、Main は J2 のはんだと切り欠きの浮き。

## 5. 結果

### 5.1 TypeC (2026-12-26)

XREAL Air 2 で全項目合格。基板は無修正、不具合はすべて FW だった。

- FUSB302B DEVICE_ID 0x91。PD 5V 3A 契約、Discover Identity / SVIDs / Modes / Enter Mode / Configure すべて ACK、HPD は Configure から約 0.2 s。
- 4 レーン RBR (cr=3, eq=1)、1080p60 を 10 分、シンボルエラー 0。U1 / U2 / U4 発熱なし。
- 両向き OK: `PD state: ... cc=10` → POL=0、`cc=01` → POL=1。裏返すのは**基板 (J2) 側のプラグ**。Air 2 側の端を裏返しても基板側の CC は変わらない。
- FW の修正: 開放 CC を Rd と誤判定 (30205f5)、状態コードの書き込みが VBUS_EN / EN を 0 にしていた (a3c3359、映像が十数秒で消える原因)、AUX 失敗の累計で video off、起動時の VBUS 断 0.5 s (0dd9175)、CC ログ (1249173)、ROM パスをこのチェックアウトに (be1386b)。
- FW は rustc 1.96.0 (sw-rs/rust-toolchain.toml)。1.100 は imem を超える。
- 書き込み: Dock の USB Debugger (シリアル 2023102515) を `openFPGALoader --busdev-num <bus:dev> --write-sram`、UART は if01 (この PC では /dev/ttyUSB2)。`load_fw.py` は CPU だけリセットし cpu_io_out は残る。S1 長押しは全体リセット。
- 未解決: AUX の単発タイムアウトが約 5 回 / 分 (再試行で回復、映像に影響なし、原因未調査)。ビットストリーム書き込み直後の 1 回目は Air 2 の HPD が立たないことがあった (CPU 再起動で回復)。

### 5.2 TypeC + 新しい XREAL (VID 3318 / PID 0436、2026-12-26)

- DPCD 1.4、最大 HBR × 4 (リンクは RBR × 4 固定)。シンボルエラーカウンタが有効。Status Update の応答は映像中でも HPD=0 (HPD=1 は Attention 0x8A のみ)。
- PS_RDY を Accept の直後に送ると GoodCRC が返らず (I_RETRYFAIL)、約 1.2 s 後に Hard Reset。Accept から約 30 ms (tSrcTransition) 待って送る (e19a55e)。
- 装着しないと電源投入から約 15〜16 分で HPD を下げ (Attention 0x0A)、PD も AUX も無応答になる (2 回再現)。かけ直し・ボタンでは戻らない。VBUS 断 0.5 s では戻らず 2 s で戻る。
- FW の対応: 連続 12 回 (~10 s) の AUX 失敗かリンク状態 ≠ 77h でセッションをやり直す (VBUS 2 s 断から、0d5e07a)、リンク状態 ≠ 77h が 3 回なら VBUS を切らずに再トレーニング (a99e801)、HPD が 20 s 来なければやり直す (cycle CSR で計時、892d7ae)。ケーブル抜き差しから自動で映像復帰を確認。imem は 16384 / 16384 B で満杯。
- 放置試験 (2026-12-26、付属ケーブル POL=1、約 8 時間): 休止は映像開始からほぼ正確に 920 s ごと (35 回)。毎回自動で映像が戻り、HPD 低下から video on までは 14〜74 s (大半 14〜27 s)。その場の再トレーニングは 15 回とも 6 s 後に失敗してやり直しになっている (原因未調査、ログを足す imem が無い)。休止とは別に、リンク正常 (77h) のまま HPD=0 の Attention を約 2 s ごとに送り続けるセッションがある (映像への影響は未確認)。
- 最新 FW を内蔵したビットストリーム (892d7ae の FW、セットアップ余裕 +0.024 ns) を SRAM に書き込むと、UART ロードなしで 1 回目から学習・映像まで通った。
- 起き上がり直後は、映像開始直後に CR=0 / ALIGN=0 になり XREAL が HPD を約 1.6 s 下げる (再リンク要求) ことがある。やり直しで回復。

シンボルエラー (各 10 分前後、RBR × 4):

| 条件 | 時間 | L0 | L1 | L2 | L3 |
|---|---|---|---|---|---|
| 元のケーブル POL=1 | 10.5 分 | 13 | 10 | 14 | 1 |
| 元のケーブル POL=1 (挿し直し後) | 12 分 | 72 | 61 | 371 | 1 |
| 元のケーブル POL=0 | 10.5 分 | 18 | 39 | 24 | 4 |
| XREAL 付属ケーブル POL=1 | 10.5 分 | 66 | 37 | 24 | 0 |

- L0〜L2 は向き・ケーブルによらず BER 約 1e-11〜6e-11、L3 は常に 1 桁少ない。L2 の 371 は一度の挿し方で出たもので再現せず。DP の要求 1e-9 に対して余裕あり、映像の途切れなし。
- 向きで USB-C 側の SS ペアが入れ替わっても傾向が変わらないので、USB-C 側ではない。他の SERDES 系 (DVI 1080p でレーン別トリムが要った等) の経験からも、Pmod 基板よりも Tang Primer 25K の Dock / SoM 側によるものと見ている。
