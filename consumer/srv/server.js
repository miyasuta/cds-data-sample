import cds from '@sap/cds'

cds.on('served', async () => {
    const pipelines = await cds.connect.to('data-pipeline')

    pipelines.before('PIPELINE.MAP', 'Suppliers', async(req) => {
        req.data.sourceRecords.forEach(record => {
            if (!record.email) return
            // mask email address
            // example: sales@yamakawa.example.com  →  ***@yamakawa.example.com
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