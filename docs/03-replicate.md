# 03. `@federation.replicate`（Categories）の検証

[02-delegate](02-delegate.md) の続き。`Categories` を annotation だけで複製し、R1〜R3 を試した記録。
あわせて、delegate の制限が複製で解消するかを確かめた。
X1 と pipeline（P1〜P3）は未実施。

## 結果の確認方法の区分

| 区分 | 意味 |
|---|---|
| 実接続 | 起動した provider に consumer をつないで確認 |
| 隔離 | リポジトリのコピーを別ポートで起動して確認 |
| コード | `node_modules` のコードを読んだだけ |

## 前提

| 対象 | バージョン |
|---|---|
| Node.js | 25.2.1 |
| @sap/cds / @sap/cds-dk | 10.2.2 / 10.0.3 |
| cds-data-federation / cds-data-pipeline | 0.4.0 / 0.4.0 |

起動順と、ログの見方は [02-delegate](02-delegate.md#起動順) と同じ。
接続は `CatalogService` を `hcql` にしている。

## 導入

[consumer/apis/provider.cds](../consumer/apis/provider.cds) の `Categories` に annotation を付ける。

```cds
@federation.replicate: { preload: true, schedule: 30000, mode: 'delta', delta: { field: 'modifiedAt' } }
entity Categories as projection on CatalogService.Categories { ID, name, description, modifiedAt }
```

- 複製の実体は **cds-data-pipeline**。federation は annotation を `addPipeline` に変換して渡すだけ
  （コード、`cds-data-federation/srv/pipeline-binding.js`）
- ログも `[cds-data-pipeline]` から出る

起動ログ（実接続、`preload` のみの最初の設定）:

```
[cds-data-pipeline] - Initialized pipeline: Categories
[cds-data-pipeline] - registered 'Categories' — entity-shape from CatalogService.Categories → db.consumer.catalog.Categories, mode=full, adapter=RemoteCqnAdapter
[cds-data-pipeline] - Pipeline 'Categories' preload enabled (mode=full, wait=false); running initial load at startup.
[cds-data-federation] - Bound 1 @federation.replicate config(s) to cds-data-pipeline
[cds-data-federation] - Registered 1 @federation.replicate bindings
[cds-data-pipeline] - Pipeline 'Categories' processed 5 created, 0 updated, 0 deleted (batch totals)
```

| ログ | 読み取れること |
|---|---|
| `mode=full` | `mode` を指定しないと全件取得 |
| `wait=false` | 初回ロードを待たずに起動する。完了前は空の可能性がある |
| `RemoteCqnAdapter` | HCQL の接続なので、CQN で取得する |
| `→ db.consumer.catalog.Categories` | ローカル DB のテーブルに複製する |

## R1: `preload` と `schedule`

### 結果

| 確認内容 | 結果 | 区分 |
|---|---|---|
| `preload: true` | 起動時に 5 件を複製（`5 created`） | 実接続 |
| `GET .../order/Categories` | ローカルから返る。provider のログにクエリが届かない | 実接続 |
| `schedule: 30000` | 30 秒ごとに実行。ログに `has an internal schedule (engine=spawn)` | 実接続 |
| `PipelineRuns` の `trigger` | 1 回目が `preload`、以降が `scheduled` | 実接続 |
| 1 回の所要時間（5 件） | 約 13〜45 ms | 実接続 |

- `schedule` を付けると、プロセス内で定期実行される（`engine=spawn`）。外部のスケジューラから
  `POST /pipeline/execute` を呼ぶ方式も、ログで案内される（P2 で確認）
- `mode=full` のままだと、**変更がなくても毎回 5 件を書き込む**（4 回とも `5 created`）

### 生成されるテーブル

`consumer` で次のコマンドで確認できる（実接続ではなく、モデルから生成）。

```bash
cds compile '*' --to sql | grep -A8 'TABLE consumer_catalog_Categories'
cds deploy --dry
```

```sql
CREATE TABLE consumer_catalog_Categories (
  ID INTEGER NOT NULL,
  name NVARCHAR(50),
  description NVARCHAR(200),
  modifiedAt TIMESTAMP_TEXT,
  PRIMARY KEY(ID)
);
```

- 複製用の追加列はなく、Consumption View の列と同じ
- 同じ出力に `plugin_data_pipeline_Pipelines` など、pipeline の管理テーブルも出る
  （`management.reuse.api: true` の効果）

### 管理 API

`GET http://localhost:4005/pipeline/` で公開されているエンティティ（実接続）:
`PipelineRunModes`、`PipelineRunTriggers`、`Pipelines`、`PipelineRuns`。

`Pipelines`（`Categories`）で見えた設定: `batchSize 1000`、`maxRetries 3`、`retryDelay 1000`、
`schedule: every 30000 ms (spawn)`、`viewMapping.projectedColumns`（`ID`、`name`、`description`、`modifiedAt`）。
累計の統計（`statistics_created` など）も持つ。

## R2: `delta`（`modifiedAt`）

### 手順と結果

1. `mode: 'delta'` と `delta: { field: 'modifiedAt' }` を指定して再起動
2. provider で `Categories` を 1 件 PATCH（`modifiedAt` は managed で自動更新）

| 状態 | 結果（`created / updated / deleted`） | 区分 |
|---|---|---|
| delta の 1 回目 | 全件（5 件）が書き込まれる | 実接続 |
| 変更なし | `0 / 0 / 0` | 実接続 |
| provider で 1 件更新 | `1 / 0 / 0`（更新分も `created`） | 実接続 |

provider に届く取得クエリ（実接続、`DEBUG=hcql`）:

```
SELECT ID, name, description, modifiedAt FROM CatalogService.Categories
WHERE modifiedAt > '<前回の実行時刻>' LIMIT 1000 OFFSET 0
```

- 条件は `>`。値は `Pipelines.lastSync` と末尾のミリ秒まで一致するので、
  **取り込んだ行の最大 `modifiedAt` ではなく、前回の実行時刻**を使っているように見える（取得側のコードは未確認）
- `lastKey` は `null`（timestamp 方式では使わない）

### `created` の意味

`created` は新規の件数ではなく、**書き込んだ件数**。ローカル DB への書き込みは
`UPSERT.into(entity).entries(records)` で、統計は `created: records.length, updated: 0` と固定
（コード、`cds-data-pipeline/srv/adapters/targets/DbTargetAdapter.js`）。

- ローカル DB への複製では、`updated` は常に 0
- 新規と更新を区別したいときは、フック（`PIPELINE.MAP` など）での自前の記録が要る（P1 で確認する）

### つまずいた点

| 設定 | 症状 | 原因 | 区分 |
|---|---|---|---|
| `delta: { field: 'modifiedAt' }` だけ（`mode` なし） | `mode` が `full` のまま。0 / 0 / 0 にならず、毎回 `5 created`。ログに `delta config ignored — delta requires mode: 'delta'` の**警告** | federation は `mode` と `delta` を別々に渡す。`mode` がないと delta は無視される（コード、`pipeline-binding.js` と `DataPipelineService.js`） | 実接続 / コード |
| `mode: delta`（引用符なし） | 起動時に `TypeError: Provided value cannot be bound to SQLite parameter 5` | CDS が式として解釈し、`@federation.replicate.mode` が `{ "=": "delta" }` になる。pipeline の定義の書き込みで失敗。ログに `Failed to bind @federation.replicate configs` も出る | 隔離で再現 / `cds compile --to csn` |

- annotation の値が文字列なら、**引用符が必要**。誤ると、プラグインの側で原因の分かりにくいエラーになる
- 警告は出ているので、起動ログを見れば気づける

### 注意点（未検証）

- 基準が consumer の実行時刻なら、provider と consumer の時計がずれると取りこぼしが起きうる
- 条件が `>` なので、基準時刻と同時刻の更新は境界で落ちる可能性がある
- delta は、provider の `modifiedAt` が更新されることが前提。`managed` でない項目や、DB を直接書き換える運用では使えない

## R3: provider での削除

provider で 1 件削除し、30 秒以上待って、consumer の複製と `PipelineRuns` を確認する。

```
DELETE http://localhost:4004/odata/v4/catalog/Categories(5)
GET    http://localhost:4005/odata/v4/order/Categories
GET    http://localhost:4005/pipeline/PipelineRuns?$orderby=startTime desc&$top=3
```

| `mode` | 削除した行 | `created / updated / deleted` | 区分 |
|---|---|---|---|
| `delta` | **残り続ける** | `deleted` は 0 | 実接続 |
| `full` | 消える | `4 / 0 / 0` | 実接続 |

- delta の取得条件は `modifiedAt > <前回の実行時刻>` なので、削除された行は結果に現れない
- `full` で消えるのは、**同期の前にローカルのテーブルを空にする**から
  （コード、`cds-data-pipeline/srv/lib/Pipeline.js` の `_fullSync`）
  1. ローカルのテーブルを全削除（`DELETE.from(entity)`）
  2. `lastSync` と `lastKey` を消す
  3. provider から取得して `UPSERT`
- 事前の全削除は件数に数えられない。**`deleted` は 0 のままで、実行履歴から削除は追えない**

### delta と full の組み合わせ

普段は `delta` で同期し、削除を反映したいときだけ、`full` を 1 回実行する。

```
POST http://localhost:4005/pipeline/execute
Content-Type: application/json

{"name": "Categories", "mode": "full"}
```

| 順 | 実行 | `trigger` / `mode` | 書き込み | 複製の状態 | 区分 |
|---|---|---|---|---|---|
| 1 | `execute`（`mode` 省略） | `manual` / `delta` | 0 | 削除した行は残る | 実接続 |
| 2 | `execute`（`mode: "full"`） | `manual` / `full` | 4 | 削除した行が消える | 実接続 |
| 3 | 直後の定期実行 | `scheduled` / `delta` | 0 | そのまま | 実接続 |

- `mode` を省略すると、パイプラインに設定した `mode` で実行される。delta の設定では、差分の取得を
  手動で走らせるだけになる
- `full` を挟んでも、定期実行は `delta` のまま続く。直後の delta は全件を取り直さない
- `trigger` は省略すると `manual`。指定できるのは `manual` / `scheduled` / `external` / `event` で、
  それ以外はエラーにならず `manual` になる（コード、`srv/DataPipelineManagementService.js`）

### 未検証

- `full` はテーブルを空にしてから取得する。取得に失敗したとき（provider の停止など）に、
  全削除が巻き戻るか。X1 で確かめる
- annotation の指定だけで、定期的な `full` を delta と併用できるか。できない場合は、
  外部のスケジューラから `execute` を呼ぶ形になる

## delegate の制限は解消するか

[02-delegate](02-delegate.md) で delegate ではできなかったことを、複製で試した。
`OrderItems` から辿れる関連先は `Products` なので、**`Products` を一時的に複製**にした。確認後は元に戻した。

```cds
@federation.replicate: { preload: true }   // 一時的に delegate から置き換え
```

```cds
entity OrderItems as projection on consumer.OrderItems {
    *,
    product.price as productPrice
};
```

```
GET http://localhost:4005/odata/v4/order/Orders?$expand=items($expand=product)
GET http://localhost:4005/odata/v4/order/OrderItems?$orderby=product/price&$expand=product
GET http://localhost:4005/odata/v4/order/OrderItems?$orderby=productPrice&$filter=productPrice gt 10
```

| 確認内容 | delegate | replicate | 区分 |
|---|---|---|---|
| 入れ子の `$expand` | `product` がない（エラーなし） | 明細 10 件すべてに `product` がある | 実接続 |
| `$orderby=product/price` | 黙って無視される | `asc` / `desc` とも価格順。`$top=3` は安い順の 3 件 | 実接続 |
| `product.price as productPrice` の起動 | `@cds.persistence.skip` のエラー | 起動できる | 実接続 |
| `productPrice` での絞り込み・並べ替え | 試せない | 4 件が `12.00`、`13.50`、`15.80`、`32.00` の順 | 実接続 |

- 解消する理由: ローカルにテーブルができ、**ローカル DB で JOIN できる**
- トレードオフ: データは同期した時点のもの。`Products` の価格や在庫のように変わりやすい項目では注意する
- これらのリクエストで provider にクエリが届かないことは、ログでは未確認（確認したのは応答の内容）
- `product.price as productPrice` は射影（`as projection on`）の書き方で、エンティティ定義では構文エラーになる。
  db 層で定義する場合は calculated element になるが、複製した関連先で動くかは未検証

## 未実施・次にやること

| 項目 | 内容 |
|---|---|
| X1 | provider 停止時、複製済みデータで動き続けるか。`full` が失敗したときに複製が残るか |

## シナリオの状況

| シナリオ | 状況 |
|---|---|
| R1 `preload` / `schedule` | 確認済み |
| R2 `delta` | 確認済み（`created` は書き込み件数、基準は前回の実行時刻） |
| R3 削除 | 確認済み（`delta` では残る。`full` の実行で消えるが、`deleted` には数えられない） |
| delegate の制限（入れ子の `$expand`、並べ替え、フラット化） | 確認済み（複製では解消する） |
| P1〜P3 / X1 | 未実施 |
