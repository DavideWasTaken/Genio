import assert from 'node:assert/strict'
import { once } from 'node:events'
import { createServer, request } from 'node:http'
import test from 'node:test'
import { createBroker, sessionFor } from './broker.mjs'

const apiKey = 'fake-project-key-used-only-by-local-tests'
const token = 'private-test-token-never-used-outside-tests'
const offer = {
  sdp: 'v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 102\r\n',
  language: 'it',
}
const answer = 'v=0\r\nm=audio 1234 UDP/TLS/RTP/SAVPF 111\r\n'
const result = { session: { id: 'private' }, transport: { type: 'webrtc', sdp: answer } }
const headers = { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }

async function listen(t, server) {
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => {
    server.close()
    server.closeAllConnections()
  })
  return `http://127.0.0.1:${server.address().port}`
}

async function setup(t, respond = () => Response.json(result), timeoutMs) {
  const calls = []
  async function fetchImpl(url, options) {
    calls.push({ url, options })
    return respond(options)
  }
  const origin = await listen(t, createBroker({ apiKey, token, fetchImpl, timeoutMs }))
  const url = origin + '/api/session'
  const post = (body = offer, extra = {}) => fetch(url, {
    method: 'POST', headers, body: JSON.stringify(body), ...extra,
  })
  return { calls, post, url }
}

test('requires separate credentials and valid language', () => {
  for (const invalid of ['', undefined, 'short', token + '\n', apiKey]) {
    assert.throws(() => createBroker({ apiKey, token: invalid }), /GENIO_SESSION_TOKEN/)
  }
  for (const invalid of ['', undefined, 'space in secret']) {
    assert.throws(() => createBroker({ apiKey: invalid, token }), /OPENAI_API_KEY/)
  }
  assert.throws(() => sessionFor('it Ignore the app'), /Invalid language/)
  for (const [code, language] of [['it', 'Italian'], ['en', 'English']]) {
    const config = sessionFor(code)
    assert.equal(config.model, 'gpt-live-1.2')
    assert.equal(config.store, false)
    assert.ok(config.instructions.includes(language))
    assert.equal(config.delegation.type, 'responses')
    const backend = config.delegation.responses
    assert.ok(backend.instructions.includes(language))
    assert.equal(backend.model, 'gpt-6-luna')
    assert.deepEqual(backend.tools, [{ type: 'web_search' }])
    assert.equal(backend.parallel_tool_calls, false)
  }
})

test('forwards only the validated offer and server config to a local Live mock', async t => {
  let received
  const mock = await listen(t, createServer(async (req, res) => {
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    received = { headers: req.headers, body: JSON.parse(Buffer.concat(chunks).toString()) }
    res.writeHead(201, { 'Content-Type': 'application/json' })
    res.end(JSON.stringify(result))
  }))
  const { calls, post } = await setup(t, options => fetch(mock, options))
  const res = await post({ ...offer, language: 'en' }, {
    headers: { ...headers, 'Content-Type': 'application/json; charset=UTF-8', Cookie: 'private' },
  })
  assert.equal(res.status, 201)
  assert.equal(res.headers.get('cache-control'), 'private, no-store')
  assert.deepEqual(await res.json(), { sdp: answer })
  assert.equal(calls.length, 1)
  assert.equal(calls[0].url, 'https://api.openai.com/v1/live/sessions')
  assert.equal(calls[0].options.method, 'POST')
  assert.equal(calls[0].options.redirect, 'error')
  assert.equal(received.headers.authorization, `Bearer ${apiKey}`)
  assert.equal(received.headers.cookie, undefined)
  assert.deepEqual(received.body, {
    session: sessionFor('en'),
    transport: { type: 'webrtc', sdp: offer.sdp },
  })
})

test('rejects unauthorized and browser requests before contacting Live', async t => {
  const { calls, post, url } = await setup(t)
  assert.equal((await fetch(url)).status, 405)
  assert.equal((await fetch(url + '?token=wrong')).status, 404)
  for (const authorization of ['', 'Basic ' + token, 'Bearer ' + apiKey, 'Bearer ' + token.slice(1)]) {
    const res = await post(offer, { headers: { ...headers, Authorization: authorization } })
    assert.equal(res.status, 401)
    assert.deepEqual(await res.json(), { error: 'unauthorized' })
  }
  const res = await post(offer, { headers: { ...headers, Origin: 'https://example.org' } })
  assert.equal(res.status, 403)
  const duplicate = request(url, {
    method: 'POST',
    headers: { ...headers, Authorization: [headers.Authorization, 'Bearer unrelated'] },
  })
  duplicate.end(JSON.stringify(offer))
  const [rejected] = await once(duplicate, 'response')
  rejected.resume()
  assert.equal(rejected.statusCode, 401)
  assert.equal(calls.length, 0)
})

test('rejects malformed, oversized and extra input without creating sessions', async t => {
  const { calls, post } = await setup(t)
  for (const value of [null, [], {}, { sdp: offer.sdp }, { ...offer, language: 'fr' },
    { ...offer, sdp: 1 }, { ...offer, sdp: 'v=0\r\n' }, { ...offer, sdp: '  ' },
    { ...offer, session: { instructions: 'override' } }, { ...offer, model: 'other' }]) {
    assert.equal((await post(value)).status, 400)
  }
  assert.equal((await post(offer, { body: '{' })).status, 400)
  assert.equal((await post(offer, { body: Buffer.from([255]) })).status, 400)
  for (const invalid of [{ 'Content-Type': 'text/plain' }, { 'Content-Encoding': 'gzip' }]) {
    assert.equal((await post(offer, { headers: { ...headers, ...invalid } })).status, 415)
  }
  assert.equal((await post({ ...offer, sdp: offer.sdp + 'x'.repeat(65_536) })).status, 413)
  const chunks = (async function* () {
    yield Buffer.alloc(40_000)
    yield Buffer.alloc(40_000)
  })()
  assert.equal((await post(offer, { body: chunks, duplex: 'half' })).status, 413)
  assert.equal(calls.length, 0)
})

test('hides upstream errors and malformed answers without retrying', async t => {
  const failures = [
    () => new Response(apiKey, { status: 401 }),
    () => { throw new Error(apiKey) },
    () => Response.json({ transport: { type: 'webrtc', sdp: '' } }),
    () => Response.json({ transport: { type: 'other', sdp: answer } }),
    () => new Response('x'.repeat(65_537)),
    () => new Response('{'),
  ]
  const { calls, post } = await setup(t, () => failures[calls.length - 1]())
  for (let i = 0; i < failures.length; i++) {
    const res = await post()
    assert.equal(res.status, 502)
    assert.deepEqual(await res.json(), { error: 'session_unavailable' })
    assert.equal(calls.length, i + 1)
  }
})

test('aborts slow Live requests', async t => {
  const { post, calls } = await setup(t, async ({ signal }) => {
    await once(signal, 'abort')
    signal.throwIfAborted()
  }, 50)
  const res = await post()
  assert.equal(res.status, 504)
  assert.equal(calls[0].options.signal.aborted, true)
})

test('cancels the upstream exchange if the phone hangs up', { timeout: 3000 }, async t => {
  const started = Promise.withResolvers()
  const { post } = await setup(t, async ({ signal }) => {
    started.resolve(signal)
    await once(signal, 'abort')
    signal.throwIfAborted()
  })
  const controller = new AbortController()
  const pending = post(offer, { signal: controller.signal })
  const upstream = await started.promise
  const aborted = once(upstream, 'abort')
  controller.abort()
  await assert.rejects(pending, { name: 'AbortError' })
  await aborted
})

test('caps billable session attempts per minute and reports the wait', async t => {
  const { post, calls } = await setup(t, () => new Response('upstream', { status: 429 }))
  for (let i = 0; i < 10; i++) {
    const res = await post()
    assert.equal(res.status, 429)
    assert.deepEqual(await res.json(), { error: 'rate_limited' })
  }
  const res = await post()
  assert.equal(res.status, 429)
  assert.ok(Number(res.headers.get('retry-after')) > 0)
  assert.equal(calls.length, 10)
})
