/** Reject schema collection errors while permitting unprojectable callback warnings. */
import { readFileSync } from 'node:fs';
const dump = JSON.parse(readFileSync(process.argv[2], 'utf8'));
if (dump['x-cordis'].diagnostics.some(diagnostic => diagnostic.level === 'error')) throw new Error('headless schema contains errors');
