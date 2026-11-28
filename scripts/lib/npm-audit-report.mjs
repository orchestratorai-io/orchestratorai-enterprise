const severities = ['info', 'low', 'moderate', 'high', 'critical'];
const record = (value) => value !== null && typeof value === 'object' && !Array.isArray(value);
const nonEmpty = (value) => typeof value === 'string' && value.length > 0;
const count = (value) => Number.isSafeInteger(value) && value >= 0;

function requireValid(condition) {
  if (!condition) throw new Error('npm audit did not return a valid version 2 report and matching exit status.');
}

export function validateAudit({ error, signal, status, stdout }) {
  requireValid(!error && !signal && (status === 0 || status === 1));
  let report;
  try {
    report = JSON.parse(stdout);
  } catch {
    throw new Error('npm audit returned invalid JSON.');
  }
  requireValid(record(report) && !Object.hasOwn(report, 'error') && report.auditReportVersion === 2);
  const { vulnerabilities, metadata } = report;
  requireValid(record(vulnerabilities) && record(metadata?.vulnerabilities) && record(metadata?.dependencies));
  requireValid(['prod', 'dev', 'optional', 'peer', 'peerOptional', 'total'].every((key) => count(metadata.dependencies[key])));
  const counts = Object.fromEntries(severities.map((severity) => [severity, 0]));

  for (const [name, finding] of Object.entries(vulnerabilities)) {
    requireValid(record(finding) && finding.name === name && severities.includes(finding.severity));
    requireValid(nonEmpty(finding.range) && Array.isArray(finding.nodes) && finding.nodes.length > 0
      && finding.nodes.every(nonEmpty) && new Set(finding.nodes).size === finding.nodes.length);
    requireValid(Array.isArray(finding.via) && finding.via.length > 0);
    const causes = new Set(finding.via.map((cause) => typeof cause === 'string' ? cause : cause?.source));
    requireValid(causes.size === finding.via.length);
    for (const cause of finding.via) {
      requireValid(typeof cause === 'string'
        ? cause !== name && Object.hasOwn(vulnerabilities, cause)
        : record(cause) && Number.isSafeInteger(cause.source) && cause.source > 0
          && nonEmpty(cause.url) && severities.includes(cause.severity) && nonEmpty(cause.range));
    }
    counts[finding.severity]++;
  }

  const total = Object.keys(vulnerabilities).length;
  requireValid(metadata.vulnerabilities.total === total && status === (total === 0 ? 0 : 1)
    && severities.every((severity) => metadata.vulnerabilities[severity] === counts[severity]));
  return Object.values(vulnerabilities);
}

export function isAccepted(finding, exceptions) {
  return exceptions.some((exception) =>
    finding.name === exception.package
    && finding.severity === exception.severity
    && finding.nodes.length === exception.nodes.length
    && finding.nodes.every((node) => exception.nodes.includes(node))
    && finding.via.length === exception.advisories.length
    && exception.advisories.every((advisory) => finding.via.some((cause) => typeof cause !== 'string'
      && cause.source === advisory.source && cause.url === advisory.url && cause.severity === advisory.severity)));
}
