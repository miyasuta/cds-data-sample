using { managed } from '@sap/cds/common';
namespace consumer;

entity Orders: managed {
    key ID: UUID;
    items: Composition of many OrderItems on items.order = $self;
}

entity OrderItems: managed {
    key ID: UUID;
        order: Association to Orders;
        quantity: Integer;
}