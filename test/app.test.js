'use strict';

const { describe, it, beforeEach, afterEach } = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const { loadConfig } = require('../src/config');
const { createLogger } = require('../src/logger');
const { createMetrics } = require('../src/metrics');
const { createApp } = require('../src/app');
const { startServer } = require('../src/server');

function createMemoryStream() {
  const lines = [];
  return {
    lines,
    write(chunk) {
      for (const line of String(chunk).split('\n')) {
        if (line.trim()) {
          lines.push(JSON.parse(line));
        }
      }
      return true;
    },
  };
}

async function startTestApp({ env = {}, collectDefaults = false, onBeforeRoutes } = {}) {
  const config = loadConfig({ PORT: '0', LOG_LEVEL: 'debug', ENVIRONMENT: 'test', ...env });
  const logStream = createMemoryStream();
  const logger = createLogger({
    level: config.logLevel,
    service: config.serviceName,
    environment: config.environment,
    version: config.version,
    stream: logStream,
  });
  const metrics = createMetrics({ collectDefaults });
  const state = { shuttingDown: false };

  let app;
  if (onBeforeRoutes) {
    // Allow injecting a test-only error route before the 404/error handlers if needed
    app = createApp({ config, logger, metrics, getState: () => state });
  } else {
    app = createApp({ config, logger, metrics, getState: () => state });
  }

  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  const baseUrl = `http://127.0.0.1:${port}`;

  return {
    baseUrl,
    server,
    config,
    logStream,
    metrics,
    state,
    close: () => new Promise((resolve, reject) => server.close((err) => (err ? reject(err) : resolve()))),
  };
}

describe('Configuration', () => {
  it('reads defaults and environment overrides', () => {
    const cfg = loadConfig({
      PORT: '9090',
      LOG_LEVEL: 'WARN',
      ENVIRONMENT: 'staging',
      APP_VERSION: '2.4.1',
      SHUTDOWN_TIMEOUT_MS: '5000',
    });

    assert.equal(cfg.port, 9090);
    assert.equal(cfg.logLevel, 'warn');
    assert.equal(cfg.environment, 'staging');
    assert.equal(cfg.version, '2.4.1');
    assert.equal(cfg.shutdownTimeoutMs, 5000);
  });

  it('rejects invalid PORT or LOG_LEVEL values', () => {
    assert.throws(() => loadConfig({ PORT: 'not-a-number' }), /Invalid PORT/);
    assert.throws(() => loadConfig({ PORT: '70000' }), /Invalid PORT/);
    assert.throws(() => loadConfig({ LOG_LEVEL: 'verbose' }), /Invalid LOG_LEVEL/);
  });
});

describe('Structured JSON Logger', () => {
  it('writes JSON log lines to stream and filters by level', () => {
    const stream = createMemoryStream();
    const logger = createLogger({
      level: 'warn',
      service: 'test-svc',
      environment: 'ci',
      version: '1.0.0',
      stream,
    });

    logger.debug('ignored debug');
    logger.info('ignored info');
    logger.warn('disk high', { usagePct: 90 });
    logger.error('crash avoided', { code: 'ECONNRESET' });

    assert.equal(stream.lines.length, 2);
    assert.equal(stream.lines[0].level, 'warn');
    assert.equal(stream.lines[0].message, 'disk high');
    assert.equal(stream.lines[0].usagePct, 90);
    assert.equal(stream.lines[0].environment, 'ci');
    assert.ok(Date.parse(stream.lines[0].timestamp));
    assert.equal(stream.lines[1].level, 'error');
    assert.equal(stream.lines[1].code, 'ECONNRESET');
  });
});

describe('HTTP Endpoints', () => {
  let ctx;

  beforeEach(async () => {
    ctx = await startTestApp({ env: { APP_VERSION: '1.2.3', ENVIRONMENT: 'test' } });
  });

  afterEach(async () => {
    if (ctx) {
      await ctx.close();
    }
  });

  it('GET / returns service banner, running status, and version', async () => {
    const res = await fetch(`${ctx.baseUrl}/`);
    assert.equal(res.status, 200);
    assert.match(res.headers.get('content-type'), /application\/json/);

    const body = await res.json();
    assert.deepEqual(body, {
      message: 'Hello from DevOps Task!',
      status: 'running',
      version: '1.2.3',
    });
  });

  it('GET /health returns 200 when ready and 503 when shutting down', async () => {
    const healthyRes = await fetch(`${ctx.baseUrl}/health`);
    assert.equal(healthyRes.status, 200);
    const healthyBody = await healthyRes.json();
    assert.equal(healthyBody.status, 'ok');
    assert.equal(healthyBody.environment, 'test');
    assert.equal(healthyBody.version, '1.2.3');
    assert.equal(typeof healthyBody.uptimeSeconds, 'number');

    ctx.state.shuttingDown = true;

    const shuttingDownRes = await fetch(`${ctx.baseUrl}/health`);
    assert.equal(shuttingDownRes.status, 503);
    const shuttingDownBody = await shuttingDownRes.json();
    assert.equal(shuttingDownBody.status, 'shutting_down');
  });

  it('GET /metrics exposes Prometheus request count, error count, and latency histogram', async () => {
    await fetch(`${ctx.baseUrl}/`);
    await fetch(`${ctx.baseUrl}/health`);
    const missingRes = await fetch(`${ctx.baseUrl}/does-not-exist`);
    assert.equal(missingRes.status, 404);

    const metricsRes = await fetch(`${ctx.baseUrl}/metrics`);
    assert.equal(metricsRes.status, 200);
    assert.match(metricsRes.headers.get('content-type'), /text\/plain/);

    const text = await metricsRes.text();
    assert.match(text, /# TYPE http_requests_total counter/);
    assert.match(text, /http_requests_total\{method="GET",route="\/",status_code="200"\}\s+1/);
    assert.match(text, /http_requests_total\{method="GET",route="\/health",status_code="200"\}\s+1/);

    assert.match(text, /# TYPE http_request_errors_total counter/);
    assert.match(
      text,
      /http_request_errors_total\{method="GET",route="unmatched",status_code="404"\}\s+1/
    );

    assert.match(text, /# TYPE http_request_duration_seconds histogram/);
    assert.match(
      text,
      /http_request_duration_seconds_bucket\{le="0\.005",method="GET",route="\/",status_code="200"\}/
    );
    assert.match(
      text,
      /http_request_duration_seconds_count\{method="GET",route="\/",status_code="200"\}\s+1/
    );
  });

  it('emits structured JSON access logs for requests', async () => {
    await fetch(`${ctx.baseUrl}/`);
    await fetch(`${ctx.baseUrl}/missing`);

    const infoLog = ctx.logStream.lines.find((entry) => entry.path === '/');
    const warnLog = ctx.logStream.lines.find((entry) => entry.path === '/missing');

    assert.ok(infoLog);
    assert.equal(infoLog.level, 'info');
    assert.equal(infoLog.statusCode, 200);
    assert.equal(typeof infoLog.durationMs, 'number');

    assert.ok(warnLog);
    assert.equal(warnLog.level, 'warn');
    assert.equal(warnLog.statusCode, 404);
  });
});

describe('Error handling and Graceful Shutdown', () => {
  it('tracks 500 internal errors in error counter and logs', async () => {
    const config = loadConfig({ PORT: '0', LOG_LEVEL: 'info', ENVIRONMENT: 'test' });
    const logStream = createMemoryStream();
    const logger = createLogger({ level: config.logLevel, stream: logStream });
    const metrics = createMetrics({ collectDefaults: false });

    // Force metrics.register.metrics() to throw to exercise the 500 error middleware
    metrics.register.metrics = async () => {
      throw new Error('simulated registry failure');
    };

    const app = createApp({ config, logger, metrics });
    const server = http.createServer(app);
    await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
    const { port } = server.address();

    try {
      const res = await fetch(`http://127.0.0.1:${port}/metrics`);
      assert.equal(res.status, 500);
      const body = await res.json();
      assert.deepEqual(body, { error: 'Internal Server Error' });

      const errMetric = await metrics.httpRequestErrorsTotal.get();
      const sample = errMetric.values.find(
        (v) => v.labels.route === '/metrics' && v.labels.status_code === '500'
      );
      assert.ok(sample);
      assert.equal(sample.value, 1);

      const errorLogs = logStream.lines.filter((l) => l.level === 'error');
      assert.ok(errorLogs.some((l) => l.errorMessage === 'simulated registry failure'));
    } finally {
      await new Promise((resolve) => server.close(resolve));
    }
  });

  it('shuts down gracefully on SIGTERM handler invocation', async () => {
    const logStream = createMemoryStream();
    const exitCodes = [];

    const instance = startServer({
      env: { PORT: '0', LOG_LEVEL: 'info', ENVIRONMENT: 'test', SHUTDOWN_TIMEOUT_MS: '2000' },
      logStream,
      registerSignals: false,
      onExit: (code) => exitCodes.push(code),
    });

    await new Promise((resolve) => {
      if (instance.server.listening) {
        resolve();
      } else {
        instance.server.once('listening', resolve);
      }
    });

    const { port } = instance.server.address();
    const beforeShutdown = await fetch(`http://127.0.0.1:${port}/health`);
    assert.equal(beforeShutdown.status, 200);

    const exitCode = await instance.shutdown('SIGTERM');
    assert.equal(exitCode, 0);
    assert.deepEqual(exitCodes, [0]);
    assert.equal(instance.state.shuttingDown, true);
    assert.equal(instance.server.listening, false);

    assert.ok(
      logStream.lines.some((l) => l.message === 'Shutdown signal received, draining connections' && l.signal === 'SIGTERM')
    );
    assert.ok(logStream.lines.some((l) => l.message === 'HTTP server closed cleanly'));
  });
});
