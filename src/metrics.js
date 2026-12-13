'use strict';

const client = require('prom-client');

/**
 * Creates an isolated Prometheus metrics registry and HTTP instrumentation metrics.
 *
 * @param {object} [options]
 * @param {boolean} [options.collectDefaults=true]
 */
function createMetrics({ collectDefaults = true } = {}) {
  const register = new client.Registry();

  if (collectDefaults) {
    client.collectDefaultMetrics({ register });
  }

  const httpRequestsTotal = new client.Counter({
    name: 'http_requests_total',
    help: 'Total number of HTTP requests processed',
    labelNames: ['method', 'route', 'status_code'],
    registers: [register],
  });

  const httpRequestErrorsTotal = new client.Counter({
    name: 'http_request_errors_total',
    help: 'Total number of HTTP error responses (4xx and 5xx)',
    labelNames: ['method', 'route', 'status_code'],
    registers: [register],
  });

  const httpRequestDurationSeconds = new client.Histogram({
    name: 'http_request_duration_seconds',
    help: 'HTTP request latency distribution in seconds',
    labelNames: ['method', 'route', 'status_code'],
    buckets: [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5],
    registers: [register],
  });

  return {
    register,
    httpRequestsTotal,
    httpRequestErrorsTotal,
    httpRequestDurationSeconds,
  };
}

module.exports = {
  createMetrics,
};
