# Genio session broker

The iPhone sends its WebRTC offer to this private Node.js service. The broker supplies the project key and initial session settings to [OpenAI Live](https://developers.openai.com/api/docs/guides/voice-webrtc?api=live) and returns only the SDP answer. Audio, optional video and data-channel events then travel directly between the phone and OpenAI.

## Run and test

Use Node.js 22 or later. No package installation is needed. From `server/`, run `node --test` or `npm test`. The tests use fake credentials, loopback HTTP and local mocks. They never call OpenAI.

Configure these variables in the server's secret manager or service environment.

| Variable | Value |
| --- | --- |
| `OPENAI_API_KEY` | Server-only OpenAI project key with access to GPT-Live 1.2, GPT-6 Luna and web search. |
| `GENIO_SESSION_TOKEN` | Separate, high-entropy bearer token for your trusted phone. Use a password manager to generate 32 random bytes encoded as 64 hex characters. |
| `PORT` | Optional TCP port. Defaults to `3000`. |

Start with `node server.mjs` or `npm start`. With a protected environment file outside the repository you can also run `node --env-file=/secure/path/genio.env server.mjs`. Limit file access to the service account. Put **only the Genio token** in the iPhone's Keychain. Keep secrets out of the app bundle, repository, URLs, logs and shell history.

## Reach the broker over HTTPS

Node binds to `127.0.0.1`. Run the HTTPS reverse proxy on the same host. Use a hostname the phone can reach and a certificate it trusts. Keep port 3000 private. A minimal [Caddy configuration](https://caddyserver.com/docs/caddyfile/directives/reverse_proxy) for your own domain is shown below.

```caddyfile
genio.example.org {
    handle /api/session {
        request_body {
            max_size 65536
        }
        reverse_proxy 127.0.0.1:3000
    }
    handle {
        respond 404
    }
}
```

The resulting endpoint is `https://genio.example.org/api/session`. Replace the sample hostname. Preserve `Authorization`, disable request and response body logging, and keep TLS verification enabled. Prefer a private network or VPN. Configure connection and request limits at the network edge. The broker accepts up to ten validated session attempts per rolling minute per process. Session creation can incur charges even if connection setup fails. It times out after 15 seconds upstream and never retries automatically. Monitor project usage and set cost alerts.

**Trust boundary.** Use this shared secret for a personal installation. Anyone who obtains it can create billable sessions. To revoke access to new sessions, change the token, restart the service and update Keychain. End existing calls separately. For a multi-user deployment use per-user authentication, authorization and quotas. The initial request cannot override policy. A connected client can still send instructions and update Responses settings over the data channel. Keep application permissions and action validation in the app.

## Protocol

- Send `POST /api/session` with `Authorization: Bearer <GENIO_SESSION_TOKEN>` and `Content-Type: application/json`. The only JSON fields are `sdp` (the full local offer after ICE gathering) and `language` (`"it"` or `"en"`). The body limit is 64 KiB. Browser-origin requests are rejected.
- A successful response is HTTP 201 with `{"sdp":"<SDP answer>"}`. Use the value as the remote answer. The broker excludes OpenAI's session ID and error details from its responses.
- An error has a short `error` code. Check the token on 401, the body on 400/413/415, and back off on 429. A 502 or 504 means the upstream exchange failed or timed out. Avoid retry loops.

## App integration

The server creates a `gpt-live-1.2` session with `store: false`, Responses delegation to `gpt-6-luna`, hosted `web_search` and sequential tool calls. No audio format is specified because WebRTC negotiates it.

1. Create the `oai-events` channel before the offer. For camera support negotiate a send-only H.264 video transceiver. HTTP starts the session. Wait for `session.started` without sending `session.start`.
2. Register app tools with `session.update` under `session.delegation.responses.tools`. Keep `delegation.type` as `responses`. Include `{"type":"web_search"}` in the replacement tools array. Omit unchanged settings. Handle `responses_validation_failed` even after receiving `session.updated`.
3. Follow the [delegation and tools guide](https://developers.openai.com/api/docs/guides/live-delegation). Collect nested `response.output_item.done` function calls from `response.event` envelopes. Validate locally, return one `response.item.create` with a `function_call_output` per pending call, then one `response.create`. Hosted web search runs automatically.
4. On hang-up send `session.close` and wait for `session.closed` before releasing the peer connection, with a bounded fallback for connection loss. See [managing Live sessions](https://developers.openai.com/api/docs/guides/live-conversations).
