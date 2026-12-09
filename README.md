# cds-data-sample

Mike Zaschka 氏の [cds-data](https://mikezaschka.github.io/cds-data/) プラグイン
（`cds-data-federation` / `cds-data-pipeline`）を、自作の provider / consumer で動かして検証したリポジトリ。

[CAP の Calesi パターン](https://qiita.com/tami/items/ffbc39ceeceb4232dfe4) で弱点として挙げた
「リモートデータへのアクセス方式（都度呼び出し / ローカル複製）」を、このプラグインがどこまで解決するかを確かめた。

**結論:** annotation 数行で、都度取得・複製・キャッシュまで動く。ただし、**エラーも警告も出ずに結果が欠ける・ずれる**
ケースがいくつもある。特にモックでは再現しないものがあるので、本物の provider につないで確かめる必要がある。

## 構成

```
cds-data-sample/
├─ provider/   … 商品マスタサービス（Products / Categories / Suppliers、いずれも managed）
│  └─ apis/catalog-service/  … cds export で出力した API パッケージ
└─ consumer/   … 受注アプリ（Orders / OrderItems はローカル）
```

consumer は provider のエンティティを Consumption View で取り込み、エンティティごとに方式を変えている。

| エンティティ | 方式 | 書き方 |
|---|---|---|
| `Products` | 都度取得 | `@federation.delegate` |
| `Categories` | 複製（宣言的） | `@federation.replicate` |
| `Suppliers` | 複製（コード） | `cds-data-pipeline` の `addPipeline` |

## 試し方

Node.js 22 以上と `@sap/cds-dk` が必要。

```bash
npm install

# ターミナル 1（provider を先に起動する）
cd provider && cds watch --port 4004
# ターミナル 2
cd consumer && cds watch --port 4005
```

- リクエストは [consumer/test/http/](consumer/test/http/) にある（VS Code の REST Client 用）
- Pipeline Console: http://localhost:4005/pipeline-console/ （末尾の `/` が必要）
- provider の DB はインメモリなので、書き換えた値は再起動で戻る
- provider が受け取ったクエリを見るには、provider を `DEBUG=hcql`（OData 接続なら `DEBUG=odata`）で起動する

| ブランチ | 状態 |
|---|---|
| `main` | すべての検証を終えた状態（このブランチ） |
| `baseline` | プラグイン導入前（モックの provider で動く） |
| `cds-data-federation` | delegate まで |
| `cds-data-replicate` | replicate まで |

## 検証結果のまとめ

| シナリオ | 結果 |
|---|---|
| F1 `$filter` / `$orderby` / `$top` / `$count` | ✅ 1 本のクエリで provider に渡る |
| F2 ローカル → リモートの `$expand` | ✅ 1 段目は N+1 にならずに展開 / ⚠️ 入れ子は展開されない |
| F3 リモートの項目で絞り込み・並べ替え | ✅ 絞り込みは可 / ⚠️ 並べ替えは無視される |
| F4 `writable` で更新 | ✅ provider に反映される |
| F5 キャッシュ | ✅ 呼び出しは減る / ⚠️ 更新後に古い値が残る |
| F6 OData と HCQL | ✅ 結果は同じ / 往復の数、応答の形、行数上限の扱いが違う |
| R1 `preload` / `schedule` | ✅ 起動時と定期で同期 |
| R2 `delta`（`modifiedAt`） | ✅ 差分だけ取り込む |
| R3 provider での削除 | ⚠️ `delta` では残る。`full` なら消える |
| P1 `addPipeline` + `PIPELINE.MAP` | ✅ 変換（メールのマスク）できる |
| P2 外部起動と実行履歴 | ✅ `POST /pipeline/execute` と Console で確認できる |
| P3 provider 停止時 | ✅ 3 回リトライ / ⚠️ 失敗の記録が残らない、複製が空になるケースあり |
| X1 provider 停止中の consumer | delegate は 502、複製はローカルから返る（条件あり） |

複製にすると、delegate でできなかった入れ子の `$expand`、リモート項目での並べ替え、ローカル側での
フラット化（`product.price as productPrice`）はすべて動く。ローカル DB で JOIN できるから。

## 制約・注意点

「なんでもできる」わけではない。以下は実際に動かして見つかったつまずきポイント。
**太字**は、エラーも警告も出ないもの。

### delegate（都度取得）

| 症状 | 補足・対処 |
|---|---|
| **入れ子の `$expand`（`Orders?$expand=items($expand=product)`）で `product` が欠ける** | 1 段目の `$expand` しか扱わない。**モックでは展開できる**ので、モックだけでは気づけない |
| **`$orderby=product/price` が無視される** | 200 が返り、順序は変わらない。絞り込み（`$filter=product/price gt 10`）は効く |
| ローカル側で `product.price as productPrice` を定義すると起動エラー | リモートのエンティティはローカル DB にないので JOIN できない（CAP が `@cds.persistence.skip` を付ける）。モックでは動いてしまう |
| **Consumption View のフラット化（`category.name as categoryName`）で、別の列の値が入る** | CAP 側の挙動。HCQL ではパスの末尾の名前が他の列と重なると、商品名が入る。OData では別名が効かない。定義順を変えても `$select` で崩れるので、フラット化は避けて `$expand` で取る |
| 更新するには、annotation の指定とサービス側の `@readonly` の削除の両方が必要 | 指定がないとプラグインが `@readonly` を付ける。更新だけ許可すれば、POST / DELETE は 405 |
| **HCQL 接続で、provider の行数上限（`cds.query.limit.max`）を超える分が黙って切れる** | `@odata.count` と行数が食い違う。プラグインのページ送りは OData にしか効かない。逆に OData はページ送りの分、往復が増える |
| HCQL の PATCH は、エンティティではなく `{"stock":77,"affected":1}` を返す | OData はエンティティ全体を返す |

### キャッシュ（delegate の `cache`）

| 症状 | 補足・対処 |
|---|---|
| **`response`: consumer 経由で更新しても、キャッシュが消えない** | 一覧は TTL 内は古い値のまま。キー指定の取得は別のキャッシュなので新しい値になり、食い違う |
| **`cache: { invalidateOnWrite: true }` は無視される** | プラグインに実装がない。cds-caching の `@cache.invalidateOnWrite` もタグが違うので効かない。`after('UPDATE')` で `deleteByTag('federation:Products')`（短い名前）を呼ぶ |
| `entity`: そのままでは起動時に `no such table: plugin_data_pipeline_Pipelines` | `data-pipeline` に `management.reuse.api: true` を設定する |
| `entity`: 初回に全件を取得する。更新は TTL が切れるまで反映されない | 条件はローカルの SQLite で処理する。入れ子の `$expand` は `entity` でも展開されない |

### replicate（annotation での複製）

| 症状 | 補足・対処 |
|---|---|
| `delta: { field: ... }` だけでは差分にならない | `mode: 'delta'` も必要。起動ログに警告が出る |
| `mode: delta`（引用符なし）で、原因の分かりにくい SQLite のエラー | CDS が式として解釈する。文字列は引用符で囲む |
| **`delta` では、provider で削除した行が残り続ける** | 削除を反映するには `full` を実行する（`POST /pipeline/execute` に `"mode": "full"`）。定期は `delta` のまま続く |
| **実行結果の `created` は「書き込んだ件数」。`updated` は常に 0、`full` で消えた行も `deleted` に数えない** | 内部は `UPSERT`。新規と更新の区別や削除の件数が必要なら、フックで自前に記録する |
| 差分の基準は、取り込んだ行の最大値ではなく前回の実行時刻 | provider と consumer の時計のずれで取りこぼしうる（未検証） |
| データは同期した時点のもの | 価格や在庫のように変わりやすい項目は、複製に向かない |

### pipeline（コードでの複製）

| 症状 | 補足・対処 |
|---|---|
| **delegate の `Products?$expand=supplier` は、複製した `Suppliers` ではなく provider から取る** | 同じ consumer の API なのに、辿り方で値が違う。`PIPELINE.MAP` のマスクも効かず、元のメールアドレスが見える。managed association では、ローカルの関連先として扱われない |
| ↑ を `on` 条件の関連で回避すると、**別のサプライヤが結合される** | delegate のフラット化と同じ列の取り違え。この回避は使えない |
| **フックを `addPipeline` の後に登録すると、`preload: { wait: true }` の初回ロードで変換されない** | フックは `addPipeline` より前に登録する |
| **同期の `execute` が失敗しても、実行履歴に残らない** | 呼び出し元が 500 を受け取るだけで、管理 API からは失敗が分からない |
| `execute` に `async: true` を付けて失敗すると、**consumer のサーバーが停止する** | 応答は 200（accepted）。provider が止まっている可能性があるなら使わない |
| **`full` の定期実行中に provider が止まると、複製が空になる** | 全削除してから取得するため。`delta` ならデータは残る |

### 接続

| 症状 | 補足・対処 |
|---|---|
| provider が起動していても、consumer がモックで動く | `cds.requires` にサービス名で定義する。起動ログが `mocking CatalogService` ならモック |
| `credentials.url` を書いても、別の provider につながる | `cds watch` の登録（`~/.cds/services/`）が優先される。モックで動く別の consumer が、本物の provider を隠すこともある |

### provider が止まったとき（X1）

| リクエスト | 結果 |
|---|---|
| delegate の `Products`、`OrderItems?$expand=product` | 502 |
| **`Products?$expand=supplier`** | **502（`Suppliers` は複製済みでも）** |
| 複製した `Categories` / `Suppliers` | 200。ただし `full` の定期実行が走った後は空 |
| ローカルだけの `Orders` / `OrderItems` | 200 |

「複製しておけば provider が止まっても使える」は、`delta` では成り立つが、定期実行の `full` では成り立たない。
一方、削除を反映できるのは `full` だけ。

## 使い分けの目安

| 向いている方式 | 場面 |
|---|---|
| delegate | 変わりやすいデータ（価格・在庫）を 1 エンティティ単位で読む・更新する。入れ子の展開やリモート項目での並べ替えが要らない |
| replicate（`delta`） | ほぼ変わらないマスタ。ローカルで JOIN・並べ替えしたい。provider の停止に耐えたい。削除はたまに `full` で反映する |
| pipeline | 取り込み時に変換したい、実行のタイミングをコードや外部から制御したい |

## 詳細な記録

| ドキュメント | 内容 |
|---|---|
| [01-baseline](docs/01-baseline.md) | プラグイン導入前の土台（`cds export`、workspaces、モック） |
| [02-delegate](docs/02-delegate.md) | F1〜F6、フラット化と `@cds.persistence.skip` の追加実験 |
| [03-replicate](docs/03-replicate.md) | R1〜R3、delegate の制限が複製で解消するか |
| [04-pipeline](docs/04-pipeline.md) | P1〜P3、X1 |

各ドキュメントでは、結果ごとに確認方法（実接続 / 隔離した環境 / コードを読んだだけ）を区別している。
「未検証」と書いたものは推測を含む。

## 検証した環境

| 対象 | バージョン |
|---|---|
| Node.js | 25.2.1 |
| @sap/cds / @sap/cds-dk | 10.2.2 / 10.0.3 |
| cds-data-federation / cds-data-pipeline | 0.4.0 / 0.4.0 |
| cds-caching | 3.1.1 |

プラグインは 0.x なので、挙動は今後のバージョンで変わる可能性がある。
