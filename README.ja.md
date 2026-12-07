# UGREEN DXP480T Plus と RTX 5090 Laptop eGPU のトラブルシューティング

[English](README.md) · [中文说明](README.zh-CN.md) · [導入・復旧手順（英語）](docs/DEPLOYMENT.md) · [検証環境（英語）](docs/TESTED.md)

UGREEN DXP480T Plus に、Thunderbolt 4 で FEVM FNGT5 PRO を接続した事例です。FNGT5 PRO は外付け GPU ユニットの製品名で、検証機には NVIDIA GeForce RTX 5090 Laptop GPU（VRAM 24 GB）が搭載されています。Linux 6.18.15 と NVIDIA オープンカーネルモジュール 595.91.07 で、2 種類の障害を確認しました。[FEVM 製品情報](https://www.fevm.store/products/fngt5-pro/) · [検証環境の詳細](docs/TESTED.md)

| 症状 | 対処 |
| --- | --- |
| アイドル時は `nvidia-smi` で認識されるが、CUDA の処理開始後に GPU が応答しなくなる。ログに `Xid 175` や `Xid 154` が出ることがある。 | GPU と、そのすぐ上流にある PCIe ブリッジポートで、ハードウェアによる自律的なリンク速度変更を無効にする。 |
| eGPU ユニットの下流 Thunderbolt ポートに別の PC を接続した構成で、NAS が繰り返し再起動する。障害ログに `switch_find_xdomain` が残る。 | もう 1 台の PC につながる Thunderbolt ケーブルを外し、NAS と eGPU ユニットの 1 対 1 の接続で使用する。 |

## CUDA を開始すると GPU が応答しなくなる

ホスト側の CUDA テストでは、GPU と eGPU ユニット内のブリッジの間で PCIe の再送エラーとリンクの再トレーニングが起き、GPU 内部の管理プロセッサー（GSP）との通信が途絶えました。ドライバーは `Xid 175`（GSP の応答タイムアウト）と `Xid 154`（GPU のリセットが必要）を記録しました。リンク速度が Gen1 x4 のままでも発生し、GPU メモリーのクロックを上げるだけでも同じ障害を確認しました。信号品質、電源、ドライバーの影響の切り分けは残っています。[調査記録（英語）](docs/INVESTIGATION.md)

検証機で有効だった設定は次のとおりです。

1. GPU と、そのすぐ上流のブリッジポートの PCIe `Link Control 2` に、マスク `0x002f` で値 `0x0021` を書き込みます。これにより自律的な速度変更が無効になり、目標速度が 2.5 GT/s に設定されます。マスク外のビットは保持されます。
2. PCIe 経路の `power/control` を `on` にしてランタイムサスペンドを抑え、NVIDIA の永続化モードを有効にします。GPU のクロックと電力上限は既定値のままです。
3. 起動時は systemd サービスで適用し、NVIDIA ドライバーが GPU に再バインドされたときは udev ルールで再適用します。

`Link Control 2` の目標速度と、`LnkSta` が示す実際のリンク速度は別の値です。検証機は通常起動で確立した **Gen4 x4（16 GT/s）** を維持し、実測転送速度は約 **3.16 GB/s** でした。eGPU ユニットが再認識された際に Gen1 x4 にとどまった例では、ユニットを接続したまま計画再起動すると Gen4 x4 に戻りました。稼働中に強制的に再トレーニングする方法は未検証です。

## 2 台目の PC を接続した構成で NAS が再起動する

NAS はもう 1 台の PC を Thunderbolt の対向ホスト（XDomain）として認識しました。再起動後も残る `pstore` のログに、Thunderbolt ドライバーの `switch_find_xdomain` でカーネルパニックが発生した記録がありました。2 台目の PC へのケーブルを外した後も、NAS と GPU は稼働を継続しました。この障害への対処は、**NAS → Thunderbolt ケーブル → eGPU ユニット**の接続にすることです。

## 診断・導入・確認

対象の NAS で、リポジトリのディレクトリから読み取り専用の診断とドライランを実行します。`pciutils` と、読み込まれた NVIDIA ドライバーが必要です。

```sh
sudo sh ./egpu-diagnose.sh
sudo sh ./egpu-link-lock.sh --wait 5 --dry-run
```

1. 対象の eGPU と、そのすぐ上流にあるブリッジポートだけが選択されることを確認します。XDomain の警告や想定外の GPU が出た場合は、設定を適用する前に接続とデバイスを確認してください。
2. [導入手順](docs/DEPLOYMENT.md)に従い、既存ファイルを確認してからメンテナンス時間帯に導入します。eGPU ユニットを接続したまま再起動し、サービスの状態と両端の `LnkCtl2` の読み戻しを確認します。
3. ホストと、使用する場合は Docker コンテナ内で、小さな CUDA 計算の結果を確認します。想定する負荷をかけた後、PCIe エラーと新しい Xid の有無を負荷前の記録と比較します。異常が出た場合は[復旧手順](docs/DEPLOYMENT.md)を参照してください。

検証機専用に導入した構成では、再起動後にホストと Docker の CUDA 計算に成功し、120 秒の負荷試験で PCIe エラーと Xid は記録されませんでした。このリポジトリの汎用スクリプトで実機確認した範囲は、読み取り専用の診断とドライランです。汎用インストーラーの実機導入と、UGOS Pro 1.22.1.0022 での動作は未検証です。[実機検証の結果（英語）](docs/TESTED.md)

[MIT ライセンス](LICENSE)
