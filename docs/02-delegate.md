# 02. `@federation.delegate`（Products）の検証

[ベースライン](01-baseline.md)に cds-data プラグインを入れ、`Products` を都度取得にして
F1〜F6 を試した記録。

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
| cds-caching | 3.1.1（F5 で追加） |

### 起動順

**provider → consumer** の順に起動する。

```bash
# ターミナル 1
cd provider && DEBUG=hcql cds watch --port 4004
# ターミナル 2
cd consumer && cds watch --port 4005
```

### ログの見方

| 設定 | 見えるもの |
|---|---|
| provider で `DEBUG=hcql` | 受け取ったクエリ（CQN） |
| provider で `DEBUG=odata` | 受け取ったクエリ（OData のパラメータ） |
| consumer で `DEBUG=remote` | 送るリクエスト（CQN は省略表示） |

provider の DB はインメモリなので、書き換えた値は再起動で元に戻る。

## 導入と接続

### 手順

1. consumer に `cds-data-federation` と `cds-data-pipeline` を追加する
2. [consumer/package.json](../consumer/package.json) に接続先を定義する

   ```json
   "cds": { "requires": { "CatalogService": { "kind": "hcql" } } }
   ```

   キーは npm パッケージ名ではなく、**サービス名**。

3. [consumer/apis/provider.cds](../consumer/apis/provider.cds) の `Products` に `@federation.delegate` を付ける

起動ログ（実接続）:

```
[cds-data-federation] - Discovered 1 @federation.* entities
[cds-data-federation] - Registered delegate handler for Products -> CatalogService
[cds-data-federation] - Registered local expand resolver for OrderService.OrderItems (associations: product)
```

### URL を書かなくてもつながる理由

`cds watch` は、提供するサービスを `~/.cds/services/<port>.json` に登録する。
`cds.requires` に書いたサービスは、この登録からサービス名で解決される。

### つまずいた点

| 状況 | 挙動 | 区分 |
|---|---|---|
| `cds.requires.CatalogService` がない | provider が起動していても、consumer はモックのまま | 実接続 |
| モックで動いている別の consumer がある | その consumer も `CatalogService` を登録するので、本物の provider が隠れることがある | 実接続 |
| 登録がある状態で `credentials.url` を指定 | `package.json` の URL より、起動中のサービスの登録が優先される | 隔離 |
| `cds.requires` はあるが annotation がない | `Products` が 501（`@cds.persistence.skip ... cannot be served generically`） | 実接続 |

### Cloud SDK

`@sap-cloud-sdk/*` はインストールしていないが、リモート呼び出しは動いた
（`Executing via native fetch.`）。cds-data の README では、OData のリモートサービスに
必要なパッケージとして挙げられている。本番環境は未確認。

## F1: クエリの受け渡し

```
GET http://localhost:4005/odata/v4/order/Products?$filter=stock gt 50&$orderby=price&$top=2&$count=true
```

結果（実接続）: `$filter` / `$orderby` / `$top` / `$count` と、Consumption View の列の指定が、
**1 本のクエリ**で provider に届いた。

### HCQL と OData の違い

`kind` を `odata` にして同じリクエストを送った（全体の比較は [F6](#f6-odata-と-hcql-の比較)）。

| 接続 | provider に届いたもの |
|---|---|
| `hcql` | `SELECT` 1 本。`orderBy` は `price` と、暗黙の `ID` 昇順 |
| `odata` | `$select`、`$filter`、`$orderby=price`、`$top`、`$count`。ログに `ID` の並びは出ていない |

## F2: ローカルからリモートへの `$expand`

| リクエスト | 結果 | 区分 |
|---|---|---|
| `OrderItems?$expand=product` | 展開できる。provider へのクエリは `ID in (10 件)` の 1 本（N+1 にならない） | 実接続 |
| `Orders(ID)/items?$expand=product` | 展開できる | 実接続（HCQL / OData） |
| `Orders?$expand=items($expand=product)` | `items` は返るが `product` がない。**エラーも出ない** | 実接続（HCQL / OData） |

- 入れ子の `$expand` は、**モックでは展開できる**。モックだけでは気づけない
- 原因（コード、`srv/delegation/expand-local-to-remote.js`）:
  federation 対象への関連を直接持つエンティティ（`OrderItems`）にだけ処理が登録され、
  1 段目の `$expand` しか扱わない。キーは重複を除き、100 件ずつ取得する

## F3: リモートの項目で絞り込む・並べ替える

### 絞り込み

```
GET http://localhost:4005/odata/v4/order/OrderItems?$filter=product/price gt 10&$expand=product
```

結果（実接続）: provider へのクエリは **2 本**。

1. 条件に合う `Products` の `ID` を取得（5 件）
2. `$expand` 用に、参照されている 4 件を取得

返る明細は 4 件。コード（`remote-navigation-filters.js`）では、条件を `product_ID in (...)` に
書き換えている。ナビゲーション条件ごとに 1 クエリで、複合キーは非対応。
リモートの失敗時は警告を出して元の条件を残す（その影響は未確認）。

### 並べ替え

```
GET http://localhost:4005/odata/v4/order/OrderItems?$orderby=product/price&$expand=product
```

結果（実接続）: **200 が返るが、並べ替えは無視される**。

- `asc` と `desc` で順序が同じ。`$top=3` は安い順の 3 件にならない
- provider には `$expand` 用のクエリだけが届き、`orderBy` はない
- パッケージの README / AGENTS.md / skills を簡単に検索した範囲では、この制限の記載は
  見つからなかった（Web サイトは未確認）

## 追加実験

どちらも検証後に元に戻した。

### A. Consumption View のフラット化

`Products` の Consumption View に `category.name as categoryName` を追加する。

| 確認内容 | 結果 | 区分 |
|---|---|---|
| `$orderby=categoryName` | `category.name` として provider に渡り、順序は正しい | 実接続 |
| `categoryName` の値（`name` より後に定義） | **商品名が表示される** | 実接続 |
| `categoryName` を `name` より上に定義 | 正しく表示される（HCQL） | 実接続 |
| 上の回避策 + `$select=name,categoryName` など | 商品名が表示される | 隔離 |
| プラグインなしの `remote.run`（@sap/cds 10.2.2） | 再現する。HCQL は列順に依存、OData はどちらの順でも誤り | 隔離 |

プラグインではなく CAP 側の挙動。CAP 内部の該当箇所と、他のバージョンは未確認。
provider 側でフラット化する方法は未確認。

#### 同名の列がある場合だけの問題か

プラグインなしの `remote.run` で、列の組み合わせを変えて比べた（@sap/cds 10.2.2、区分: 隔離）。

| 列の書き方 | HCQL | OData |
|---|---|---|
| `category.description as categoryDescription`、`supplier.city as supplierCity`（同名なし） | 正しい | **別名が効かず**、`category_description`、`supplier_city` で返る |
| `category.name as categoryName`（`name` が先） | **`categoryName` に商品名が入る** | **`categoryName` に商品名が入る**（`category_name` も返る） |
| `category.name as categoryName`（`categoryName` が先、または `name` を選ばない） | 正しい | `category_name` で返り、`categoryName` がない |

- HCQL: 試した範囲では、**パスの末尾の名前**（別名ではない）が、先に選ばれた列と同じときだけ起きる。
  `〜.ID` や `〜.name` は重なりやすい
- `supplier.ID as supplierKey` でも同じで、`supplierKey` に商品の `ID` が入る
  （[04-pipeline](04-pipeline.md#on-条件の関連で回避できるか)）
- OData: 同名がなくても、別名で返らない

#### 公式ドキュメントの記述

[CAP-Level Service Integration](https://cap.cloud.sap/docs/guides/integration/calesi) より（要約）。

- Consumption View の例で、`airline.name as airline` のようなフラット化を使っている
- OData はこの非正規化に対応していない。例が動くのは、provider が HCQL も提供しているから
- リモートのエンティティへの関連の追加は、unmanaged association なら可能（managed は不可）
- 同名の列で値を取り違える件の記載は、読んだ範囲にはない

#### 指針（delegate の場合）

| 操作 | 判断 |
|---|---|
| 項目の絞り込み、同じエンティティ内のリネーム | 使ってよい |
| `redirected to` での関連の付け替え | 使ってよい（今のモデルで動いている） |
| フラット化（HCQL） | パスの末尾の名前が他の列と重ならない場合だけ。`$select` で順番が変わるので、定義順での回避には頼らない |
| フラット化（OData） | 避ける。`$expand` で取る |

複製（replicate / pipeline）でフラット化した場合に同じことが起きるかは未検証。

### B. ローカル側のサービスにリモートの項目を持ってくる

```cds
entity OrderItems as projection on consumer.OrderItems {
    *,
    product.price as productPrice
};
```

| 状態 | 起動 | `$orderby=productPrice` |
|---|---|---|
| モック（provider 停止） | できる | 価格順に並ぶ |
| 実接続 | **起動エラー** | 試せない |

`cds compile srv --to sql` は通る。実接続のエラー:

```
Invalid navigation along association “product” in path “product.price” to target
“consumer.catalog.Products” having annotation “@cds.persistence.skip”
```

### A と B の違い: どこの DB で実行されるか

`@cds.persistence.skip` はモデルに書いていない。付けているのは**プラグインではなく CAP 本体**
（コード、`@sap/cds/lib/dbs/cds-deploy.js` の `exclude_external_entities_in`）。

- `cds.requires` のサービスが接続先（credentials）を持つと、そのサービスの外部エンティティに
  `@cds.persistence.skip: true` を付け、それを使う射影にも連鎖して付ける
- 接続先がない（モック）と、skip を外してローカルのテーブルにする
- 隔離した consumer を `DEBUG=deploy` で起動した結果（実接続）:

  ```
  [deploy] - excluding external entity CatalogService.Products
  [deploy] - excluding external entity consumer.catalog.Products
  [deploy] - excluding external entity OrderService.Products
  ```

  `Categories` と `Suppliers` も同様に出る
- 「`cannot be served generically`」の 501 も、この skip が原因
- プラグインは、`@federation.delegate` の射影にも skip を付ける（`annotation-scanner.js` の
  `markDerivedReadModel`）。ただし B のエラーの原因は CAP が付けた skip

| | A（`categoryName`、リモート側） | B（`productPrice`、ローカル側） |
|---|---|---|
| 定義する場所 | `Products` の Consumption View | ローカルの `OrderItems` |
| 実行方法 | provider に CQN を送る | ローカル DB で JOIN する |
| 実接続での結果 | 動く（列順の問題は別） | 起動エラー |

接続先がある場合、`Products` はローカル DB にないので、JOIN の相手がない。
起動時に止めているのは、実行時の失敗を避けるためと考えられる（コードの解釈で、未確認）。
モックでは `Products` がローカルのテーブルになるので、JOIN できてしまう。

**未検証の見立て:** `@federation.replicate` なら、プラグインが `@cds.persistence.skip: false` と
`@cds.persistence.table: true` を付ける（`annotation-scanner.js`）ので、ローカルにテーブルができ、
ローカル側のフラット化も動くはず。R1 で `Categories` を使って確かめる。

→ `Products` を一時的に複製にして確認した。動いた（[03-replicate](03-replicate.md#delegate-の制限は解消するか)）。

## F4: 更新（`writable`）

### 手順と結果

```
PATCH http://localhost:4005/odata/v4/order/Products(1)
Content-Type: application/json

{"stock": 99}
```

provider 側で確認:

```
GET http://localhost:4004/odata/v4/catalog/Products(1)
```

| 状態 | 結果 | 区分 |
|---|---|---|
| 指定なし | 405 `Entity "OrderService.Products" is read-only` | 実接続 |
| `writable: true`（サービス側の `@readonly` は外す） | 更新できる。provider の `stock` と `modifiedAt` が変わる | 実接続 |
| 更新だけ許可して PATCH | 成功 | 実接続 |
| 同じ設定で POST | 405 `CREATE not allowed on Products` | 実接続 |
| 同じ設定で DELETE | 405 `DELETE not allowed on Products` | 実接続 |

### `@readonly` との関係

| `@federation.delegate` | サービス側の `@readonly` | PATCH | 区分 |
|---|---|---|---|
| 指定なし | あり | 405 | 隔離（モック） |
| 指定なし | なし | 405 | 隔離（モック） |
| `writable: true` | あり | 405 | 隔離（モック） |
| `writable: true` | なし | 書き込みハンドラまで届く | 隔離（モック） |

- 書き込みの指定がないと、**プラグインが `@readonly` を付ける**
  （コード、`srv/annotation-scanner.js`）
- 書き込みを許可するには、annotation の指定と、サービス側の `@readonly` の削除の**両方**が必要
- 起動ログに `(write: ...)` が付く
- provider の `modifiedBy` は `anonymous`。認証を設定していないので、
  ユーザー伝播ができるかはこれだけでは判断できない

## F5: キャッシュ

`@federation.delegate` の `cache` に、2 つの戦略がある。

| | `response`（既定） | `entity` |
|---|---|---|
| 実装 | cds-caching | SQLite のテーブル（cds-data-pipeline 経由） |
| 単位 | クエリごと | エンティティ全体 |
| 追加するもの | `cds-caching` | `management.reuse.api: true`（後述） |

### `response`（cds-caching）

#### 手順

```bash
npm add cds-caching -w consumer
```

```cds
@federation.delegate: { update: true, cache: { ttl: 60000 } }
```

`cds.requires.caching` は手で追加しなくても有効になった。起動ログ:

```
[cds-data-federation] - Registered cached delegate handler for Products -> CatalogService (service: caching, ttl: 60000ms)
```

確認に使ったリクエスト（consumer を再起動してから、60 秒以内に上から順に実行）:

```
GET   http://localhost:4005/odata/v4/order/Products?$top=3&$select=ID,stock
GET   http://localhost:4005/odata/v4/order/Products?$top=2&$select=ID,stock
PATCH http://localhost:4005/odata/v4/order/Products(1)   {"stock": 33}
GET   http://localhost:4005/odata/v4/order/Products?$top=3&$select=ID,stock
GET   http://localhost:4005/odata/v4/order/Products(1)?$select=ID,stock
```

#### 結果

| 操作 | provider への到達 | 区分 |
|---|---|---|
| 同じクエリの 2 回目 | 届かない | 実接続 / 隔離 |
| `$top` や `$filter` を変える | 届く（別のキャッシュ） | `$top` は実接続 / 隔離、`$filter` は隔離 |
| consumer 経由の PATCH | 届く（HCQL では `UPDATE`） | 実接続 / 隔離 |
| PATCH 後、更新前と同じ一覧を取得 | **届かない**（更新前のキャッシュが返る） | 実接続 / 隔離 |
| PATCH 後、`Products(1)` をキー指定で取得 | 届く | 実接続 / 隔離 |

- **consumer 経由で更新しても、キャッシュは自動では消えない**
- 一覧とキー指定は別のキャッシュなので、TTL 内は在庫が食い違うことがある
  （隔離では、一覧が古い値、キー指定が新しい値になることを確認）
- provider を直接更新した場合も、一覧は TTL 内は古い値のまま（隔離）

#### 更新後にキャッシュを消す

[consumer/srv/order-service.js](../consumer/srv/order-service.js) の `after` ハンドラで、
タグ単位に削除する。

```js
this.after('UPDATE', Products, async () => {
  const cache = await cds.connect.to('caching')
  await cache.deleteByTag('federation:Products')
})
```

- プラグインは `federation:<エンティティ名>` のタグを自動で付ける
  （[Annotations reference](https://mikezaschka.github.io/cds-data/federation/reference/annotations.html)）。
  `<エンティティ名>` は**短い名前**（`Products`）。`federation:consumer.catalog.Products` では消えない（隔離）
- 実接続で、PATCH 後の一覧に新しい `stock` が出ることを確認した
- `await` を付ける。付けないと、削除が終わる前にレスポンスが返り、直後の読み取りが古い値に当たりうる
- **annotation だけでは消えない:**
  - `cache: { invalidateOnWrite: true }` は、プラグインのコードに出てこない。指定しても、エラーも警告もなく無視される
    （隔離で、PATCH 後も古い値のままを確認）
  - cds-caching の `@cache.invalidateOnWrite: true` は cds-caching 自身のキャッシュ用で、付けるタグが
    `entity:<名前>` のため、federation のキャッシュは消えない（隔離）
- この方法で消せるのは consumer 経由の更新だけ。provider を直接更新した場合は、TTL を待つ

### `entity`

#### 手順

```cds
@federation.delegate: { update: true, cache: { ttl: 60000, strategy: 'entity' } }
```

これだけでは、起動時に次のエラーになる。

```
[cds-data-pipeline] - Failed to add pipeline data-federation-cache:consumer.catalog.Products:
Error: no such table: plugin_data_pipeline_Pipelines
```

`cds deploy` は不要。**cds-data-pipeline の DB モデルが、初期設定ではモデルに読み込まれない**のが原因
（コード、`lib/plugin-roots.js`）。次のどちらかで読み込まれる（隔離で、どちらも解消を確認）。

- `package.json` に `management.reuse.api: true`（`console` でも可）を入れる
- `srv/` で `using from 'cds-data-pipeline/index.cds';` を書く

```json
"data-pipeline": {
  "impl": "cds-data-pipeline",
  "management": { "reuse": { "api": true } }
}
```

federation のインストールのページと caching のページを読んだ範囲では、この前提の記載は見つからなかった
（リポジトリのソースは未確認）。`api` を入れると、管理用の OData が `/pipeline` で公開される。

#### 結果（実接続）

| 操作 | provider への到達 |
|---|---|
| 最初の読み取り | **3 本**: 全列の `SELECT`（`limit 1000 offset 0`、`where` なし）、次のページ（`offset 20`）、件数の検証（`count(*)`） |
| 以降の読み取り（`$top`、`$filter`、`$orderby` を変える） | 届かない。結果は正しい |
| consumer 経由の PATCH | 届く。ただし一覧には**古い値**が返る |
| PATCH から TTL（60 秒）以上待った後の読み取り | 全件取得のクエリが**再び**届く |

- 元のリクエストの条件は provider に渡らない。初回は**全件**を取得し、条件はローカルの SQLite で処理する
- 更新の反映は、**TTL 切れ後の最初の読み取り**。コード上、書き込みのハンドラは provider に送るだけで、
  `entity` のキャッシュには触れない。`deleteByTag` が効かないのは、置き場所が cds-caching ではなく
  SQLite のテーブルだから
- TTL 切れの読み取りは、取り直す間待たされる設定のはず（ドキュメントの `wait` の既定値は `true`。
  待ち時間は未計測）
- 入れ子の `$expand`（`Orders?$expand=items($expand=product)`）は、`entity` にしても展開されない。
  `replicate` では展開できた（[03-replicate](03-replicate.md#delegate-の制限は解消するか)）

### 戦略の比較

| | `response` | `entity` |
|---|---|---|
| 条件を変えたとき | provider へ届く（別のキャッシュ） | 届かない |
| 初回のコスト | 条件分だけ | **全件** |
| consumer 経由の更新後 | タグの削除で反映できる | 反映できない。TTL を待つ |
| 前提 | `cds-caching` | `management.reuse.api: true` |
| 入れ子の `$expand` | 展開されない | 展開されない |

`Products` は 20 件程度なので、`entity` の初回の負荷は見えない。大きなエンティティでの影響は未計測。

## F6: OData と HCQL の比較

`CatalogService` の接続を `hcql` と `odata` で切り替えて、同じリクエストを比べた。

### 比べ方

- **ログ（実接続）:** `kind` を `odata` にして、provider を `DEBUG=odata` で起動し、F2・F3・F4 を実行して、届くクエリを見る
- **機械的な比較（隔離）:** 1 つの provider に、HCQL の consumer と OData の consumer を別ポートで同時につなぎ、
  同じ 17 リクエストを送って、ステータスと JSON（`modifiedAt` は除く）を比べる
- キャッシュは外し、`@federation.delegate: { update: true }` だけにする

### 結果の同一性

**GET は、すべてステータスも JSON も並び順も同じ**だった（隔離）。

- F1 の絞り込み・並べ替え・件数、`$skip`、キー指定、`contains()`
- `Products?$expand=category,supplier`、`OrderItems?$expand=product`
- `product/price gt 10` での絞り込み、`$orderby=product/price`（どちらも並べ替えは無視される）
- 入れ子の `$expand`（どちらも `product` が展開されない）

### 違い

#### provider に届くクエリ

| リクエスト | HCQL | OData | 区分 |
|---|---|---|---|
| F2 `OrderItems?$expand=product` | 1 本 | **2 本**（`$top=1000`、続けて `$skip=10`） | 実接続 |
| F3 `product/price gt 10` | 2 本 | **4 本**（`ID` の取得が 2 本、展開用の取得が 2 本） | 実接続 |
| F4 PATCH | `UPDATE` の CQN | `PATCH /odata/v4/catalog/Products(1)` | 実接続 |
| キーの条件 | `ID in (...)` | `ID eq 1 or ID eq 9 or ...` | 実接続 |
| 価格の条件（F3） | `price > '10'`（文字列） | `price gt 10`（数値） | 実接続 |

provider へのログ行数は、隔離でも同じ傾向だった（`$expand` と `contains()` の読み取りは HCQL 1 本、OData 2 本）。

#### 本数が増える理由（プラグインの実装）

OData が余計に 1 本多いのは、OData や CAP の仕様ではなく、**プラグインが読み取りをページ送りしているから**
（コード、`srv/delegation/paged-remote-query.js` のコメント）。

- OData のリモートには、`$top` に関係なく返す行数を制限するものがある（例: Northwind は 20 行）
- CAP の `srv.run()` は、そのときの `@odata.nextLink` を捨てて、配列だけを返す。そのまま転送すると、**結果が黙って途中で切れる**
- そこでプラグインは `$top=1000` / `$skip` で、**空のページが返るまで**繰り返す
- クライアントが `$top` を指定し、その件数がそろえば止まる。展開や絞り込みの内部クエリは `$top` を持たないので、
  **空のページを確認する 1 本が必ず余計に届く**
- HCQL は行数の制限がないので、1 回で読む

つまり、`req.query` をそのまま `remote.run` に渡す自前のハンドラは 1 回しか送らない。その代わり、
行数を制限するリモートでは黙って切り詰められる。**プラグインを使う利点（切り詰めに強い）の代償が、OData のときの往復の増加**。
上限のない provider では、無駄になる。

キーの条件が `or` でつながるので、プラグインの 100 件ずつの取得で URL が長くなる。
キーが UUID のように長いと、URL の長さの制限に当たる可能性がある（未検証）。

#### 更新とエラー（隔離）

| 項目 | HCQL | OData |
|---|---|---|
| PATCH の応答 | `{"stock":77,"affected":1}`（送った項目と **`affected`**） | エンティティ全体 |
| 存在しないキー（PATCH / GET） | 404、`Remote call failed with status code undefined: Not Found` | 404、`Not Found` |
| `{"stock":"abc"}` | 400（consumer が検証。provider には届かない） | 同じ |
| POST（更新のみ許可） | 405 | 405 |

- HCQL では、provider の内部の `affected` が consumer の応答に混ざる。クライアントにエンティティが返らない
- HCQL のエラーメッセージに `status code undefined` が出る。ステータスは正しい
- `price: -5` は provider が受け付けた。provider に検証がないためで、プラグインとは関係ない

フラット化（`categoryName`）の違いは、[追加実験 A](#a-consumption-view-のフラット化)のとおり。

#### provider の行数の上限と HCQL / OData（隔離）

provider に `cds.query.limit.max = 5`（商品は 20 件）を設定して、プラグインを使う consumer と、
`this.on('READ', Products, req => remote.run(req.query))` だけの自前ハンドラの consumer を、
HCQL と OData でそれぞれ起動して比べた。

| 接続 | `$top` なし | `$top=100` | `$count=true` |
|---|---|---|---|
| プラグイン + HCQL | **5 件** | 5 件 | 5 件（count は 20） |
| プラグイン + OData | **20 件** | 20 件 | 20 件（count は 20） |
| 自前 + HCQL | 5 件 | 5 件 | 5 件（count は 20） |
| 自前 + OData | 5 件 | 5 件 | 5 件（count は 20） |

- provider の上限は **HCQL にも効く**。エラーも警告も出ず、5 件で黙って切れる
- プラグインのページ送りが効くのは **OData だけ**。ログでは `$skip` が 5、10、15、20 と進み、全件を取得した。
  HCQL は 1 回しか読まないので、切れる
- `@odata.count` は 20 のまま、行は 5 件になる。件数と行数が食い違う
- CAP は HTTP で来たリクエストすべてに `cds.query.limit`（既定の `max` は 1000）を付ける
  （コード、`@sap/cds/libx/_runtime/common/generic/paging.js`）。consumer のサービスに来たクエリにも
  `limit 1000` が付き、自前のハンドラはそれを転送する。provider にも同じ上限がある

##### 実運用への影響（推測。1000 件を超える場合は未検証）

- consumer も provider も CAP の既定値（1000）なら、**クライアントが読む一覧は問題ない**。
  両側が同じ上限で切り、クライアントは `$skip` などで続きを読める
- 危ないのは、**プラグインが内部で投げる `$top` なしのクエリ**。たとえば F3 の「条件に合う `ID` の取得」で、
  該当する商品が 1000 件を超えると、HCQL では黙って落ちる。結果は件数の少ない、誤ったものになる
- consumer の上限が provider より大きい設定だと、一覧も切れる
- 上限のある provider から**全件が必要**な処理には、HCQL は向かない。OData のほうが取りこぼしがない

### まとめ

- **結果は同じ**。違いは、provider への往復の数と、更新・エラーの応答の形
- 本数の違いはプラグインのページ送りによる。行数を制限しない provider では、HCQL のほうが少ない
- 本番の `$expand` で長いキーを使うときは、OData の URL の長さに注意する（未検証）
- 上限のある provider（CAP の既定を含む）では、HCQL は 1 回の読み取りで切れることがある。
  往復の少なさと、取りこぼしの有無は、トレードオフ
- 件数の多いエンティティの**全件が必要な処理**（上の内部クエリ、`entity` キャッシュの全件取得）は、delegate には向かない。
  絞り込んで `$top` とページ送りで読む使い方なら、provider 側の条件の押し下げ（F1）が効く（集計は未検証）

## シナリオの状況

| シナリオ | 状況 |
|---|---|
| F1 クエリの受け渡し | 確認済み |
| F2 `$expand` | 確認済み（入れ子は不可） |
| F3 絞り込み・並べ替え | 確認済み（絞り込みは可、並べ替えは無視される） |
| F4 `writable` | 確認済み |
| F5 キャッシュ | 確認済み（`response` は無効化のハンドラが必要、`entity` は更新が TTL 待ち） |
| F6 OData と HCQL | 確認済み（結果は同じ。本数と更新・エラーの応答が違う） |
| R1〜R3 / P1〜P3 / X1 | 未実施 |
