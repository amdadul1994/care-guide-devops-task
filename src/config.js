'use strict';

const pkg = require('../package.json');

const VALID_LOG_LEVELS = new Set(['debug', 'info', 'warn', 'error']);

/**
 * Loads and validates service configuration from environment variables.
 *
 * @param {Record<string, string | undefined>} [env=process.env]
 * @returns {{
 *   port: number,
 *   logLevel: string,
 *   environment: string,
 *   version: string,
 *   serviceName: string,
 *   shutdownTimeoutMs: number
 * }}
 */
function loadConfig(env = process.env) {
  const rawPort = env.PORT ?? '8080';
  if (!/^\d+$/.test(String(rawPort).trim())) {
    throw new Error(`Invalid PORT "${rawPort}": must be an integer between 0 and 65535`);
  }
  const port = Number.parseInt(String(rawPort).trim(), 10);
  if (port < 0 || port > 65535) {
    throw new Error(`Invalid PORT "${rawPort}": must be an integer between 0 and 65535`);
  }

  const logLevel = (env.LOG_LEVEL || 'info').trim().toLowerCase();
  if (!VALID_LOG_LEVELS.has(logLevel)) {
    throw new Error(
      `Invalid LOG_LEVEL "${env.LOG_LEVEL}": must be one of ${Array.from(VALID_LOG_LEVELS).join(', ')}`
    );
  }

  const environment = (env.ENVIRONMENT || env.APP_ENV || env.NODE_ENV || 'development').trim();
  const version = (env.APP_VERSION || pkg.version || '1.0.0').trim();
  const serviceName = (env.SERVICE_NAME || pkg.name || 'care-guide-devops-task').trim();

  const rawShutdownTimeout = env.SHUTDOWN_TIMEOUT_MS ?? '10000';
  if (!/^\d+$/.test(String(rawShutdownTimeout).trim())) {
    throw new Error(
      `Invalid SHUTDOWN_TIMEOUT_MS "${rawShutdownTimeout}": must be a non-negative integer`
    );
  }
  const shutdownTimeoutMs = Number.parseInt(String(rawShutdownTimeout).trim(), 10);

  return {
    port,
    logLevel,
    environment,
    version,
    serviceName,
    shutdownTimeoutMs,
  };
}

module.exports = {
  loadConfig,
  VALID_LOG_LEVELS,
};
