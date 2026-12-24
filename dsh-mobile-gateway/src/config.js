import { homedir } from 'node:os'
import { join } from 'node:path'
import { DEFAULT_BIND, DEFAULT_PORT, WS_BUFFER_FRAMES, WS_DEAD_AFTER_MS, WS_HEARTBEAT_MS } from './version.js'

export const DEFAULT_CONFIG = Object.freeze({
  port: DEFAULT_PORT,
  bind: DEFAULT_BIND,
  upstream: 'auto',
  uiProxy: true,
  mobileWeb: true,
  tokenTtlDays: 0,
  approvalFollowHost: true,
  autoAudit: true,
  emitAutoApprovals: false,
  stateDir: '',
  publicUrl: '',
  // Auto Tailscale channel: detect the tailnet + already-open `tailscale serve` HTTPS port and
  // mount the gateway under a sub-path there (no manual `tailscale serve` command, no new port).
  autoTailscale: true,
  servePath: '/dsh-mobile',
  // LAN direct access: listen on all interfaces + advertise _dsh-mobile._tcp via Bonjour/mDNS so
  // iPhones on the same Wi-Fi can auto-discover and connect over plaintext HTTP.
  lanEnabled: true,
  lanBind: '0.0.0.0',
  lanServiceName: '',
  // Legacy manual-mode fallback port, only used when autoTailscale is disabled and no publicUrl is set.
  publicHttpsPort: 8443,
  heartbeatMs: WS_HEARTBEAT_MS,
  deadAfterMs: WS_DEAD_AFTER_MS,
  ringBufferFrames: WS_BUFFER_FRAMES,
  approvalDelegateOnDisconnect: true,
  approvalsEnabled: true,
})

export function defaultStateDir() {
  return join(homedir(), '.dsh', 'mobile')
}

/** Normalize user config from cordis.patch.yml / tests; never throws on unknown keys. */
export function normalizeConfig(raw) {
  const input = raw && typeof raw === 'object' ? raw : {}
  const port = Number.isFinite(Number(input.port)) ? Math.trunc(Number(input.port)) : DEFAULT_PORT
  const cfg = {
    ...DEFAULT_CONFIG,
    ...input,
    port: port >= 1 && port <= 65535 ? port : DEFAULT_PORT,
    bind: typeof input.bind === 'string' && input.bind ? input.bind : DEFAULT_BIND,
    stateDir: typeof input.stateDir === 'string' && input.stateDir ? input.stateDir : defaultStateDir(),
  }
  cfg.heartbeatMs = Math.max(2000, Number(cfg.heartbeatMs) || WS_HEARTBEAT_MS)
  cfg.deadAfterMs = Math.max(cfg.heartbeatMs * 2, Number(cfg.deadAfterMs) || WS_DEAD_AFTER_MS)
  cfg.ringBufferFrames = Math.max(10, Math.trunc(Number(cfg.ringBufferFrames) || WS_BUFFER_FRAMES))
  cfg.tokenTtlDays = Math.max(0, Number(cfg.tokenTtlDays) || 0)
  cfg.publicUrl = typeof cfg.publicUrl === 'string' ? cfg.publicUrl.trim() : ''
  cfg.publicHttpsPort = Number.isFinite(Number(cfg.publicHttpsPort)) && Number(cfg.publicHttpsPort) > 0 ? Math.trunc(Number(cfg.publicHttpsPort)) : 8443
  const autoRaw = input.autoTailscale
  cfg.autoTailscale = !(autoRaw === false || autoRaw === 'false' || autoRaw === 0 || autoRaw === '0')
  let servePath = typeof input.servePath === 'string' && input.servePath.trim() ? input.servePath.trim() : '/dsh-mobile'
  if (!servePath.startsWith('/')) servePath = `/${servePath}`
  servePath = servePath.replace(/\/+/g, '/')
  if (servePath.length > 1) servePath = servePath.replace(/\/+$/, '')
  cfg.servePath = servePath || '/dsh-mobile'
  const lanRaw = input.lanEnabled
  cfg.lanEnabled = !(lanRaw === false || lanRaw === 'false' || lanRaw === 0 || lanRaw === '0')
  cfg.lanBind = typeof input.lanBind === 'string' && input.lanBind.trim() ? input.lanBind.trim() : '0.0.0.0'
  cfg.lanServiceName = typeof input.lanServiceName === 'string' ? input.lanServiceName.trim() : ''
  cfg.approvalFollowHost = cfg.approvalFollowHost !== false
  return cfg
}
