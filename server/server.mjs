import { createBroker } from './broker.mjs'

const port = Number(process.env.PORT ?? 3000)
if (!Number.isInteger(port) || port < 1 || port > 65535) {
  throw new Error('PORT must be an integer from 1 to 65535')
}

const server = createBroker({
  apiKey: process.env.OPENAI_API_KEY,
  token: process.env.GENIO_SESSION_TOKEN,
})

server.listen(port, '127.0.0.1', () => {
  console.log(`Genio session broker listening on 127.0.0.1:${port}`)
})
