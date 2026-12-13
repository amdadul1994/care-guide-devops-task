'use strict';

const express = require('express');

/**
 * Builds the Express application with /, /health, /metrics, structured logging,
 * Prometheus metrics, and error handling.
 *
 * @param {object} deps
 * @param {{ environment: string, version: string }} deps.config
 * @param {ReturnType<import('./logger').createLogger>} deps.logger
 * @param {ReturnType<import('./metrics').createMetrics>} deps.metrics
 * @param {() => { shuttingDown: boolean }} [deps.getState]
 */
function createApp({ config, logger, metrics, getState = () => ({ shuttingDown: false }) }) {
  const app = express();
  app.disable('x-powered-by');

  // Request instrumentation: latency histogram, request/error counters, and structured logs.
  app.use((req, res, next) => {
    const startNs = process.hrtime.bigint();

    res.on('finish', () => {
      const durationSeconds = Number(process.hrtime.bigint() - startNs) / 1e9;
      const route = req.route ? req.route.path : 'unmatched';
      const labels = {
        method: req.method,
        route,
        status_code: String(res.statusCode),
      };

      metrics.httpRequestsTotal.inc(labels);
      metrics.httpRequestDurationSeconds.observe(labels, durationSeconds);

      if (res.statusCode >= 400) {
        metrics.httpRequestErrorsTotal.inc(labels);
      }

      const logPayload = {
        method: req.method,
        path: req.originalUrl,
        route,
        statusCode: res.statusCode,
        durationMs: Number((durationSeconds * 1000).toFixed(3)),
        remoteAddress: req.ip,
        userAgent: req.get('user-agent') || undefined,
      };

      if (res.statusCode >= 500) {
        logger.error('HTTP request failed', logPayload);
      } else if (res.statusCode >= 400) {
        logger.warn('HTTP client error', logPayload);
      } else {
        logger.info('HTTP request completed', logPayload);
      }
    });

    next();
  });

  app.get('/', (req, res) => {
    res.status(200).json({
      message: 'Hello from DevOps Task!',
      status: 'running',
      version: config.version,
    });
  });

  app.get('/health', (req, res) => {
    const { shuttingDown } = getState();
    if (shuttingDown) {
      return res.status(503).json({
        status: 'shutting_down',
        environment: config.environment,
        version: config.version,
      });
    }

    return res.status(200).json({
      status: 'ok',
      uptimeSeconds: Math.floor(process.uptime()),
      environment: config.environment,
      version: config.version,
    });
  });

  app.get('/metrics', async (req, res, next) => {
    try {
      res.set('Content-Type', metrics.register.contentType);
      const body = await metrics.register.metrics();
      res.status(200).send(body);
    } catch (err) {
      next(err);
    }
  });

  app.use((req, res) => {
    res.status(404).json({
      error: 'Not Found',
      path: req.originalUrl,
    });
  });

  // eslint-disable-next-line no-unused-vars
  app.use((err, req, res, next) => {
    logger.error('Unhandled application error', {
      method: req.method,
      path: req.originalUrl,
      errorMessage: err.message,
    });
    if (res.headersSent) {
      return;
    }
    res.status(500).json({
      error: 'Internal Server Error',
    });
  });

  return app;
}

module.exports = {
  createApp,
};
