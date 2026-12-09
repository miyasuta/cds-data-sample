using { CatalogService } from 'provider-catalog-service';
namespace consumer.catalog; // 名前の衝突を避けるために定義

@federation.delegate: { update: true }
entity Products as projection on CatalogService.Products {
    ID,
    name,
    price,
    currency,
    stock,
    modifiedAt,
    category : redirected to Categories,
    supplier : redirected to Suppliers
}

@federation.replicate: { preload: true, schedule: 30000, mode: 'delta', delta: { field: 'modifiedAt' }  }
entity Categories as projection on CatalogService.Categories {
    ID,
    name,
    description,
    modifiedAt
}

@cds.persistence.table
entity Suppliers as projection on CatalogService.Suppliers {
    ID,
    name,
    country,
    city,
    email,
    modifiedAt
}
