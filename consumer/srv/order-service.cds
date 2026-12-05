using {consumer} from '../db/schema';
using {consumer.catalog as remote} from '../apis/provider';

service OrderService {
    entity Orders     as projection on consumer.Orders;
    entity OrderItems as projection on consumer.OrderItems;

    @readonly
    entity Products   as projection on remote.Products;

    @readonly
    entity Categories as projection on remote.Categories;

    @readonly
    entity Suppliers  as projection on remote.Suppliers;
}
