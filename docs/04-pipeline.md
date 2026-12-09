# 04. `cds-data-pipeline`（Suppliers）の検証

[03-replicate](03-replicate.md) の続き。`Suppliers` を annotation ではなくコード（`addPipeline`）で複製する。
P1〜P3 と X1 を実施した記録。

## 結果の確認方法の区分

| 区分 | 意味 |
|---|---|
| 実接続 | 起動した provider に consumer をつないで確認 |
| 隔離 | リポジトリのコピーを別ポートで起動して確認 |
| コード | `node_modules` のコードを読んだだけ |

前提のバージョンは [03-replicate](03-replicate.md#前提) と同じ。接続は `hcql`。

## P1: `addPipeline` と `PIPELINE.MAP`

### 手順

1. 取り込み先をテーブルにする（[consumer/apis/provider.cds](../consumer/apis/provider.cds)）

   ```cds
   @cds.persistence.table
   entity Suppliers as projection on CatalogService.Suppliers { ID, name, country, city, email, modifiedAt }
   ```

2. パイプラインを登録する（[consumer/srv/server.js](../consumer/srv/server.js)）

   ```js
   import cds from '@sap/cds'

   cds.on('served', async () => {
       const pipelines = await cds.connect.to('data-pipeline')

       // フックは addPipeline より前に登録する
       pipelines.before('PIPELINE.MAP', 'Suppliers', async (req) => {
           req.data.sourceRecords.forEach(record => {
               if (!record.email) return
               record.email = record.email.replace(/^(.*?)(@.*)$/, '***$2')
           })
       })

       await pipelines.addPipeline({
           name: 'Suppliers',
           source: { service: 'CatalogService', entity: 'Suppliers' },
           target: { entity: 'consumer.catalog.Suppliers' },
           preload: true
       })
   })
   ```

- `@federation.replicate` ではプラグインがテーブル化する。`addPipeline` では、モデルに自分で指定する
- `srv/server.js` は CAP が読み込む（起動ログに `bootstrapping from { file: 'srv/server.js' }`）

起動ログ（隔離）:

```
[cds-data-pipeline] - Initialized pipeline: Suppliers
[cds-data-pipeline] - registered 'Suppliers' — entity-shape from CatalogService.Suppliers → db.consumer.catalog.Suppliers, mode=full, adapter=RemoteCqnAdapter
[cds-data-pipeline] - Pipeline 'Suppliers' preload enabled (mode=full, wait=false); running initial load at startup.
[cds-data-pipeline] - Pipeline 'Suppliers' processed 5 created, 0 updated, 0 deleted (batch totals)
```

### 結果

| 確認内容 | 結果 | 区分 |
|---|---|---|
| テーブル化だけ（pipeline 登録前） | `GET .../order/Suppliers` は 0 件 | 実接続 |
| `preload: true` | 5 件を複製。`PipelineRuns` は `trigger: preload`、`mode: full` | 実接続 |
| `PIPELINE.MAP` の変換 | `sales@yamakawa.example.com` → `***@yamakawa.example.com` | 実接続 |

### `source.entity` の名前

`'Suppliers'` だけで `CatalogService.Suppliers` に解決される
（コード、`cds-data-pipeline/srv/adapters/lib/entityShapeReadStream.js` の `resolveSourceEntityRef`）。

| `source.entity` | 接続の `kind` | 使われる名前 |
|---|---|---|
| `.` を含む | どれでも | そのまま |
| `.` を含まない | `hcql` | `<接続名>.<entity>` |
| `.` を含まない | それ以外 | そのまま |

- 接続名は `cds.requires` のキー。provider のサービスに namespace がないので、正式名と一致する
- namespace がある場合は一致しないはずなので、正式名を書く（未検証）

## `$expand` は複製を使わない

`Suppliers` を複製しても、delegate の `Products` からの `$expand=supplier` は provider から取得する。

provider で `Suppliers(1)` の `name` を更新して比べた（pipeline に `schedule` はないので、複製は古いまま）。

```
GET http://localhost:4005/odata/v4/order/Suppliers(1)
GET http://localhost:4005/odata/v4/order/Products(1)?$expand=supplier
```

| 取得の仕方 | `name` | `email` | 区分 |
|---|---|---|---|
| `Suppliers(1)`（複製） | 古いまま | マスクされる（再起動後の確認） | 実接続 |
| `Products(1)?$expand=supplier` | 更新後 | **マスクされない** | 実接続 |

- provider には `supplier` の `expand` を含むクエリが届く（隔離）
- **同じ consumer の API なのに、辿り方で値が違う。** エラーも警告も出ない
- `PIPELINE.MAP` の変換は複製にしか効かない。マスクが目的でも、`$expand` からは元の値が見える

### 原因

プラグインには、delegate のエンティティからローカルの関連先への `$expand` を、ローカル DB から取って結合する
機能がある。ただし、外部キーを**逆向きの関連か `on` 条件からしか特定しない**
（コード、`cds-data-federation/srv/delegation/expand-remote-to-local.js` の `extractForeignKeyInfo`）。

`supplier` は managed association（`on` がなく、`supplier_ID` を持つ）なので対象外になり、`$expand` は
そのまま provider に転送される。このモデルで判定の関数だけを実行すると、`OrderService.Products` の
ローカルの関連は 0 件（隔離）。

### `on` 条件の関連で回避できるか

**ローカルから取るようになるが、別のサプライヤが結合されるので使えない。**

`Products` を `mixin` にして、`on` 条件を書いた `localSupplier` を足した。

```cds
entity Products as select from CatalogService.Products mixin {
    localSupplier : Association to Suppliers on localSupplier.ID = $projection.supplierKey;
} into {
    ID, name, price, currency, stock, modifiedAt,
    category : redirected to Categories,
    supplier : redirected to Suppliers,
    supplier.ID as supplierKey,      // on 条件で参照するための別名
    localSupplier
}
```

| 確認内容 | 結果 | 区分 |
|---|---|---|
| 起動ログ | `cross-service expand: remote → local via localSupplier` | 隔離 |
| `$expand=localSupplier` | ローカルから取る（`email` はマスク済み、provider に `expand` が届かない） | 隔離 |
| `supplierKey` の値 | **商品の `ID` になる。** 商品 2（`supplier_ID: 1`）に `ID: 2` のサプライヤが結合される。エラーなし | 隔離 |
| provider に直接、同じ列を問い合わせる | 正しい（`supplierKey: 1`） | 隔離 |
| プラグインなしの `remote.run` | 再現する（`supplierKey: 2`） | 隔離 |

原因は、delegate のフラット化で起きる列の取り違え（CAP 側の挙動）。起きる条件は
[02-delegate のフラット化](02-delegate.md#a-consumption-view-のフラット化) を参照。

前回と同じく、`supplier.ID as supplierKey` を `ID` より上に定義した場合:

| リクエスト | 商品 2 のサプライヤ | 区分 |
|---|---|---|
| `Products?$expand=localSupplier` | 正しい | 隔離 |
| `Products(2)?$expand=localSupplier` | 正しい | 隔離 |
| `Products?$select=name&$expand=localSupplier` | **誤り** | 隔離 |
| `Products?$select=ID,name,supplierKey` | **誤り**（`supplierKey: 2`） | 隔離 |

`$select` があると列の順番がリクエスト側で決まるので、モデルの順番では防げない。この回避は採用しない。

ほかに試して使えなかった書き方（隔離）:

| 書き方 | 結果 |
|---|---|
| `extend OrderService.Products with { ... }` | コンパイルエラー（射影に要素を追加できない） |
| `on ... = $projection.supplier_ID` | コンパイルエラー（`supplier_ID` という要素がない）。そのため別名が必要 |
| サービス層（`order-service.cds`）で `mixin` | delegate のハンドラが登録されず、`Products` が 501 |

## フックの登録順

最初は `pipelines.before(...)` を `addPipeline` の**後**に書いた。

| `preload` | フックの位置 | 起動直後の `email` | 区分 |
|---|---|---|---|
| `true` | 後 | マスクされる | 実接続 / 隔離 |
| `{ wait: true }` | 後 | **マスクされない**（エラーなし） | 隔離 |
| `true` | 前（今のコード） | マスクされる | 実接続 |

- `preload: true` は初回ロードがバックグラウンドで走るので、後から登録しても間に合っていた（タイミング次第）
- `wait: true` は、初回ロードが終わるまで `addPipeline` が戻らない
- フックは `addPipeline` より前に登録する

## Pipeline Console（P2 の前に分かったこと）

- `management.reuse.console: true` だけで使える。追加のインストールは不要。UI5 は `ui5.sap.com` の CDN から読む
- URL は `http://localhost:4005/pipeline-console/` で、**末尾の `/` が必要**。`/` なしでも HTML は返るが、
  相対パス（`./`）が `/` に解決されて、`/manifest.json` などが 404 になる
- Run mode の上書きに Partial refresh が出るが、`source.query` の pipeline 用で、
  `refresh: { mode: 'partial', slice }` が要る。`source.entity` の pipeline には使えない。
  選んで保存したときの挙動は未検証
- 上書きは、定期実行と手動実行の既定の `mode` を変える

## P2: 外部起動と実行履歴

provider の `Suppliers` を更新してから、`execute` で同期する
（[consumer/test/http/pipeline.http](../consumer/test/http/pipeline.http)）。

```
POST http://localhost:4005/pipeline/execute
Content-Type: application/json

{"name": "Suppliers", "mode": "full", "async": false, "trigger": "external"}
```

| 確認内容 | 結果 | 区分 |
|---|---|---|
| Pipeline Console | 実行が `external` と表示される | 実接続 |
| 複製の内容 | 更新後の `name` が反映され、`email` はマスクされる | 実接続 |
| `PipelineRuns` | `preload` / `manual` / `external` のどれも 5 件を書き込み。約 7〜25 ms | 実接続 |

- `PIPELINE.MAP` のフックは、手動や外部の起動でも効く
- 取得する列は、取り込み先の定義から推定される（`Pipelines` の `viewMapping.projectedColumns`）

## P3: provider 停止時のリトライとエラー記録

provider を停止して、`Suppliers`（`mode: full`）を同期する。consumer は再起動しない。

### 実行の仕方で結果が変わる

| 実行の仕方 | 複製 | 失敗の記録 | consumer | 区分 |
|---|---|---|---|---|
| `execute`（`async: false`） | 残る | **残らない** | 動き続ける。HTTP 500 | 実接続 / 隔離 |
| `execute`（`async` 省略） | 残る | **残らない** | 動き続ける。HTTP 500 | 隔離 |
| `execute`（`async: true`） | 確認不可 | 確認不可 | **サーバーが停止する**。応答は HTTP 200（accepted） | 隔離 |
| 定期実行（`schedule`） | **空になる**（5 件 → 0 件） | `failed` が残る | 動き続ける | 隔離 |
| 起動時の `preload` | 空のまま（起動直後なので元から空） | `failed` が残る | 起動して動き続ける | 隔離 |

定期実行は、コピーの `addPipeline` に `schedule: 20000` を足して確かめた。

- 残らない失敗: `PipelineRuns` に実行が増えず、`Pipelines` の `errorCount` は 0、`lastError` は `null` のまま。
  呼び出し元が 500 を受け取る以外に、管理 API からは失敗が分からない
- 同期の `execute` で複製が残るのは、HTTP リクエストのトランザクションで、全削除も実行履歴も
  まとめて巻き戻るためと考えられる（推定）
- 定期実行では、全削除が確定したあとで取得に失敗する

`async: true` のログ（抜粋）:

```
[cds-data-pipeline] - Async pipeline 'Suppliers' failed: Error: Error during request to remote service: fetch failed
[cds] - ❗️Uncaught Error: Error during request to remote service: fetch failed
[cds] - ❗️server shutdown ...❗️
```

### リトライ

```
[cds-data-pipeline] - Retry 1/3: Error during request to remote service: fetch failed
[cds-data-pipeline] - Retry 2/3: ...
[cds-data-pipeline] - Retry 3/3: ...
```

- 3 回（`maxRetries: 3`、`retryDelay: 1000`）
- 間隔は約 1 秒、2 秒、4 秒と倍になり、0.5〜1.5 倍のばらつきが付く（コード、`cds-data-pipeline/srv/lib/retry.js`）
- 同期の `execute` は、リトライが終わるまで応答しない（約 5〜9 秒、隔離）

## X1: provider 停止中の consumer

| リクエスト | 結果 | 区分 |
|---|---|---|
| `Suppliers`（pipeline） | 200、5 件（同期の `execute` が失敗した後） | 実接続 |
| `Categories`（replicate、`delta`） | 200、5 件。定期実行は `failed` だが、データは残る | 実接続 |
| `Products`（delegate） | 502 | 実接続 |
| `Products(1)?$expand=supplier` | **502**（`Suppliers` は複製済みでも） | 実接続 |
| `OrderItems?$expand=product` | 502 | 実接続 |
| `OrderItems`、`Orders?$expand=items`（ローカルのみ） | 200 | 実接続 |

### `delta` と `full` の違い

| `mode` | 同期の流れ | 取得に失敗すると |
|---|---|---|
| `delta` | 差分を取得 → `UPSERT` | データは変わらない |
| `full` | ローカルを全削除 → 全件取得 → `UPSERT` | 定期実行では、空になる |

「複製しておけば provider が止まっても使える」は、`delta` では成り立つが、定期実行の `full` では成り立たない。
一方、provider での削除を反映できるのは `full` だけ（[03-replicate の R3](03-replicate.md#r3-provider-での削除)）。

`Categories` に `mode: "full"` を指定して定期や非同期で実行した場合も同じになるはず（未検証）。

## シナリオの状況

| シナリオ | 状況 |
|---|---|
| P1 `addPipeline` と `PIPELINE.MAP` | 確認済み（`$expand` は複製を使わない。フックは登録順に注意） |
| P2 外部起動と実行履歴 | 確認済み |
| P3 リトライとエラー記録 | 確認済み（定期実行の `full` は空になる。`async: true` はサーバーが停止する） |
| X1 provider 停止時 | 確認済み（delegate は 502、複製はローカルから返る） |
