/** Substitute @NAME@ fields from NAME=value arguments; '-' writes the result to stdout. */
import { readFileSync, writeFileSync } from 'node:fs';

const [source, destination, ...assignments] = process.argv.slice(2);
const values = new Map(assignments.map(assignment => {
  const separator = assignment.indexOf('=');
  if (separator < 1) throw new Error(`expected NAME=value, got ${assignment}`);
  return [assignment.slice(0, separator), assignment.slice(separator + 1)];
}));
const rendered = readFileSync(source, 'utf8').replace(/@([A-Z][A-Z0-9_]*)@/g, (_, name) => {
  if (!values.has(name)) throw new Error(`missing template value ${name} for ${source}`);
  return values.get(name);
});
if (destination === '-') process.stdout.write(rendered);
else writeFileSync(destination, rendered);
