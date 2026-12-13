'use strict';

const http = require('node:http');
const { loadConfig } = require('./config');
const { createLogger } = require('./logger');
const { createMetrics } = require('./metrics');
const { createApp } = require('./app');

/**
 * Creates and starts the HTTP server with SIGTERM/SIGINT graceful shutdown handling.
 *
 * @param {object} [options]
 * @param {Record<string, string | undefined>} [options.env=process.env]
 * @param {{ write: (chunk: string) => boolean }} [options.logStream=process.stdout]
 * @param {boolean} [options.registerSignals=true]
 * @param {(code: number) => void} [options.onExit=(code) => process.exit(code)]
 */
function startServer({
  env = process.env,
  logStream = process.stdout,
  registerSignals = true,
  onExit = (code) => process.exit(code),
} = {}) {
  const config = loadConfig(env);
  const logger = createLogger({
    level: config.logLevel,
    service: config.serviceName,
    environment: config.environment,
    version: config.version,
    stream: logStream,
  });
  const metrics = createMetrics();

  const state = { shuttingDown: false };
  const app = createApp({
    config,
    logger,
    metrics,
    getState: () => state,
  });

  const server = http.createServer(app);

  let shutdownPromise = null;

  function shutdown(signal) {
    if (shutdownPromise) {
      return shutdownPromise;
    }

    state.shuttingDown = true;
    logger.info('Shutdown signal received, draining connections', { signal });

    shutdownPromise = new Promise((resolve) => {
      const forceTimer = setTimeout(() => {
        logger.error('Graceful shutdown timed out, forcing exit', {
          signal,
          timeoutMs: config.shutdownTimeoutMs,
        });
        onExit(1);
        resolve(1);
      }, config.shutdownTimeoutMs);
      forceTimer.unref();

      server.close((err) => {
        clearTimeout(forceTimer);
        if (err) {
          logger.error('Error while closing HTTP server', { errorMessage: err.message });
          onExit(1);
          resolve(1);
          return;
        }
        logger.info('HTTP server closed cleanly', { signal });
        onExit(0);
        resolve(0);
      });
    });

    return shutdownPromise;
  }

  server.listen(config.port, () => {
    const address = server.address();
    const boundPort = typeof address === 'object' && address ? address.port : config.port;
    logger.info('Server listening', {
      port: boundPort,
      logLevel: config.logLevel,
      environment: config.environment,
    });
  });

  if (registerSignals) {
    process.on('SIGTERM', () => shutdown('SIGTERM'));
    process.on('SIGINT', () => shutdown('SIGINT'));
  }

  return {
    server,
    app,
    config,
    logger,
    metrics,
    state,
    shutdown,
  };
}

if (require.main === module) {
  startServer();
}

module.exports = {
  startServer,
};
