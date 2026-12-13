'use strict';

const LOG_SEVERITY = {
  debug: 10,
  info: 20,
  warn: 30,
  error: 40,
};

/**
 * Creates a structured JSON logger writing newline-delimited JSON to stdout.
 *
 * @param {object} options
 * @param {string} [options.level='info']
 * @param {string} [options.service='care-guide-devops-task']
 * @param {string} [options.environment='development']
 * @param {string} [options.version='1.0.0']
 * @param {{ write: (chunk: string) => boolean }} [options.stream=process.stdout]
 */
function createLogger({
  level = 'info',
  service = 'care-guide-devops-task',
  environment = 'development',
  version = '1.0.0',
  stream = process.stdout,
} = {}) {
  const threshold = LOG_SEVERITY[level] ?? LOG_SEVERITY.info;

  function emit(entryLevel, message, meta = {}) {
    const severity = LOG_SEVERITY[entryLevel] ?? LOG_SEVERITY.info;
    if (severity < threshold) {
      return;
    }

    const record = {
      timestamp: new Date().toISOString(),
      level: entryLevel,
      service,
      environment,
      version,
      message,
      ...meta,
    };

    stream.write(`${JSON.stringify(record)}\n`);
  }

  return {
    debug: (message, meta) => emit('debug', message, meta),
    info: (message, meta) => emit('info', message, meta),
    warn: (message, meta) => emit('warn', message, meta),
    error: (message, meta) => emit('error', message, meta),
  };
}

module.exports = {
  createLogger,
  LOG_SEVERITY,
};
