#!/usr/bin/env node
import { spawnSync } from 'node:child_process';
import { isAccepted, validateAudit } from './lib/npm-audit-report.mjs';

const acceptedFindings = [];
function main() {
  const result = spawnSync('npm', ['audit', '--json', '--audit-level=info'], {
    encoding: 'utf8',
    stdio: ['ignore', 'pipe', 'pipe'],
  });
  let findings;
  try {
    findings = validateAudit(result);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
    return;
  }

  if (findings.some((finding) => !isAccepted(finding, acceptedFindings))) {
    console.error('npm audit found unaccepted vulnerabilities.');
    for (const finding of findings) {
      if (!isAccepted(finding, acceptedFindings)) {
        console.error(`- ${finding.name}@${finding.range} (${finding.severity})`);
      }
    }
    process.exitCode = 1;
    return;
  }

  console.log('npm audit accepted-risk gate passed.');
}

main();
