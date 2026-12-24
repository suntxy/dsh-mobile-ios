import { readJson, sendJson } from '../http.js'

export function registerPublic(router, g) {
  router.get('/mobile-api/v1/health', async (req, res) => {
    sendJson(res, 200, g.healthPayload())
  })

  // Remote pairing: anonymous, protected by the single-use 6-digit code + lockout.
  router.post('/mobile-api/v1/pair/complete', async (req, res) => {
    const body = await readJson(req)
    sendJson(res, 200, await g.completePair(req, body))
  })

  // Pairing code generation: loopback only (never exposed through tailscale serve).
  router.post('/mobile-api/v1/pair/begin', async (req, res) => {
    sendJson(res, 200, await g.beginPair())
  }, { loopback: true })
}
