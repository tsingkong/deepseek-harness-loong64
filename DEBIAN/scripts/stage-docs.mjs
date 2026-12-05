/** Stage published documentation in the copied CLI without modifying the source package. */
import { stageDshDocs } from '../../scripts/stage-dsh-docs.ts';
import { join, resolve } from 'node:path';
await stageDshDocs(resolve('docs'), join(process.argv[2], 'node_modules/@deepseek-ai/dsh/docs'));
