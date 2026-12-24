import { createReadStream } from 'node:fs'
import { lstat, open, readdir, realpath, stat } from 'node:fs/promises'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { homedir } from 'node:os'
import { basename, extname, isAbsolute, join, posix, relative, resolve, sep } from 'node:path'
import { GatewayError, badRequest, forbidden, notFound } from './errors.js'
import { mimeOf, isImagePath, paginateText } from './results.js'
import { TEXT_PAGE_BYTES } from './version.js'

const execFileP = promisify(execFile)
const HIDDEN = new Set(['.git', 'node_modules', '.dsh', '.DS_Store'])
const MAX_TREE_ENTRIES = 500
const MAX_TEXT_BYTES = 4 * 1024 * 1024
const MAX_PATCH_BYTES = 2 * 1024 * 1024

function toPosix(p) {
  return p.split(sep).join('/')
}

function isInside(parent, child) {
  const rel = relative(parent, child)
  return rel === '' || (!rel.startsWith('..') && !isAbsolute(rel))
}

export class FileService {
  constructor({ bridge, config, logger }) {
    this.bridge = bridge
    this.config = config
    this.logger = logger
    this.home = homedir()
    this.denyDirs = [
      join(this.home, '.ssh'),
      join(this.home, '.aws'),
      join(this.home, '.gnupg'),
      join(this.home, '.kube'),
      join(this.home, '.config'),
      join(this.home, '.dsh', 'mobile'),
      join(this.home, '.dsh', 'profiles'),
      join(this.home, '.dsh', 'credentials'),
      join(this.home, 'Library', 'Keychains'),
    ]
  }

  extraAllowedDirs() {
    return [join(this.home, '.dsh', 'artifacts'), join(this.home, '.dsh', 'attachments')]
  }

  /**
   * Compute the allowed roots for a request: the session's workspace root and/or the named
   * workspace. Returns {primary, roots} where roots are canonical absolute paths.
   */
  async rootsFor({ sessionId, workspaceId } = {}) {
    const candidates = []
    const workspaces = await this.bridge.workspaces().catch(() => [])
    if (workspaceId) {
      const ws = workspaces.find(w => w.workspaceId === workspaceId)
      if (!ws) throw notFound('WORKSPACE_NOT_FOUND', `工作区不存在: ${workspaceId}`)
      candidates.push(ws.path)
    }
    if (sessionId) {
      const session = await this.bridge.getSession(sessionId).catch(() => null)
      if (!session) throw notFound('SESSION_NOT_FOUND', `会话不存在: ${sessionId}`)
      if (session.cwd) candidates.push(session.cwd)
    }
    if (candidates.length === 0) {
      if (workspaces.length === 0) throw forbidden('PATH_FORBIDDEN', '没有可访问的工作区')
      candidates.push(workspaces[0].path)
    }
    const roots = []
    for (const c of candidates) {
      try {
        const real = await realpath(c)
        if (!roots.includes(real)) roots.push(real)
      } catch { /* skip non-existent root */ }
    }
    if (roots.length === 0) throw forbidden('PATH_FORBIDDEN', '工作区目录不存在')
    for (const extra of this.extraAllowedDirs()) {
      try {
        const real = await realpath(extra)
        if ((await stat(real)).isDirectory() && !roots.includes(real)) roots.push(real)
      } catch { /* optional dir */ }
    }
    return { primary: roots[0], roots, workspaces }
  }

  _denyCheck(realPath) {
    for (const deny of this.denyDirs) {
      let denyReal = deny
      try { denyReal = realpathSyncSafe(deny) } catch { /* keep literal */ }
      if (isInside(denyReal, realPath) || isInside(deny, realPath)) {
        throw forbidden('PATH_FORBIDDEN', '该路径禁止访问')
      }
    }
  }

  /**
   * Resolve a client-supplied path under the fence.
   * Relative paths resolve against the primary root; absolute paths must lie inside a root.
   * Symlinks are resolved and must still land inside a root.
   */
  async resolve({ sessionId, workspaceId, path = '', mustExist = true } = {}) {
    if (typeof path !== 'string' || path.includes('\0')) throw badRequest('路径不合法')
    const { primary, roots } = await this.rootsFor({ sessionId, workspaceId })
    const cleaned = path.replace(/\\/g, '/').trim()
    const candidate = cleaned ? (isAbsolute(cleaned) ? resolve(cleaned) : resolve(primary, cleaned)) : primary

    // Resolve the deepest existing ancestor so `..` and symlink escapes are both caught.
    let probe = candidate
    const tail = []
    let realBase = null
    for (let i = 0; i < 64; i++) {
      try {
        realBase = await realpath(probe)
        break
      } catch (error) {
        if (error?.code === 'ENOENT' || error?.code === 'ENOTDIR') {
          const parent = resolve(probe, '..')
          if (parent === probe) break
          tail.unshift(basename(probe))
          probe = parent
          continue
        }
        throw forbidden('PATH_FORBIDDEN', '路径不可访问')
      }
    }
    if (!realBase) throw notFound('PATH_NOT_FOUND', '路径不存在')
    let real = tail.length ? join(realBase, ...tail) : realBase
    let root = roots.find(r => isInside(r, real))
    if (!root) {
      // Catalog artifacts live outside workspaces (allowed extras); everything else is fenced.
      const extra = roots.slice(1).find(r => isInside(r, real))
      if (!extra) throw forbidden('PATH_FORBIDDEN', '路径超出允许的工作区范围')
      root = extra
    }
    if (tail.length === 0) this._denyCheck(real)

    let info = null
    if (mustExist) {
      try { info = await stat(real) } catch { throw notFound('PATH_NOT_FOUND', '路径不存在') }
    }
    const rel = toPosix(relative(root, real))
    return { abs: real, rel, root, roots, info, isRoot: rel === '' }
  }

  async tree({ sessionId, workspaceId, path = '' } = {}) {
    const target = await this.resolve({ sessionId, workspaceId, path })
    if (!target.info || !target.info.isDirectory()) throw badRequest('该路径不是目录')
    let entries
    try {
      entries = await readdir(target.abs, { withFileTypes: true })
    } catch {
      throw forbidden('PATH_FORBIDDEN', '目录不可读')
    }
    const out = []
    let truncated = false
    const filtered = entries.filter(e => !HIDDEN.has(e.name))
    filtered.sort((a, b) => {
      const ad = a.isDirectory() ? 0 : 1
      const bd = b.isDirectory() ? 0 : 1
      if (ad !== bd) return ad - bd
      return a.name.localeCompare(b.name)
    })
    for (const e of filtered) {
      if (out.length >= MAX_TREE_ENTRIES) { truncated = true; break }
      const childAbs = join(target.abs, e.name)
      let childReal = childAbs
      try { childReal = await realpath(childAbs) } catch { /* dangling symlink */ }
      // Never list entries whose real target escapes the fence.
      let escaped = false
      if (childReal !== childAbs) escaped = !isInside(target.root, childReal)
      const relPath = toPosix(relative(target.root, childAbs))
      let size
      let type = e.isDirectory() ? 'dir' : e.isFile() ? 'file' : e.isSymbolicLink() ? (await stat(childAbs).then(s => s.isDirectory() ? 'dir' : 'file').catch(() => 'file')) : 'file'
      try {
        if (type === 'file') { const st = await stat(childAbs); size = st.size } else { const st = await stat(childAbs); type = st.isDirectory() ? 'dir' : 'file'; if (type === 'file') size = st.size }
      } catch { /* broken link: show as file without size */ }
      out.push({
        name: e.name,
        path: relPath,
        type,
        ...(size !== undefined ? { size } : {}),
        ...(type === 'file' ? { mime: mimeOf(e.name) } : {}),
        ...(e.isSymbolicLink() ? { symlink: true, ...(escaped ? { blocked: true } : {}) } : {}),
      })
    }
    return {
      path: target.rel,
      name: target.isRoot ? basename(target.root) : basename(target.abs),
      entries: out,
      truncated,
    }
  }

  async _readPrefix(abs, bytes = 8192) {
    const fh = await open(abs, 'r')
    try {
      const buf = Buffer.alloc(bytes)
      const { bytesRead } = await fh.read(buf, 0, bytes, 0)
      return buf.subarray(0, bytesRead)
    } finally {
      await fh.close()
    }
  }

  async readText({ sessionId, workspaceId, path, offset = 0, limit = 400 } = {}) {
    const target = await this.resolve({ sessionId, workspaceId, path })
    if (!target.info.isFile()) throw badRequest('该路径不是文件')
    if (target.info.size > MAX_TEXT_BYTES) {
      throw new GatewayError(413, 'FILE_TOO_LARGE', `文件超过 ${MAX_TEXT_BYTES} 字节，请使用 raw 流式查看或分享`)
    }
    const head = await this._readPrefix(target.abs, 8192)
    if (head.includes(0)) {
      throw new GatewayError(415, 'NOT_TEXT', '二进制文件不能按文本打开')
    }
    let text
    try {
      const fh = await open(target.abs, 'r')
      try {
        const buf = Buffer.alloc(target.info.size)
        if (target.info.size > 0) await fh.read(buf, 0, target.info.size, 0)
        text = buf.toString('utf8')
      } finally { await fh.close() }
    } catch {
      throw forbidden('PATH_FORBIDDEN', '文件不可读')
    }
    const page = paginateText(text, { offset, limit, maxBytes: TEXT_PAGE_BYTES })
    const mtimeMs = Math.round(target.info.mtimeMs)
    return {
      path: target.rel,
      name: basename(target.abs),
      mime: mimeOf(target.abs),
      kind: 'text',
      size: target.info.size,
      mtimeMs,
      etag: `W/"${target.info.size}-${mtimeMs}"`,
      binary: false,
      page,
    }
  }

  /** Metadata for raw streaming; the route layer streams target.abs with Range support. */
  async rawInfo({ sessionId, workspaceId, path } = {}) {
    const target = await this.resolve({ sessionId, workspaceId, path })
    if (!target.info.isFile()) throw badRequest('该路径不是文件')
    const mtimeMs = Math.round(target.info.mtimeMs)
    return {
      abs: target.abs,
      path: target.rel,
      name: basename(target.abs),
      size: target.info.size,
      mime: mimeOf(target.abs),
      isImage: isImagePath(target.abs),
      mtimeMs,
      etag: `W/"${target.info.size}-${mtimeMs}"`,
    }
  }

  /** Pipe a file to res with single-range support (206), ETag/304. */
  async streamRaw(res, info, req) {
    let start = 0
    let end = info.size - 1
    let status = 200
    const ifNoneMatch = req.headers['if-none-match']
    if (ifNoneMatch && ifNoneMatch === info.etag) {
      res.writeHead(304, { etag: info.etag, 'cache-control': 'private, max-age=0, must-revalidate' })
      res.end()
      return
    }
    const range = req.headers.range
    if (typeof range === 'string' && range.startsWith('bytes=')) {
      const m = /^(\d*)-(\d*)$/.exec(range.slice(6).split(',')[0].trim())
      if (m) {
        if (m[1] === '' && m[2] !== '') {
          const suffix = Number(m[2])
          start = Math.max(0, info.size - suffix)
        } else {
          start = Number(m[1] || 0)
          if (m[2] !== '') end = Math.min(info.size - 1, Number(m[2]))
        }
        if (!Number.isFinite(start) || !Number.isFinite(end) || start > end || start >= info.size) {
          res.writeHead(416, { 'content-range': `bytes */${info.size}` })
          res.end()
          return
        }
        status = 206
      }
    }
    const length = info.size === 0 ? 0 : end - start + 1
    const headers = {
      'content-type': info.mime,
      'content-length': String(length),
      'accept-ranges': 'bytes',
      etag: info.etag,
      'last-modified': new Date(info.mtimeMs).toUTCString(),
      'cache-control': 'private, max-age=0, must-revalidate',
      'content-disposition': `inline; filename*=UTF-8''${encodeURIComponent(info.name)}`,
      'x-content-type-options': 'nosniff',
    }
    if (status === 206) headers['content-range'] = `bytes ${start}-${end}/${info.size}`
    res.writeHead(status, headers)
    if (length === 0) { res.end(); return }
    await new Promise((resolveDone) => {
      const stream = createReadStream(info.abs, { start, end })
      stream.on('error', () => { try { res.destroy() } catch { /* ignore */ } resolveDone() })
      stream.on('end', resolveDone)
      res.on('close', () => { stream.destroy(); resolveDone() })
      stream.pipe(res)
    })
  }

  async _git(root, args, { maxBuffer = 8 * 1024 * 1024, timeout = 5000 } = {}) {
    try {
      const { stdout } = await execFileP('git', ['-C', root, ...args], {
        maxBuffer, timeout, env: { ...process.env, GIT_OPTIONAL_LOCKS: '0', GIT_TERMINAL_PROMPT: '0' },
      })
      return { ok: true, stdout }
    } catch (error) {
      return { ok: false, code: error?.code, stdout: typeof error?.stdout === 'string' ? error.stdout : '' }
    }
  }

  /**
   * Workspace change summary (tracked + untracked) and unified patch vs HEAD.
   * Read-only: only runs git status/diff/rev-parse.
   */
  async diffs({ sessionId, workspaceId } = {}) {
    const target = await this.resolve({ sessionId, workspaceId, path: '' })
    const root = target.abs
    const probe = await this._git(root, ['rev-parse', '--is-inside-work-tree'])
    if (!probe.ok || probe.stdout.trim() !== 'true') {
      return { git: false, root: target.rel, files: [], patch: '', truncated: false }
    }
    const status = await this._git(root, ['status', '--porcelain=v1', '-z', '-uall'])
    const files = new Map()
    if (status.ok && status.stdout) {
      const parts = status.stdout.split('\0').filter(Boolean)
      for (let i = 0; i < parts.length; i++) {
        const entry = parts[i]
        const code = entry.slice(0, 2)
        let filePath = entry.slice(3)
        if (code[0] === 'R' || code[0] === 'C') { i += 1; if (parts[i]) filePath = parts[i] }
        if (!filePath) continue
        const statusName = code === '??' ? 'added' : code.includes('D') ? 'deleted' : code.includes('R') ? 'renamed' : code === 'A ' || code[1] === 'A' ? 'added' : 'modified'
        files.set(filePath, { path: filePath, status: statusName, additions: 0, deletions: 0, untracked: code === '??' })
      }
    }
    // Numstat vs HEAD (tracked changes, staged + unstaged).
    const numstat = await this._git(root, ['diff', '--numstat', 'HEAD'])
    if (numstat.ok && numstat.stdout) {
      for (const line of numstat.stdout.split('\n')) {
        const m = /^(\d+|-)\t(\d+|-)\t(.+)$/.exec(line)
        if (!m) continue
        const [, add, del, rawPath] = m
        const filePath = rawPath.replace(/^"|"$/g, '')
        const existing = files.get(filePath) ?? { path: filePath, status: 'modified', additions: 0, deletions: 0 }
        existing.additions = add === '-' ? 0 : Number(add) || 0
        existing.deletions = del === '-' ? 0 : Number(del) || 0
        files.set(filePath, existing)
      }
    }
    // Untracked files: count lines as additions (bounded).
    const list = [...files.values()]
    for (const f of list) {
      if (!f.untracked) continue
      try {
        const abs = join(root, f.path)
        const st = await stat(abs)
        if (st.isFile() && st.size <= 1024 * 1024 && !isImagePath(f.path)) {
          const buf = await this._readPrefix(abs, 256 * 1024)
          if (!buf.includes(0)) f.additions = buf.toString('utf8').split('\n').length
        }
      } catch { /* ignore */ }
    }
    const patchRes = await this._git(root, ['diff', '--no-color', '--no-ext-diff', '--unified=3', 'HEAD'], { maxBuffer: 16 * 1024 * 1024 })
    let patch = patchRes.ok ? patchRes.stdout : ''
    let truncated = false
    if (Buffer.byteLength(patch) > MAX_PATCH_BYTES) { patch = patch.slice(0, MAX_PATCH_BYTES); truncated = true }
    return {
      git: true,
      root: target.rel,
      files: list.sort((a, b) => a.path.localeCompare(b.path)).map(({ untracked: _u, ...rest }) => rest),
      patch,
      truncated,
    }
  }

  async diffFile({ sessionId, workspaceId, path } = {}) {
    if (!path || typeof path !== 'string') throw badRequest('缺少 path')
    const target = await this.resolve({ sessionId, workspaceId, path })
    const diff = await this.diffs({ sessionId, workspaceId })
    if (!diff.git) return { path, status: 'unknown', patch: '', git: false, truncated: false }
    // Resolve path relative to git root (workspace root) for git pathspec.
    const rel = toPosix(relative(target.root, target.abs))
    const res = await this._git(target.root, ['diff', '--no-color', '--no-ext-diff', '--unified=3', 'HEAD', '--', rel], { maxBuffer: 16 * 1024 * 1024 })
    let patch = res.ok ? res.stdout : ''
    let truncated = false
    if (Buffer.byteLength(patch) > MAX_PATCH_BYTES) { patch = patch.slice(0, MAX_PATCH_BYTES); truncated = true }
    const entry = diff.files.find(f => f.path === rel)
    if (!patch && entry?.status === 'added') {
      // Untracked file: synthesize an add-patch for display.
      try {
        const abs = join(target.root, rel)
        const st = await stat(abs)
        if (st.size <= 1024 * 1024) {
          const text = await this._readPrefix(abs, 1024 * 1024).then(b => b.toString('utf8'))
          if (!text.includes('\0')) {
            const lines = text.split('\n').slice(0, 400)
            patch = [`diff --git a/${rel} b/${rel}`, 'new file mode 100644', '--- /dev/null', `+++ b/${rel}`, `@@ -0,0 +1,${lines.length} @@`, ...lines.map(l => `+${l}`)].join('\n')
          }
        }
      } catch { /* ignore */ }
    }
    return { path: rel, status: entry?.status ?? (patch ? 'modified' : 'unchanged'), patch, git: true, truncated, additions: entry?.additions ?? 0, deletions: entry?.deletions ?? 0 }
  }
}

function realpathSyncSafe(p) {
  return p
}

export { posix, extname }
