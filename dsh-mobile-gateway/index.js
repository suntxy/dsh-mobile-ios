/**
 * dsh-mobile-gateway — host entry.
 *
 * 1) Owns a fixed loopback HTTP/WebSocket listener (default 127.0.0.1:30800) for the
 *    iPhone app and tailscale serve (https 8443 -> 30800).
 * 2) Registers `/dsh-mobile-gateway` on the host webServer so the desktop settings
 *    panel can reach the admin API same-origin (authenticated by dsh itself).
 */
import { createRequire } from 'node:module'
import { normalizeConfig } from './src/config.js'
import { createLogger } from './src/logger.js'
import { HostBridge } from './src/bridge/host.js'
import { createGateway } from './src/gateway.js'
import { CHANNEL } from './src/version.js'

export const name = 'dsh-mobile-gateway'
export const inject = ['webServer']

const require = createRequire(import.meta.url)

/** Optional QR encoder (qrcode). Returns null when the dependency is unavailable. */
function makeQrSvg(logger) {
  try {
    require.resolve('qrcode')
  } catch {
    return null
  }
  return async (text) => {
    const mod = await import('qrcode')
    const QR = mod.default ?? mod
    return QR.toString(String(text), {
      type: 'svg',
      margin: 1,
      width: 320,
      errorCorrectionLevel: 'M',
      color: { dark: '#07080c', light: '#ffffff' },
    })
  }
}

export function apply(ctx, config) {
  const cfg = normalizeConfig(config)
  const hostLog = ctx && typeof ctx.logger === 'object' && ctx.logger ? ctx.logger : null
  const sink = hostLog && typeof hostLog.info === 'function'
    ? {
        info: (msg) => { try { hostLog.info(msg) } catch { /* ignore */ } },
        warn: (msg) => { try { (hostLog.warn ?? hostLog.info)?.call(hostLog, msg) } catch { /* ignore */ } },
        error: (msg) => { try { (hostLog.error ?? hostLog.warn ?? hostLog.info)?.call(hostLog, msg) } catch { /* ignore */ } },
      }
    : undefined
  const logger = createLogger({ stateDir: cfg.stateDir, sink })
  const qrSvg = makeQrSvg(logger)
  if (!qrSvg) logger.info('qrcode module not found; pairing QR image disabled (pair link / code still work)')

  const bridge = new HostBridge(ctx, { logger })
  const gw = createGateway({ ctx, config: cfg, bridge, logger, qrSvg })

  const startServer = () => {
    const disposeHook = gw.installHostHook(ctx)
    void gw.listen(cfg.port, cfg.bind).catch((error) => {
      logger.error(`cannot listen on ${cfg.bind}:${cfg.port}: ${error?.message ?? error}`)
    })
    return () => {
      try { disposeHook() } catch { /* ignore */ }
      try { gw.stop() } catch { /* ignore */ }
    }
  }

  try {
    if (typeof ctx.effect === 'function') ctx.effect(startServer, 'dsh-mobile-gateway: server')
    else startServer()
  } catch (error) {
    logger.warn(`effect registration failed, starting directly: ${error?.message ?? error}`)
    startServer()
  }

  // Same-origin admin route through the host webServer (desktop settings panel).
  try {
    const webServer = ctx?.webServer
    if (webServer && typeof webServer.register === 'function') {
      const register = () => webServer.register({
        kind: 'prefix',
        path: CHANNEL,
        auth: 'required',
        handler: (req, res) => gw.handle(req, res, { viaHost: true, stripPrefix: CHANNEL }),
      })
      if (typeof ctx.effect === 'function') ctx.effect(register, 'dsh-mobile-gateway: host route')
      else register()
    }
  } catch (error) {
    logger.warn(`host route registration skipped: ${error?.message ?? error}`)
  }
}
