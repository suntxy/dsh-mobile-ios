import { readJson, sendJson } from '../http.js'
import { badRequest } from '../errors.js'

const P = '/mobile-api/v1'

/** Pick zh/en display strings from DSH's LocalizedText (string | {en, [locale]}). */
function localized(value, fallback = '') {
  if (typeof value === 'string' && value) return { zh: value, en: value }
  if (value && typeof value === 'object') {
    const en = typeof value.en === 'string' && value.en ? value.en : ''
    const zh = [value['zh-cn'], value['zh-hans'], value.zh, value['zh-hant']]
      .find(v => typeof v === 'string' && v) ?? en
    return { zh: zh || en || String(fallback ?? ''), en: en || zh || String(fallback ?? '') }
  }
  return { zh: String(fallback ?? ''), en: String(fallback ?? '') }
}

/** Keep the mobile payload small: no base64 icons, no raw plugin rows metadata. */
export function publicPluginBundle(b) {
  const rows = Array.isArray(b?.rows) ? b.rows : []
  const err = b?.error
  return {
    name: String(b?.name ?? ''),
    title: localized(b?.meta?.title, b?.name),
    description: localized(b?.meta?.description ?? b?.description, ''),
    version: b?.version ?? null,
    official: b?.official === true,
    optional: b?.optional === true,
    installed: b?.installed === true,
    enabled: b?.enabled === true,
    removable: b?.removable === true,
    availability: b?.availability ?? null,
    update: b?.update ?? null,
    installTarget: b?.installTarget && typeof b.installTarget === 'object'
      ? { spec: String(b.installTarget.spec ?? ''), version: String(b.installTarget.version ?? '') }
      : null,
    readOnlyReason: b?.readOnlyReason ?? null,
    listedByDefault: b?.listedByDefault !== false,
    error: err ? {
      code: String(err.code ?? 'operation-error'),
      diagnostic: err.diagnostic ? String(err.diagnostic).slice(0, 1500) : null,
      incompatible: err.incompatible ?? null,
      platforms: err.platforms ?? null,
    } : null,
    rows: rows.map(r => ({
      id: String(r.rowId ?? r.id ?? ''),
      moduleName: String(r.moduleName ?? ''),
      title: localized(r.meta?.title, r.moduleName ?? r.rowId ?? ''),
      entryId: r.entryId ?? null,
    })),
    overrideCount: Array.isArray(b?.overrides) ? b.overrides.length : 0,
  }
}

function publicChange(res) {
  const r = res ?? {}
  return {
    changed: r.changed === true,
    application: String(r.application ?? 'failed'),
    restartReason: r.restartReason ?? null,
    stage: r.stage ?? null,
    target: r.target ?? null,
    bundle: r.bundle ?? null,
    version: r.version ?? null,
    enabled: r.enabled ?? null,
    error: r.error ? {
      code: String(r.error.code ?? 'operation-error'),
      diagnostic: r.error.diagnostic ? String(r.error.diagnostic).slice(0, 1500) : null,
      incompatible: r.error.incompatible ?? null,
      platforms: r.error.platforms ?? null,
    } : null,
    pendingBuilds: Array.isArray(r.pendingBuilds) ? r.pendingBuilds : [],
    approvedBuilds: Array.isArray(r.approvedBuilds) ? r.approvedBuilds : [],
    packageResult: r.packageResult ? {
      exitCode: r.packageResult.exitCode ?? null,
      timedOut: r.packageResult.timedOut === true,
      output: String(r.packageResult.output ?? '').slice(0, 4000),
    } : null,
  }
}

/**
 * Profile plugin management (dsh-plugin-manager). Toggling a bundle persists `disabled`
 * / the profile bundle selection; installing runs the host's pnpm flow with the new
 * bundle enabled. Every mutating route requires input permission (read-only is denied).
 */
export function registerPlugins(router, g) {
  router.get(`${P}/plugins`, async (req, res) => {
    if (typeof g.bridge.pluginBundles !== 'function') {
      sendJson(res, 200, { ok: true, available: false, plugins: [] })
      return
    }
    const plugins = await g.pluginBundles()
    sendJson(res, 200, { ok: true, available: true, plugins: plugins.map(publicPluginBundle) })
  }, { auth: true })

  router.post(`${P}/plugins/enabled`, async (req, res, ctx) => {
    const body = await readJson(req)
    const name = String(body.name ?? '').trim()
    if (!name) throw badRequest('缺少插件包名')
    if (typeof body.enabled !== 'boolean') throw badRequest('缺少 enabled 布尔值')
    const result = await g.setPluginEnabled(name, body.enabled)
    try { g.hub.publish('plugins_changed', {}, { scope: 'all' }) } catch { /* ignore */ }
    sendJson(res, 200, { ok: true, result: publicChange(result) })
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/plugins/inspect`, async (req, res) => {
    const body = await readJson(req)
    const spec = String(body.spec ?? '').trim()
    if (!spec) throw badRequest('请输入要检查的插件包名或地址')
    if (spec.length > 500) throw badRequest('插件地址过长')
    sendJson(res, 200, { ok: true, inspection: await g.inspectPlugin(spec) })
  }, { auth: true, perm: 'allowInput' })

  router.post(`${P}/plugins/install`, async (req, res) => {
    const body = await readJson(req)
    const spec = String(body.spec ?? '').trim()
    if (!spec) throw badRequest('请输入要安装的插件包名或地址')
    if (spec.length > 500) throw badRequest('插件地址过长')
    const result = await g.installPlugin(spec)
    try { g.hub.publish('plugins_changed', {}, { scope: 'all' }) } catch { /* ignore */ }
    sendJson(res, 200, { ok: true, result: publicChange(result) })
  }, { auth: true, perm: 'allowInput' })
}
