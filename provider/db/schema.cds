using { managed } from '@sap/cds/common';
namespace provider;

entity Products: managed {
  key ID       : Integer;
      name     : String(100);
      price    : Decimal(9,2);
      currency : String(3);
      stock    : Integer;
      category : Association to Categories;
      supplier : Association to Suppliers;
}

entity Categories: managed{
  key ID          : Integer;
      name        : String(50);
      description : String(200);
}

entity Suppliers: managed {
  key ID       : Integer;
      name     : String(100);
      country  : String(2);
      city     : String(50);
      email    : String(100);
}

