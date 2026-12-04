using { provider } from '../db/schema';

@odata @hcql
service CatalogService {
  entity Products as projection on provider.Products;
  entity Categories as projection on provider.Categories;
  entity Suppliers as projection on provider.Suppliers;
}