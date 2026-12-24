import { appendFile, mkdir, chmod } from 'node:fs/promises'
import { join } from 'node:path'

/**
 * Gateway logger. Two sinks:
 *  - in-process console/ctx.logger (brief lines)
 *  - ~/.dsh/mobile/gateway.log (0600, append-only)
 * Never log message bodies, tokens, or pairing codes.
 */
export function createLogger({ stateDir, sink, prefix = 'dsh-mobile-gateway' }) {
  let ready = null
  let consoleSink = sink
  const logFile = join(stateDir, 'gateway.log')

  function format(level, msg) {
    return `${new Date().toISOString()} [${level}] ${msg}\n`
  }

  async function ensureFile() {
    if (!ready) {
      ready = (async () => {
        await mkdir(stateDir, { recursive: true, mode: 0o700 })
        await appendFile(logFile, '', { mode: 0o600 })
        await chmod(logFile, 0o600).catch(() => {})
      })().catch(() => {})
    }
    return ready
  }

  function write(level, msg) {
    const line = format(level, msg)
    try {
      if (consoleSink) {
        const fn = level === 'warn' ? consoleSink.warn : level === 'error' ? consoleSink.error : consoleSink.info
        fn?.call(consoleSink, `${prefix}: ${msg}`)
      } else {
        const fn = level === 'warn' ? console.warn : level === 'error' ? console.error : console.info
        fn(`${prefix}: ${msg}`)
      }
    } catch { /* console unavailable */ }
    void ensureFile().then(() => appendFile(logFile, line, { mode: 0o600 }).catch(() => {}))
  }

  return {
    info: msg => write('info', msg),
    warn: msg => write('warn', msg),
    error: msg => write('error', msg),
    debug: () => {},
    logFile,
    setSink(next) { consoleSink = next },
  }
}
