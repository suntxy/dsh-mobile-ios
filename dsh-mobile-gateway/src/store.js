import { chmod, mkdir, readFile, rename, writeFile, appendFile } from 'node:fs/promises'
import { join } from 'node:path'
import { randomCode, randomId, randomToken, safeEqualHex, sha256Hex, nowMs, truncateText } from './util.js'
import { GatewayError, forbidden, tooMany, unauthorized } from './errors.js'
import { PAIR_CODE_TTL_MS, PAIR_LOCK_MS, PAIR_MAX_FAILURES } from './version.js'

export const PERMISSION_DEFAULTS = Object.freeze({
  allowInput: true,
  allowApprove: true,
  allowFiles: true,
  readOnly: false,
  allowTerminal: true,
  followHost: true,
  allowToggleAuto: false,
})

const PERMISSION_KEYS = Object.keys(PERMISSION_DEFAULTS)

export function normalizePermissions(input, base = PERMISSION_DEFAULTS) {
  const out = { ...base }
  if (input && typeof input === 'object') {
    for (const key of PERMISSION_KEYS) {
      if (typeof input[key] === 'boolean') out[key] = input[key]
    }
  }
  // readOnly is a master switch for writes/approvals/mode toggles; keep stored bits
  // intact so turning it off restores the previous grants.
  return out
}

/** Effective permissions after applying readOnly. */
export function effectivePermissions(perms) {
  if (!perms.readOnly) return { ...perms }
  return { ...perms, allowInput: false, allowApprove: false, allowToggleAuto: false }
}

/**
 * Persistent device + pairing store.
 * File layout (~/.dsh/mobile/devices.json, mode 0600):
 * {
 *   version: 1,
 *   devices: [{ deviceId, name, tokenHash, createdAt, lastSeenAt, expiresAt?, permissions }],
 *   pair: { codeHash, expiresAt, failures, lockedUntil } | null
 * }
 */
export class DeviceStore {
  constructor({ stateDir, tokenTtlDays = 0, activityLimit = 200, now = nowMs }) {
    this.stateDir = stateDir
    this.file = join(stateDir, 'devices.json')
    this.activityFile = join(stateDir, 'activity.log')
    this.tokenTtlDays = tokenTtlDays
    this.activityLimit = activityLimit
    this.now = now
    this.state = { version: 1, devices: [], pair: null }
    this.activity = []
    this.loaded = false
    this._writeChain = Promise.resolve()
  }

  async init() {
    if (this.loaded) return
    await mkdir(this.stateDir, { recursive: true, mode: 0o700 })
    try {
      const raw = await readFile(this.file, 'utf8')
      const parsed = JSON.parse(raw)
      if (parsed && typeof parsed === 'object' && Array.isArray(parsed.devices)) {
        this.state.devices = parsed.devices
        this.state.pair = parsed.pair ?? null
      }
    } catch (error) {
      if (error?.code !== 'ENOENT') {
        // Corrupt store: keep a copy for forensics and start clean.
        try { await rename(this.file, `${this.file}.corrupt-${Date.now()}`) } catch { /* ignore */ }
      }
    }
    // Load recent activity (best effort, tail only).
    try {
      const raw = await readFile(this.activityFile, 'utf8')
      const lines = raw.trim().split('\n').filter(Boolean).slice(-this.activityLimit)
      this.activity = lines.map(line => { try { return JSON.parse(line) } catch { return null } }).filter(Boolean)
    } catch { /* first run */ }
    this.loaded = true
  }

  _save() {
    const payload = JSON.stringify(this.state, null, 2)
    this._writeChain = this._writeChain.then(async () => {
      const tmp = `${this.file}.${process.pid}.tmp`
      await writeFile(tmp, payload, { mode: 0o600 })
      await chmod(tmp, 0o600).catch(() => {})
      await rename(tmp, this.file)
    }).catch(() => {})
    return this._writeChain
  }

  // ---------- devices ----------

  listDevices() {
    return this.state.devices.map(d => this.publicDevice(d))
  }

  publicDevice(d) {
    return {
      deviceId: d.deviceId,
      name: d.name,
      createdAt: d.createdAt,
      lastSeenAt: d.lastSeenAt ?? null,
      expiresAt: d.expiresAt ?? null,
      permissions: { ...PERMISSION_DEFAULTS, ...d.permissions },
      online: false, // filled by gateway
    }
  }

  getDevice(deviceId) {
    return this.state.devices.find(d => d.deviceId === deviceId) ?? null
  }

  async addDevice({ name, permissions }) {
    const token = randomToken(32)
    const device = {
      deviceId: randomId('dev_', 8),
      name: sanitizeDeviceName(name),
      tokenHash: sha256Hex(token),
      createdAt: this.now(),
      lastSeenAt: this.now(),
      expiresAt: this.tokenTtlDays > 0 ? this.now() + this.tokenTtlDays * 86_400_000 : null,
      permissions: normalizePermissions(permissions),
    }
    this.state.devices.push(device)
    await this._save()
    return { device, token }
  }

  async removeDevice(deviceId) {
    const before = this.state.devices.length
    this.state.devices = this.state.devices.filter(d => d.deviceId !== deviceId)
    if (this.state.devices.length === before) return false
    await this._save()
    return true
  }

  async removeAllDevices() {
    this.state.devices = []
    this.state.pair = null
    await this._save()
  }

  async updatePermissions(deviceId, patch) {
    const device = this.getDevice(deviceId)
    if (!device) return null
    device.permissions = normalizePermissions(patch, { ...PERMISSION_DEFAULTS, ...device.permissions })
    await this._save()
    return this.publicDevice(device)
  }

  async renameDevice(deviceId, name) {
    const device = this.getDevice(deviceId)
    if (!device) return null
    device.name = sanitizeDeviceName(name)
    await this._save()
    return this.publicDevice(device)
  }

  /** Resolve a bearer token to a live device or throw 401. */
  authenticate(token) {
    if (typeof token !== 'string' || token.length < 20) throw unauthorized('缺少设备令牌')
    const hash = sha256Hex(token)
    const device = this.state.devices.find(d => safeEqualHex(d.tokenHash, hash))
    if (!device) throw unauthorized('设备令牌无效或已被吊销')
    if (device.expiresAt && this.now() > device.expiresAt) throw unauthorized('设备令牌已过期，请重新配对')
    return device
  }

  touch(device) {
    const now = this.now()
    if (!device.lastSeenAt || now - device.lastSeenAt > 60_000) {
      device.lastSeenAt = now
      void this._save()
    }
  }

  // ---------- pairing ----------

  /** Generate a new 6-digit pairing code (invalidates any previous one). */
  async beginPairing({ ttlMs = PAIR_CODE_TTL_MS } = {}) {
    const pair = this.state.pair
    const now = this.now()
    if (pair?.lockedUntil && pair.lockedUntil > now) {
      throw tooMany('PAIR_LOCKED', `配对失败次数过多，请于 ${Math.ceil((pair.lockedUntil - now) / 1000)} 秒后重试`)
    }
    const code = randomCode(6)
    const salt = randomToken(8)
    this.state.pair = {
      codeHash: sha256Hex(`${salt}:${code}`),
      salt,
      expiresAt: now + ttlMs,
      failures: pair?.failures ?? 0,
      lockedUntil: pair?.lockedUntil && pair.lockedUntil > now ? pair.lockedUntil : null,
    }
    await this._save()
    return { code, expiresAt: this.state.pair.expiresAt, ttlMs }
  }

  pairingStatus() {
    const pair = this.state.pair
    const now = this.now()
    if (!pair) return { active: false, locked: false }
    return {
      active: pair.expiresAt > now,
      expiresAt: pair.expiresAt,
      locked: Boolean(pair.lockedUntil && pair.lockedUntil > now),
      lockedUntil: pair.lockedUntil ?? null,
      failures: pair.failures ?? 0,
    }
  }

  /**
   * Verify a pairing code and create a device. Throws on invalid/expired/locked.
   * The 6-digit code is single-use: consumed on success.
   */
  async completePairing({ code, deviceName, permissions }) {
    const pair = this.state.pair
    const now = this.now()
    if (!pair) throw new GatewayError(400, 'PAIR_CODE_INVALID', '配对码无效，请在桌面端重新生成')
    if (pair.lockedUntil && pair.lockedUntil > now) {
      throw tooMany('PAIR_LOCKED', `配对失败次数过多，请于 ${Math.ceil((pair.lockedUntil - now) / 1000)} 秒后重试`)
    }
    if (pair.expiresAt <= now) {
      throw new GatewayError(400, 'PAIR_CODE_EXPIRED', '配对码已过期，请在桌面端重新生成')
    }
    const normalized = String(code ?? '').trim()
    const hash = sha256Hex(`${pair.salt}:${normalized}`)
    if (!/^\d{6}$/.test(normalized) || !safeEqualHex(pair.codeHash, hash)) {
      pair.failures = (pair.failures ?? 0) + 1
      if (pair.failures >= PAIR_MAX_FAILURES) {
        pair.lockedUntil = now + PAIR_LOCK_MS
        pair.failures = 0
        await this._save()
        throw tooMany('PAIR_LOCKED', '配对失败次数过多，已锁定 10 分钟')
      }
      await this._save()
      throw new GatewayError(400, 'PAIR_CODE_INVALID', '配对码不正确')
    }
    // Consume the code, reset failure counters, create device.
    this.state.pair = null
    const { device, token } = await this.addDevice({ name: deviceName, permissions })
    return { device, token }
  }

  // ---------- activity ----------

  async appendActivity(entry) {
    const row = { ts: new Date(entry.ts ?? this.now()).toISOString(), ...entry }
    if (typeof row.detail === 'string') row.detail = truncateText(row.detail, 200)
    this.activity.push(row)
    if (this.activity.length > this.activityLimit) this.activity.splice(0, this.activity.length - this.activityLimit)
    await appendFile(this.activityFile, `${JSON.stringify(row)}\n`, { mode: 0o600 }).catch(() => {})
    return row
  }

  listActivity({ since, limit = 50 } = {}) {
    let rows = this.activity
    if (since) {
      const t = Date.parse(since)
      if (Number.isFinite(t)) rows = rows.filter(r => Date.parse(r.ts) > t)
    }
    return rows.slice(-Math.max(1, Math.min(limit, this.activityLimit)))
  }
}

export function sanitizeDeviceName(name) {
  const s = String(name ?? '').replace(/[\u0000-\u001f\u007f]/g, ' ').trim().slice(0, 40)
  return s || '未命名设备'
}

export { forbidden }
