/**
 * Unified gateway error. Every route throws GatewayError; the HTTP layer turns
 * it into `{error:{code,message,details?}}` with a matching status.
 */
export class GatewayError extends Error {
  constructor(status, code, message, details) {
    super(message)
    this.name = 'GatewayError'
    this.status = status
    this.code = code
    if (details !== undefined) this.details = details
  }
}

export const badRequest = (message, details) => new GatewayError(400, 'BAD_REQUEST', message, details)
export const unauthorized = (message = '未配对或令牌已失效') => new GatewayError(401, 'UNAUTHORIZED', message)
export const forbidden = (code, message) => new GatewayError(403, code, message)
export const notFound = (code, message) => new GatewayError(404, code, message)
export const conflict = (code, message) => new GatewayError(409, code, message)
export const tooMany = (code, message) => new GatewayError(429, code, message)
export const upstreamError = (message) => new GatewayError(502, 'UPSTREAM_ERROR', message)
