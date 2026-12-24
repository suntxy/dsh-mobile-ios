import { readJson, sendJson } from '../http.js'

const P = '/mobile-api/v1'

/**
 * Whitelisted host-default writes for future sessions. These are intentionally separate
 * from the generic host settings namespace: the phone can only change the default
 * permission preset and default model, never provider keys, MCP config, or arbitrary
 * profile fields. Both endpoints require input permission; default permission also
 * requires the existing desktop-granted permission-preset switch.
 */
export function registerSettings(router, g) {
  router.post(`${P}/settings/default-permission`, async (req, res, ctx) => {
    const body = await readJson(req)
    sendJson(res, 200, await g.setDefaultPermissionPreset(ctx.device, body.preset))
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/settings/default-model`, async (req, res, ctx) => {
    const body = await readJson(req)
    sendJson(res, 200, await g.setDefaultModel(ctx.device, body))
  }, { auth: true, perm: 'allowInput' })
}
