# EasyCDR トレースリンク (Phase 1: 8b10b リンク層)

EasyCDRを使った省ワイヤ高速トレース取得ツールのリンク層です。
1本の差動ペアだけで(クロック配線なしで)ターゲットFPGAから
ホストFPGAへデータを送ります。

## 構成 (Phase 1: リンク層ループバックテスト)

| 項目 | 内容 |
|---|---|
| ラインレート | 1Gbps (ペイロード800Mbps) |
| リンク層 | 8b10b + K28.5コンマ (16ワードフレーム: K×1 + データ×15) |
| TX | easycdr_trace_tx_core (ファミリ非依存) + OSER10 (FCLK500MHz/PCLK100MHz) |
| 8b10bエンコーダ | rtl/displayport/src/encoder_8b10b.sv を流用 |
| RX | EasyCDR 10bit + Word Alignment + 8B/10B Decoding 構成 (PCLK 125MHz) |
| RX出力 | dout_o[8]=Kフラグ, [7:0]=デコード済みバイト, align_flag_o, error_o |

物理層・ピン配置は gowin_easycdr_1g2_sample と同一です
(ExtEasyCDR×2 + パッシブUSB-Cケーブル、TX=G7/G8、RX=G11/G10、
RXオンチップ100Ω終端 + CTLE=HIGH、TX DRIVE=16mA)。

## 観測

| ピン | 信号 | 正常時 |
|---|---|---|
| B2 | o_dat_lock | High (アライン成功+コンマウォッチドッグ~65µs) |
| C2 | o_dat_err | Low (カウンタ不一致 or 8b10bデコードエラーでパルス) |
| E1 | dout_flag_xor | 82µs周期の方形波 (コンマ256個毎にトグル) |
| - | O_ERROR | 8b10bデコードエラーのスティッキーフラグ (Low正常) |

## ビルド

```sh
QT_QPA_PLATFORM=offscreen make synthesis GW_SH=~/gowin/1.9.12/IDE/bin/gw_sh
make run
```

## Phase 2: キャプチャバッファ + UARTダンプ

受信ペイロードを16KiBのBSRAMバッファに取り込み、UART (BL616経由、
C3=TX / B3=RX、115200 8N1) でホストにダンプします。

- プロトコル: ホストから `S` でキャプチャ開始 (バッファ満杯で `K` 応答)、
  `D` で16384バイトの生ダンプ
- ホストツール: `host/trace_dump.py -p /dev/ttyUSBx`
  (カウンタ連番の連続性を検証)

## トレースIP (`rtl/trace/easycdr_trace_tx.veryl`) とトリガ付きキャプチャ

TX側はIP化されており、ユーザーデザインには次を置くだけです:

```verilog
easycdr_trace_tx #(.WIDTH(16), .TS_BITS(24)) u_trace_tx(
    .clk(link_parallel_clk),   // ラインレート/10 (1Gbpsなら100MHz)
    .rstn(rstn),
    .sig(any_signals),         // WIDTHビット (非同期入力可、内部で2FF同期)
    .o_symbol(tx_symbol),      // → OSER10 D0..D9 (bit0が先頭)
    .o_overflow());
```

+ デバイス依存部 (PLL / OSER10 / 差動OBUF) は各ターゲットのtop.vを参照。
`WIDTH` は8の倍数で任意 (レコードのdataバイト数=WIDTH/8、**チャネル拡張は
パラメータ変更のみ**)。変化検出はパイプライン化済み (GW1Nで100MHz達成)。

ホスト側はリングバッファ + トリガ + プリトリガをサポート:

| コマンド | 内容 |
|---|---|
| `S` | 即時キャプチャ (バッファ全体を新規に埋める) |
| `T` mask[DB] value[DB] | トリガ条件 `(data & mask) == value` を設定 (LSBファースト) |
| `A` post_hi post_lo | トリガ待ちでアーム。トリガ後 `post` エントリ書いて凍結。
  残り (バッファサイズ − post) が**プリトリガ履歴**になる |
| `D` | 時系列順 (最古から) に2バイト/エントリでダンプ |
| `?` / `F` / `X` / `Z` / `P` | デスクリプタ / TX フラグ / 逆方向チャネル転送 / 中止 / パルスリセット (後述) |
| `L` | **リンク診断** 14 バイト: status (bit0 lock, bit1 align, bit2 desc, bit3 comma 監視, bit4 IP reset, bit7 受信クロック無応答)、VER、前回 `L` 以降の K28.5 / K28.1 / 復号誤り / K28.2 / K28.4 / データ語 の各 u16 (飽和) |

```sh
# Nano9KのS2押下 (bit8) をトリガに、前後半分ずつ取得
python3 host/trace_view.py -p /dev/ttyUSB2 --trigger 0x0100 0x0100 --post 8192
```

### ホストトランスポートの差し替え (USBコア接続用)

`trace_capture` はホスト側を**バイトストリーム (valid/ready)** で抽象化しており、
UARTは top.v 側で外付けしているだけです。USB CDC等のコアは次の5本を
`clk_sys` (50MHz) ドメインで繋げば、そのまま同じコマンドプロトコルで動きます:

```verilog
.h_rx_valid (host→FPGA バイト有効), .h_rx_data ([7:0])   // 受信側は常時ready
.h_tx_valid (FPGA→host バイト有効), .h_tx_data ([7:0]), .h_tx_ready
```

UARTボーレートは top.v の `UART_BAUD` 1箇所。BL616ブリッジ向けに
921600 / 2000000 のビルド変種を `variants/` (非管理) に作って試行中。

### USB 2.0 HS トランスポート (`make USB=1`, 2026-09-30 実装・実機未確認)

`eda/usb_device` の USB デバイスコア (rtl/usb、EP1 をバイトストリームにする
`EP1_STREAM=1`) と Gowin PHY を 25K トップに統合した変種。ダンプ 32 KB が
UART 115200 の約 2.8 s から約 2 ms (20 MB/s) になる。

- 配置: Pmod USB 基板が pmod2 (A、受信側) + pmod1 (B、送信側) を占め、その
  480 MHz 4 相クロックが BANK6/7 の HCLK グループを使い切るため、ExtEasyCDR
  モジュールは **pmod0** へ移る (RX = レーン L0 = pins 1/7 = F5/G5、逆方向
  Manchester = レーン L1 = pins 2/8 = G7/G8、BANK0/1 の HCLK グループ、PLL_T)。
  自己試験送信器は組み込まない。ピン制約は `pins_usb.cst`、SDC 追加分は
  `timing_usb.sdc`。
- `clk_sys` は USB の 60 MHz PLL 出力 (UART 分周と Manchester の周期は
  `SYS_HZ` から算出)。UART も残り、最後にコマンドを送った側へ応答が返る。
- EP1 IN は 512 B 揃うたびに送り、約 1 ms 途切れたら残りを短パケットで、
  直前が満杯パケットなら ZLP を送る (= ホストの読み出しがメッセージ境界で
  終わる)。ブラウザ UI の WebUSB トランスポートはこの動作を前提にしている。
- ホストスクリプトは `host/trace_transport.py` 経由で `--usb` (pyusb、
  1209:0001)、`-p ポート` (pyserial)、`--url` (serial_bridge) を選べる
  (`trace_view.py --usb`, `ctrl_test.py --usb`, `link_ber.py --usb`,
  `decoder_probe.py --usb`, `trace_dump.py --usb`)。ベンダ要求 0x01 は
  `'T'` + {os_tick, vbus, rx_align, hs} を返す。

## Phase 3: タイムスタンプ付きトレースレコード

TX側が信号の変化を検出してレコード化し、リンクへ流します。

- レコード形式: `[K28.1][ts 7:0][ts 15:8][ts 23:16][data 7:0][data 15:8]`
  (ts=100MHzリンククロックのサイクル数=10ns単位、K28.2=FIFO溢れ通知、
  K28.3=アイドル充填)
- TX: `rtl/trace/trace_frontend.veryl` (2FF同期→変化検出→16段レコードFIFO→バイト直列化)
- デモ信号: 8bitカウンタ (2.56µs毎に+1) + UART RX線の生波形
  (ホストのコマンド自身がイベントとして記録される)
- RX: {Kフラグ,バイト}の9bitエントリでキャプチャ、`D`で2バイト/エントリの
  32KiBダンプ
- ホストツール: `host/trace_view.py -p /dev/ttyUSBx` (レコードをデコードして
  タイムスタンプ/Δt付きで表示、`-o`でCSV保存)

## Tang Nano 9K 送信側 (TARGET=tangnano9k_pmod)

「安価なターゲットFPGA→GW5Aホスト」の非対称構成です。GW1NR-9Cは
TX専用 (EasyCDRは受信側だけのIP) で、共通RTL (rtl/trace/、Veryl) をそのまま
使います。

- ラインレート: 27MHz×37/2×2 = **999Mbps** (ホストの1Gbps設定に対し
  -1000ppm。CDRの±5000ppm許容内なのでホスト側は無変更)
- クロック: rPLL 499.5MHz (VCO 999MHz) + CLKDIV/5 = 99.9MHz
- TXピン: pmod0 ピン2/8 = ExtEasyCDRレーンL1 (IOB8真性ペア、pin26/25)。
  ツールがo_serial_pをAサイド (pin25=PMODピン8=L1_N) に置くため、
  OSER10のD入力で全ビット反転して線路極性を合わせている
- デモトレース入力: 2.56µs周期カウンタ + **ボタンS2** (押すとホスト側の
  trace_view.pyにタイムスタンプ付きイベントが現れる)
- LED: lock (PLLロック) / heartbeat

```sh
DISPLAY= QT_QPA_PLATFORM=offscreen make synthesis TARGET=tangnano9k_pmod GW_SH=~/gowin/1.9.12/IDE/bin/gw_sh
make run TARGET=tangnano9k_pmod
```

接続: Nano9K pmod0のExtEasyCDR ⇔ USB-Cケーブル ⇔ 25K pmod2のExtEasyCDR。
ホスト側は既存のtangprimer25kビットストリームのままでOK
(ホスト自身のTX(pmod0)は未使用になるだけ)。

クロスファミリ検証はsimで実施済み: Nano9K TXネットリスト (GW1N simライブラリ)
の送信波形を記録し、25K RXネットリスト (GW5A simライブラリ) に再生する
2段方式で、-1000ppmオフセット込みのロックとボタンイベントの記録を確認。

## Tang Primer 20K 送信側 (TARGET=tangprimer20k)

Nano9K 送信側と同じ構成 (デモ信号 → `easycdr_trace_tx` → OSER10 → LVPECL33E、
Manchester 逆方向制御チャネル付き) を GW2A-18C (Primer 20K Dock) に移したもの。
riscv-veryl (同じボードで Linux が動く RISC-V コア) の CPU トレース出力の
物理層をこの構成で先に確かめる (riscv-veryl 側は同じクロック・ピンを流用する)。

- ラインレート: 27MHz × 37/2 × 2 = **999Mbps** (`RATE=742M5` で 27 × 55/4 × 2 = 742.5Mbps)。
  rPLL (VCO 999 / 742.5MHz) + CLKDIV /5
- ExtEasyCDR モジュールは Dock の **pmod1** (`eda/targets/tangprimer20k/pmod_ports.csv` の番号。
  FPGA ピン P11/R11/M15/J16 + T11/T12/M14/J14 で確認する)
  - TX: pmod1 ピン 2/8 = レーン L1 = **IOR17 真性ペア** (R11 = A パッド = ピン 2 = L1_P)。
    A パッドが正側なので Nano9K と違い**極性反転なし** (`TX_INVERT=0`)
  - 逆方向制御 RX: pmod1 ピン 1/7 = レーン L0 = IOR24 (T11 = A パッド = ピン 7 = L0_N) → `CTRL_INVERT=1`
  - Dock の pmod0 / pmod1 はピン 1/7・2/8・3/9・4/10 がすべて真性ペア (bank 3 / bank 2、3.3V)。
    pmod2 / pmod3 は一部だけ
- リセットボタン無し (コンフィグ直後のパワーオンリセット + PLL ロック、ホストの `P` / 制御チャネルで
  ソフトリセット)。Dock のボタン T10 (SSPI ピン、`use_sspi_as_gpio`) がデモのトレース入力
  (マップ `maps/primer20k_demo.map` = `count:8:dec, btn:1, spare:7`)
- LED: L16 = PLL ロック、L14 = ハートビート
- 実績 (Gowin 1.9.12、2026-11-14): Logic 992/20736 (5%)、Fmax clk_in 197MHz / txclk_par 205MHz
  (制約 27 / 99.9MHz)。**実機未確認**

```sh
DISPLAY= QT_QPA_PLATFORM=offscreen make synthesis TARGET=tangprimer20k GW_SH=~/gowin/1.9.12/IDE/bin/gw_sh
make run TARGET=tangprimer20k
```

接続: Primer 20K Dock の pmod1 の ExtEasyCDR ⇔ USB-C ケーブル ⇔ 25K の pmod2 の ExtEasyCDR
(25K は既存の tangprimer25k ビットストリームのまま)。確認手順は下の「診断と自己試験」の 2〜3。

**実機確認 (2026-11-16)**: `ctrl_test.py` ALL OK (逆方向制御チャネル含む)。8b10b 誤り率 (`link_ber.py` / 毎秒集計):

| 送信内容 | 999 Mbps | 742.5 Mbps |
|---|---|---|
| デモ (リンク使用率 ~1%、ほぼコンマ/アイドル) | 4e-9 (30 s で 12) | 0 (2.2e9 シンボル) |
| `STRESS=1 TRACE_WIDTH=64` (毎 sclk 新値 = リンク飽和) | **~1e-5** (1000〜3800/s) | 0 (20 s、~1.5e9 シンボル) |

飽和時のランダムなデータパターンで 999 Mbps は余裕がない (25K 自己ループの 1G 誤り 0 は軽負荷での値)。
同じ送信コアを CPU + DDR3 の大きなデザイン (riscv-veryl の CPU トレース) に入れると 999 Mbps では
6e-3 超まで悪化したため、高負荷用途は 742.5 Mbps を使う。`STRESS=1` は T10 押下中に値を止める。

## RVT=1: riscv-veryl CPU トレースの復号と統計 (25K)

riscv-veryl (`cpu_trace` ブランチ、doc/cpu_trace.md) の Primer 20K が送る RVT v1 CPU トレース
(1 命令 ≈ 1 B のフロー形式) を 25K 上で復号し、統計を取る。

```sh
make RATE=742M5 RVT=1          # build/tangprimer25k_rvt_742m5
host/rvt_stats.py -p /dev/ttyUSB5 --loop 2 --map <linux>/System.map
host/rvt_stats.py -p /dev/ttyUSB5 --hot 0x95b00000 4 0b0001 --recent 16   # ユーザ空間 16 B ビン
```

- `rtl/trace/rvt_decoder` (受信クロックで 1 語 / クロック): PC 復元、命令語、トラップ cause/tval、
  TIME パケット。誤りは次の SYNC で再同期。
- `rtl/trace/rvt_stats` + `rvt_hist`: 命令ミックス ({特権, 16/32 bit, 分類})、トラップ cause、
  PC ホットスポット 1024 ビン (base / shift / 特権マスク)、直近 64 レコード、直近 16 トラップ、
  区間カウンタ。ヒストグラムは 2 バンク交替なので取りこぼしなく区間毎の値になる。
- `rtl/trace/rvt_host`: ホストコマンド 'V' (スナップショット + 1488 語 = 5.9 KB、115200 bps で約 0.5 s)、
  'H' (ホットスポット窓)。trace_capture と同じ UART に並置 (キャプチャ / raw モードもそのまま使える)。
- 資源 (742.5 Mbps): Logic 21 %、BSRAM 46/56。
- 実機 (2026-11-17): Linux 動作中に IPC 0.17 (4.7 MIPS)、復号率 100 % (TIME の命令数と一致)、
  特権別ミックス、タイマ割込 / SBI ecall / ページフォルトのトラップログ、System.map で関数名付き
  ホットスポットを確認。

## ロードマップ

- ~~Phase 1: 8b10bリンク層~~ 済 (実機確認済み)
- ~~Phase 2: キャプチャバッファ+UARTダンプ~~ 済 (実機確認済み)
- ~~Phase 3: タイムスタンプ付きレコード~~ 済 (実機確認済み)
- ~~Nano9K TX~~ 済 (実機確認済み: 999Mbpsでロック、S2イベント記録)
- ~~トレースIP化 + チャネル幅パラメータ化 + トリガ/プリトリガ~~ 済 (sim検証済み)
- UART帯域強化 → USB FSソフトデバイス (計画中)
- Phase 3: トレースフロントエンド (トリガ・圧縮、debug_probe_core資産流用)
- TX移植: GW1N (Tang Nano 9K) 済 / GW2A (Tang Primer 20K) 済 (実機確認済み 2026-11-16、高負荷は 742.5M)。
  CDRが±5000ppmを許容するため27MHz水晶の999Mbps (-1000ppm) でも
  RX側1Gbps設定のまま受信可能

## 診断と自己試験 (つながらないとき)

順番に確認する。前段が通るまで次へ進まない。

| 手順 | コマンド | 期待 | 通らないとき疑う場所 |
|---|---|---|---|
| 1. 25K 単体自己試験 | USB-C ケーブルを 25K の pmod0 ↔ pmod2 に接続し `python3 host/ctrl_test.py --selftest` | ALL OK (自前ストリーム: 16bit カウンタが 5.12µs 毎に +1) | 25K のビットストリーム、ブリッジのポート (`USB_Debugger_*-if01`)、モジュール/ケーブル |
| 2. リンク診断 | 送信側と接続して `ctrl_test.py` の先頭 (または UI の Link diag) | `[lock align desc commas]`、errors 0、records > 0 | lock 無し: 送信側の PLL/ビットストリーム、レート変種の不一致 (999M と 742.5M)、ケーブルのレーン (TX L1 → RX L0)。commas はあるが desc 無し: 送信側の極性反転 (8b10b は極性非耐性)。records 0 で desc あり: 送信側が ARMED/DONE/無効 → `X` で RESET |
| 3. 制御チャネル | `ctrl_test.py` 全項目 | ALL OK | Manchester の極性 (`CTRL_INVERT`)、レーン (25K pmod2 L1 → Nano9K pmod0 L0) |

`L` の status bit7 は受信クロック (EasyCDR の share_clk) が止まっている印で、RX PLL がロックしていない
(ケーブル以前の問題)。ctrl_test.py は `L` を最初に実行し、lock/commas が無ければそこで止まる。

## 逆方向制御チャネル (ホスト → トレース送信側)

追加ケーブル無しで、25K 側の **pmod2 モジュールの L1 レーン (pmod2 ピン 2/8 = D10/D11)** →
USB-C クロス → Nano9K の空き RX レーン (pmod0 ピン1/7 = L0 = FPGA 28/27, IOB11 真性ペア) に
2Mbps Manchester (`rtl/manchester`) を通し、トレース送信側を制御する (往路と同じケーブルを
逆向きに使う。単板ループバック時代の G7/G8 = pmod0 L1 では別モジュールに出てしまうので注意)。
**2026-09-13 実機確認済み** (`host/ctrl_test.py`: `?` デスクリプタ、IGNORE_MASK でレコード停止、
ENABLE 0/1、RESET でタイムスタンプ再始動、`Z` アボート — ALL OK)。

- Nano9K 側: `TLVDS_IBUF` (LVDS25) → `ManchesterRx` → `CtrlFrameRx` →
  `TraceCtrlRegs`。ツールが i_ctrl_p を A パッド (pin27 = L0_N) に置くため
  **CTRL_INVERT=1** で受信極性を反転している
- 制御内容: ソフトリセット / トレース有効 / 無視マスク / デスクリプタ要求 /
  **周期サンプリング (PERIOD 毎のレコード、変化検出 OFF 可) / TX 側トリガ (ARM → 条件一致まで
  抑止 → 一致サンプル + POST 個を送って停止)** (レジスタマップは `rtl/manchester/README.md`)。
  TX 状態 (armed/triggered/done/periodic) はデスクリプタ flags → ホストコマンド `F`
- TX コアは K28.4 デスクリプタ `[VER][WIDTH][TS_BITS][flags]` を約1.3ms毎に送出。
  25K のデコーダがラッチし、ホストコマンド `?` で
  `[VER][WIDTH][TS_BITS][ADDR_BITS]` を返す (ブラウザUIのパラメータ自動設定用)
- ホストコマンド追加: `?` (上記)、`X len bytes` (バイト列を逆方向チャネルへ転送)、
  `Z` (アボート: アーム解除して IDLE へ、応答 `Z`)。**アーム中 ('S'/'A' 後、'K' 前) は `X`/`?` は
  無視される** — 設定してからアームするか、`Z` (UI の Abort) で解除する
- **サンプルクロック分離** (2026-09-13): `easycdr_trace_tx` は `sclk`(監視対象のクロック)と
  `clk`(リンク 99.9MHz)を持ち、内部の非同期 FIFO とハンドシェイクで分離する。制御入力は
  `clk` 側のまま。Nano9K デモは 27MHz 水晶をサンプルクロックにしている(タイムスタンプ 37.037ns、
  UI の sample clk period と `ctrl_test.py --tick-ns` の既定値)。構造と再構成パラメータは
  `doc/tx_core_spec.md` §4 参照
- **信号マップと構成ハッシュ** (2026-09-17): `maps/*.map` に `name[:width[:radix]]` を LSB から並べて書く
  (`maps/nano9k_demo.map` = `count:8:dec, s2:1, spare:7`)。`host/tracemap.py` が幅と CRC-32 (正規形
  `name:width,...`) を出し、`project.tcl` が Nano9K ビルドに `TRACE_MAP_WIDTH` / `TRACE_MAP_HASH` を埋める
  (`make TRACE_MAP=maps/x.map`、`TRACE_WIDTH=32` は無名マップ)。送信側はデスクリプタ v2
  `[K28.4][02][WIDTH][TS_BITS][flags][HASH×4]` で配り、`?` は 8 バイト (末尾 4 バイトがハッシュ、v1 送信機は 0) を返す。
  UI の「Signal map」欄と `ctrl_test.py --map` が同じ CRC-32 を計算して照合し、不一致なら警告する
- **信号マップの自動配布** (2026-09-17、段階 3): 送信側は `host/tracemap.py --rom` が生成する ROM にマップのテキスト
  (`count:8:dec\ns2:1\nspare:7`、最大 255 バイト) を持ち、Manchester の CTRL bit4 `MAP_REQ` を受けると高速リンクに
  `[K28.6][LEN][テキスト]` を 1 回流す。25K はこれを 256 バイトのバッファに取り、ホストコマンド `N` で `[LEN][テキスト]` を
  返す。UI は '?' のハッシュが手元のマップと違えば自動で取得してマップ欄に反映する (Fetch from TX ボタンでも可)。
  `ctrl_test.py --fetch-map [--map file]` で確認。25K 自己試験 TX は 0.34 s ごとに自分のマップを再送する
- **25K レート変種 (自己ループの 8b10b 誤り率)** (2026-09-26): `make TARGET=tangprimer25k RATE=1200M|1300M|1400M|1487M5|1600M [DELAY1=<taps>]`
  で RX 4 相 PLL / 自己試験 TX PLL / IP の DELAY_1 / SDC を project.tcl のテーブルから生成する (easycdr_bert と同じ仕組み、
  Nano9K は 1G / 742M5 のみ)。`host/link_ber.py --seconds 20 --rate-gbps <r>` が `L` 診断を 0.1 s ごとに読んで 8b10b 復号誤りを
  合計する。実測 (pmod0 → USB-C 10cm → pmod2): 1G 誤り 0 (2.0e9 シンボル) / 1200M 8.3e-9 / 1400M は整列が半分以上の時間で
  外れてコンマもレコードも来ない (リンク不成立) / 1487M5 4e-3 で整列せず。PRBS の BERT と同じ傾向で、DC バランスされた
  8b10b でも 1.2 Gbps が限界。1G のアイスキャン (bert、`figure/eyescan.csv`) は開口 約 500 ps / 遷移領域 約 400 ps なので、
  UI が 714 ps (1.4G) になると開口が 300 ps 程度まで縮む計算で整合する
- **ティックレコード (トレース終端の明示)** (2026-09-17): 送信側は有効中 2^`TICK_LOG2` (既定 65536) sclk ごとに
  `[K28.7][ts]` (データ無し) を送る。UI はこれを「変化なし」の点として扱い、波形の終端 (end マーカ、VCD の最終時刻)
  を最後のティックに置くので、最後の変化以降も信号が続いていたことが分かる。MODE bit2 `TICK_DIS` で停止。
  `L` の K28.1 計数には含まれない
- **信号名での表示・トリガ** (2026-09-17、UI 段階 2): Signal map が送信側と一致 (または幅が一致) すると、波形は
  信号ごとの行になり、多ビット信号は値の箱 (16 進 / 10 進 / 2 進 / `enum(A,B,..)` の名前) で描く。レコード表は
  信号ごとの列 + 生データ。マップに `name = expr` (`&`,`|`,`^`,`~`,`!`,`==`,`!=`,`<`,`>`、括弧) を書くと派生信号
  (ハッシュには含めない)。トリガ条件は `s2 == 1 && count == 0x10` のように書くとマスク/値に変換される (等値のみ、
  ホスト側・TX 側とも)。無視マスクも信号名で指定可。CSV は信号ごとの列、VCD は `$var wire N id name [N-1:0]` のベクタ
- **受信側は幅可変** (2026-09-13): 25K のデコーダとキャプチャはレコード形式 (WIDTH / TS_BITS) を
  デスクリプタから実行時に取る (最大 64 / 32 bit)。送信側の幅を変えても 25K の再合成は不要。
  Nano9K デモの幅は `make TRACE_WIDTH=32 TARGET=tangnano9k_pmod` (出力 `build/tangnano9k_pmod_w32/`)
- **リンクレート変種 742.5 Mbps** (2026-09-13、実機 OK): `make RATE=742M5 TARGET=...` で両ボードとも
  `build/<target>_742m5/`。720p DVI の 371.25 MHz / 74.25 MHz を送信側で流用する構成向け。
  Nano9K は rPLL 27×55/4 = 371.25 MHz、25K は PLLA 50×(22+2/8)/3 = 370.83 MHz (−1120 ppm、PLLA の
  制約 PFD 19〜87.5 MHz / VCO 700〜1400 MHz 内で分数 MDIV を使用) と EasyCDR IP の DELAY_1 を 21→28 に
  スケール (`easycdr_1912_742m5/`)。TRACE_WIDTH / CTRL_PULSE と併用可 (サフィックスが連結される)
- リセット専用変種: `make CTRL_PULSE=1 TARGET=tangnano9k_pmod` (出力 `build/tangnano9k_pmod_pulse/`)
  は Nano9K の受信側を `PulseResetRx` だけにする (レジスタ無し、トレースは常時有効・変化検出のみ)。
  25K は常に `PulseResetTx` を持ち、ホストコマンド `P` (返信 `P`) で 4×20µs のバーストを Manchester
  線に割り込ませる。UI の「Pulse reset (P)」ボタン、`host/ctrl_test.py --pulse` で確認
- 全体構成図: `doc/system_overview.drawio` (draw.io)
- EasyCDR の原理と実機で確かめたこと: `doc/easycdr_principles.md` (方式、OSIDES32、IODELAY の制約、8b10b、PRBS、アイスキャン)
- 検証: `test/e2e_ctrl_tb.sv` (Verilator, `make -C test test`) がホストコマンド →
  Manchester → 制御レジスタ → トレースTX → 8b10bデコード → キャプチャ → ダンプの
  全周回を検証 (12チェック)。デバイスプリミティブ(PLL/OSER10/IBUF)以外は実RTL
- ビルド前に `rtl/manchester` で `veryl build` を実行しておくこと (生成 .sv を参照)

## ブラウザ版ホストツール

波形ビューと信号マップ・条件式は `host/web/wave.js` (SLogic16U3 ロジアナ UI `/la` と共通、
index.html と同じディレクトリに置く)。
`host/web/index.html` を Chrome/Edge で開くと Web Serial (UART) / WebUSB (ベンダクラス USB) 経由で
キャプチャ・波形表示・CSV/VCD 出力ができる (Python/pyserial 不要)。設計は `doc/web_host_design.md`。
