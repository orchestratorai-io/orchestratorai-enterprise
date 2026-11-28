import assert from 'node:assert/strict';
import { test } from 'node:test';
import { isAccepted, validateAudit } from './lib/npm-audit-report.mjs';

const advisory = { source: 123, url: 'https://example.test/advisories/123', severity: 'moderate', range: '<2' };
const finding = { name: 'example', range: '<2', severity: 'moderate', nodes: ['node_modules/example'], via: [advisory] };
const exception = { package: finding.name, severity: finding.severity, nodes: finding.nodes, advisories: [advisory] };

function output(vulnerabilities, status) {
  return {
    status,
    stdout: JSON.stringify({
      auditReportVersion: 2,
      vulnerabilities,
      metadata: {
        vulnerabilities: { info: 0, low: 0, moderate: status, high: 0, critical: 0, total: status },
        dependencies: { prod: 1, dev: 0, optional: 0, peer: 0, peerOptional: 0, total: 1 },
      },
    }),
  };
}

test('accepts only consistent reports for clean and vulnerable trees', () => {
  assert.deepEqual(validateAudit(output({}, 0)), []);
  assert.deepEqual(validateAudit(output({ example: finding }, 1)), [finding]);
  assert.throws(() => validateAudit({ ...output({}, 0), status: 1 }));
  assert.throws(() => validateAudit(output({ example: finding }, 0)));
});

test('rejects failed, interrupted and malformed npm audit commands', () => {
  for (const result of [
    { error: new Error('ENOENT') },
    { signal: 'SIGTERM', status: null },
    { status: 2, stdout: '{}' },
    { status: 0, stdout: '' },
    { status: 0, stdout: '{}' },
    { status: 1, stdout: '{"error":{"code":"E503"}}' },
    output({ example: { ...finding, via: ['missing'] } }, 1),
  ]) {
    assert.throws(() => validateAudit(result));
  }
});

test('an exception matches the exact severity, nodes and direct advisory set', () => {
  assert.equal(isAccepted(finding, [exception]), true);
  for (const changed of [
    { ...finding, severity: 'high' },
    { ...finding, nodes: ['node_modules/elsewhere/node_modules/example'] },
    { ...finding, via: [{ ...advisory, source: 456 }] },
    { ...finding, via: [advisory, { ...advisory, source: 456 }] },
    { ...finding, via: ['dependency'] },
    { ...finding, via: [{ ...advisory, severity: 'high' }] },
  ]) {
    assert.equal(isAccepted(changed, [exception]), false);
  }
});
