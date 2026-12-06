import cds from '@sap/cds'

export class OrderService extends cds.ApplicationService { init() {

  const { Orders, OrderItems, Products, Categories, Suppliers } = cds.entities('OrderService')

  this.after ('UPDATE', Products, async (products, req) => {
    const cache = await cds.connect.to('caching')
    await cache.deleteByTag('federation:Products')
    console.log('Cache invalidated for Products')

  })



  return super.init()
}}
