# 01. ベースライン（cds-data プラグイン導入前）

provider と consumer を作り、consumer が **モックの provider** で動くところまでの手順。
次のステップで cds-data プラグインを入れる前の、比較の基準になる。

## 前提

作業時に使ったバージョン。

| 対象 | バージョン |
|---|---|
| Node.js | 25.2.1 |
| npm | 11.18.0 |
| @sap/cds-dk（グローバル） | 10.0.3 |
| @sap/cds | 10.2.2 |
| @cap-js/sqlite | 3.1.3 |

## 構成

```
cds-data-sample/
├─ package.json                 … npm workspaces のルート
├─ provider/                    … 商品マスタサービス
│  ├─ db/                       … モデルと初期データ
│  ├─ srv/catalog-service.cds
│  └─ apis/catalog-service/     … cds export の出力（モックデータ込み）
└─ consumer/                    … 受注アプリ
   ├─ apis/provider.cds         … Consumption View
   ├─ db/                       … ローカルモデルとテストデータ
   └─ srv/order-service.cds
```

## 手順

### 1. リポジトリと workspaces

```bash
git init
```

ルートの [.gitignore](../.gitignore) では、`node_modules/` と `.claude/` を除外する。
workspaces では依存がルートの `node_modules/` に入るので、
サブプロジェクトの `.gitignore` だけでは除外できない。

ルートの [package.json](../package.json):

```json
{
    "workspaces": ["*", "*/apis/*"],
    "private": true
}
```

### 2. provider

```bash
cds init provider --nodejs
npm install
```

- モデル: [provider/db/schema.cds](../provider/db/schema.cds)
  - `Products` / `Categories` / `Suppliers`。いずれも `managed`、キーは `Integer`
  - 関連は `Products` → `category` / `supplier` だけ
- 初期データ: [provider/db/data/](../provider/db/data/)
  - 海外の読者を想定して英語、通貨は `USD`
  - `createdAt` / `modifiedAt` にも値を入れる（delta 同期の検証用）
- サービス: [provider/srv/catalog-service.cds](../provider/srv/catalog-service.cds)
  - `@odata @hcql` の両方を付ける。`@hcql` だけだと OData が公開されない
  - エンドポイントは `/odata/v4/catalog` と `/hcql/catalog`

### 3. API パッケージの出力

```bash
cd provider
cds export srv/catalog-service.cds --to apis/catalog-service --data
cd ..
npm install
```

- パッケージ名は `provider-catalog-service`
- `--data` を付けると `apis/catalog-service/data/` にモック用の CSV が出る

#### モックデータの目印

モックと実データを区別できるように、
[出力された CSV](../provider/apis/catalog-service/data/) の `name` 列に
`(test) ` を付けている。

> **注意:** 再エクスポートすると CSV が上書きされ、目印が消える可能性がある。
> その場合は付け直す。

### 4. consumer

```bash
cds init consumer --nodejs
npm add provider-catalog-service -w consumer
```

`-w`（`--workspace`）は、依存を追加する workspace の指定。

- Consumption View: [consumer/apis/provider.cds](../consumer/apis/provider.cds)
  - namespace は `consumer.catalog`
  - 使う項目だけを列挙し、関連は `redirected to` で View 同士に向ける
- ローカルモデル: [consumer/db/schema.cds](../consumer/db/schema.cds)
  - `Orders` → `items`（Composition）→ `OrderItems` → `product`（Consumption View への Association）
- サービス: [consumer/srv/order-service.cds](../consumer/srv/order-service.cds)
  - リモート由来の 3 エンティティは `@readonly`
  - 関連先も公開しないと `$expand` できない
- テストデータ: [consumer/db/data/](../consumer/db/data/)
  - 注文 5 件、明細 10 件

## 動作確認

clone した直後は、次の手順で動く。

```bash
npm install
cd consumer
cds watch
```

provider は**起動しないでおく**。ログに次のように出れば、プロセス内のモックで動いている。

```
[cds] - mocking CatalogService {
  at: [ '/odata/v4/catalog', '/hcql/catalog' ],
  ...
```

consumer の `cds.requires` に `CatalogService` を定義した後（[02](02-delegate.md)）は、
`connect to CatalogService` と出る場合、起動中のサービスを参照している。
定義する前のベースラインでは、provider が起動していてもモックになる。

リクエスト:

```bash
curl -g 'http://localhost:4004/odata/v4/order/Orders?$top=1&$expand=items($expand=product($expand=category))'
```

期待する結果: 注文 → 明細 → 商品 → カテゴリまで展開され、商品名とカテゴリ名に `(test)` が付く。

## ベースラインの状態

`consumer/` で `npx cds compile db --to sql` を実行すると、次の定義が生成される。

| 定義 | 生成されるもの |
|---|---|
| `consumer.Orders` / `consumer.OrderItems` | テーブル（`OrderItems` に `product_ID`） |
| `CatalogService.*`（取り込んだ定義） | テーブル `CatalogService_*` |
| `consumer.catalog.*`（Consumption View） | その上のビュー `consumer_catalog_*` |

モックはローカルの DB と同じ場所にあるので、ローカルとリモートをまたぐ `$expand` もできる。

関連: [capire/xtravels#72](https://github.com/capire/xtravels/issues/72)
（本番ビルドでも、取り込んだ定義のテーブルが生成される件）。
このリポジトリでは、本番ビルドは未確認。

## 次に比べること

- `@federation.*` を付けた後、テーブルとビューがどう変わるか
- 実際の provider につないだとき、同じ `$expand` ができるか（F2）
- `cds build --production` で何が生成されるか
